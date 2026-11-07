import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import '../services/device_automation_provider.dart';
import '../services/phone_use_accessibility_service.dart';

const _probeTargetLabel = 'Probe target';

/// A display-pixel point accepted by Android's accessibility gesture API.
class PhoneUseDisplayPoint {
  const PhoneUseDisplayPoint(this.x, this.y);

  final int x;
  final int y;
}

/// Converts Flutter logical screen coordinates into the coordinate space
/// declared by the native phone-use service. Unknown contracts fail closed.
class PhoneUseCoordinateMapper {
  const PhoneUseCoordinateMapper({
    required this.contract,
    required this.devicePixelRatio,
  });

  final PhoneUseCoordinateContract contract;
  final double devicePixelRatio;

  PhoneUseDisplayPoint? mapFlutterLogicalPoint(Offset point) {
    final sourceSpace = contract.sourceSpace.trim().toLowerCase();
    final sourceIsLogical = switch (sourceSpace) {
      'flutter_logical_pixels' || 'flutter_logical' || 'logical_pixels' => true,
      'accessibility_screen_pixels' => false,
      // Screenshot coordinates need an image-to-display transform that this
      // probe does not own. Refuse them rather than applying DPR twice.
      'screenshot_pixels' => null,
      _ => null,
    };
    if (sourceIsLogical == null ||
        contract.inputSpace.trim().toLowerCase() != 'android_display_pixels' ||
        contract.origin.trim().toLowerCase() != 'top_left' ||
        contract.sourceWidth <= 0 ||
        contract.sourceHeight <= 0 ||
        contract.inputWidth <= 0 ||
        contract.inputHeight <= 0 ||
        !devicePixelRatio.isFinite ||
        devicePixelRatio <= 0 ||
        !contract.scaleX.isFinite ||
        !contract.scaleY.isFinite ||
        contract.scaleX <= 0 ||
        contract.scaleY <= 0 ||
        !point.dx.isFinite ||
        !point.dy.isFinite) {
      return null;
    }
    final sourceX = point.dx * (sourceIsLogical ? 1 : devicePixelRatio);
    final sourceY = point.dy * (sourceIsLogical ? 1 : devicePixelRatio);
    if (!sourceX.isFinite ||
        !sourceY.isFinite ||
        sourceX < 0 ||
        sourceY < 0 ||
        sourceX >= contract.sourceWidth ||
        sourceY >= contract.sourceHeight) {
      return null;
    }
    final inputX = sourceX * contract.scaleX;
    final inputY = sourceY * contract.scaleY;
    if (!inputX.isFinite ||
        !inputY.isFinite ||
        inputX < 0 ||
        inputY < 0 ||
        inputX >= contract.inputWidth ||
        inputY >= contract.inputHeight) {
      return null;
    }
    final x = inputX.round();
    final y = inputY.round();
    if (x < 0 ||
        y < 0 ||
        x >= contract.inputWidth ||
        y >= contract.inputHeight) {
      return null;
    }
    return PhoneUseDisplayPoint(x, y);
  }
}

class _PhoneUseCoordinatePlan {
  const _PhoneUseCoordinatePlan({
    required this.center,
    required this.swipeStart,
    required this.swipeEnd,
  });

  final PhoneUseDisplayPoint center;
  final PhoneUseDisplayPoint swipeStart;
  final PhoneUseDisplayPoint swipeEnd;
}

class _PhoneUseFieldMetrics {
  const _PhoneUseFieldMetrics({
    required this.failureKind,
    this.fieldRect,
    this.viewport,
    this.viewInsetsBottom,
    this.devicePixelRatio,
  });

  final String? failureKind;
  final Rect? fieldRect;
  final Rect? viewport;
  final double? viewInsetsBottom;
  final double? devicePixelRatio;

  bool get available =>
      fieldRect != null &&
      viewport != null &&
      viewInsetsBottom != null &&
      devicePixelRatio != null;
}

class _PhoneUseCoordinatePlanResult {
  const _PhoneUseCoordinatePlanResult({
    required this.plan,
    required this.fieldMetrics,
    this.failureKind,
  });

  final _PhoneUseCoordinatePlan? plan;
  final _PhoneUseFieldMetrics fieldMetrics;
  final String? failureKind;
}

class _PhoneUseStableObservation {
  const _PhoneUseStableObservation({
    required this.snapshot,
    required this.target,
    required this.coordinatePlanResult,
    required this.stable,
    this.failureKind,
  });

  final PhoneUseSemanticSnapshot? snapshot;
  final PhoneUseSemanticNode? target;
  final _PhoneUseCoordinatePlanResult coordinatePlanResult;
  final bool stable;
  final String? failureKind;
}

const _phoneUseStableObservationMaxAttempts = 3;
const _phoneUseStableObservationBudget = Duration(milliseconds: 700);
const _phoneUseStableObservationRetryDelay = Duration(milliseconds: 120);

bool _isProbeTargetNode(PhoneUseSemanticNode node) {
  final role = node.role.trim().toLowerCase();
  final editableRole = role == 'edittext' ||
      role.endsWith('edittext') ||
      role.contains('textfield');
  return editableRole &&
      node.ref.trim().isNotEmpty &&
      node.identityHash.trim().isNotEmpty &&
      node.editable &&
      node.enabled &&
      node.clickable &&
      !node.sensitive &&
      node.actions.contains('set_text') &&
      _hasValidSemanticBounds(node.bounds);
}

bool _hasValidSemanticBounds(Map<String, int> bounds) {
  final left = bounds['left'];
  final top = bounds['top'];
  final right = bounds['right'];
  final bottom = bounds['bottom'];
  return left != null &&
      top != null &&
      right != null &&
      bottom != null &&
      left >= 0 &&
      top >= 0 &&
      right > left &&
      bottom > top;
}

bool _sameProbeTarget(
  PhoneUseSemanticNode previous,
  PhoneUseSemanticNode next, {
  PhoneUseDisplayPoint? displayPoint,
  bool allowLabelChange = false,
}) {
  final labelsMatch = previous.label.trim() == next.label.trim();
  final stableIdentity = (labelsMatch || allowLabelChange) &&
      previous.role.trim().toLowerCase() == next.role.trim().toLowerCase() &&
      _isProbeTargetNode(next);
  if (!stableIdentity) return false;
  if (previous.identityHash.trim().isNotEmpty &&
      previous.identityHash == next.identityHash) {
    return true;
  }
  // Native identityHash includes bounds. A keyboard/window resize may legally
  // change those bounds; accept that only when the fresh field geometry still
  // lands inside the uniquely identified native node.
  return displayPoint != null && _displayPointInsideNode(displayPoint, next);
}

bool _displayPointInsideNode(
  PhoneUseDisplayPoint point,
  PhoneUseSemanticNode node,
) {
  final left = node.bounds['left'];
  final top = node.bounds['top'];
  final right = node.bounds['right'];
  final bottom = node.bounds['bottom'];
  if (left == null || top == null || right == null || bottom == null) {
    return false;
  }
  return point.x >= left &&
      point.x < right &&
      point.y >= top &&
      point.y < bottom;
}

bool _sameDisplayPoint(PhoneUseDisplayPoint a, PhoneUseDisplayPoint b) =>
    a.x == b.x && a.y == b.y;

bool _sameNodeBounds(PhoneUseSemanticNode a, PhoneUseSemanticNode b) {
  const keys = ['left', 'top', 'right', 'bottom'];
  return keys.every((key) => a.bounds[key] == b.bounds[key]);
}

bool _sameStableObservation(
  _PhoneUseStableObservation previous,
  _PhoneUseStableObservation next,
) {
  final previousTarget = previous.target;
  final nextTarget = next.target;
  final previousPlan = previous.coordinatePlanResult.plan;
  final nextPlan = next.coordinatePlanResult.plan;
  if (!previous.stable ||
      !next.stable ||
      previousTarget == null ||
      nextTarget == null ||
      previousPlan == null ||
      nextPlan == null ||
      previous.snapshot?.digest?.trim().isEmpty != false ||
      previous.snapshot?.digest != next.snapshot?.digest) {
    return false;
  }
  return _sameProbeTarget(
        previousTarget,
        nextTarget,
        displayPoint: nextPlan.center,
        allowLabelChange: true,
      ) &&
      _sameNodeBounds(previousTarget, nextTarget) &&
      _sameDisplayPoint(previousPlan.center, nextPlan.center) &&
      _sameDisplayPoint(previousPlan.swipeStart, nextPlan.swipeStart) &&
      _sameDisplayPoint(previousPlan.swipeEnd, nextPlan.swipeEnd);
}

bool _finiteRect(Rect rect) =>
    rect.left.isFinite &&
    rect.top.isFinite &&
    rect.right.isFinite &&
    rect.bottom.isFinite;

Map<String, dynamic> _safeProbeFailureDetail(Map<String, dynamic> result) {
  final resolution = _mapValue(result['resolution']);
  final refFrame = _mapValue(result['refFrame']);
  final detail = <String, dynamic>{};
  final resolutionFrameState = resolution['frameState'];
  if (resolutionFrameState == 'active' || resolutionFrameState == 'expired') {
    detail['resolutionFrameState'] = resolutionFrameState;
  }
  if (resolution['digestMatched'] is bool) {
    detail['digestMatched'] = resolution['digestMatched'];
  }
  final frameState = refFrame['state'];
  if (frameState == 'active' || frameState == 'expired') {
    detail['refFrameState'] = frameState;
  }
  final expiredReason = refFrame['expiredReason'];
  if (expiredReason is String) {
    const allowedReasons = {
      'event_invalidated',
      'ttl_expired',
      'window_changed',
      'content_changed',
      'click_changed',
      'focus_changed',
      'scroll_changed',
      'text_changed',
    };
    if (allowedReasons.contains(expiredReason)) {
      detail['expiredReason'] = expiredReason;
    } else if (expiredReason.startsWith('accessibility_event:')) {
      detail['expiredReason'] = 'accessibility_event';
    }
  }
  return detail;
}

Map<String, dynamic> _safeDiagnosticRect(Rect? rect) {
  if (rect == null || !_finiteRect(rect)) {
    return const {'available': false};
  }
  return {
    'available': true,
    'left': double.parse(rect.left.toStringAsFixed(3)),
    'top': double.parse(rect.top.toStringAsFixed(3)),
    'right': double.parse(rect.right.toStringAsFixed(3)),
    'bottom': double.parse(rect.bottom.toStringAsFixed(3)),
    'width': double.parse(rect.width.toStringAsFixed(3)),
    'height': double.parse(rect.height.toStringAsFixed(3)),
  };
}

Map<String, dynamic> _safeDiagnosticPoint(PhoneUseDisplayPoint? point) {
  if (point == null) return const {'available': false};
  return {'available': true, 'x': point.x, 'y': point.y};
}

Map<String, dynamic> _safeDiagnosticOffset(Offset? point) {
  if (point == null || !point.dx.isFinite || !point.dy.isFinite) {
    return const {'available': false};
  }
  return {
    'available': true,
    'x': double.parse(point.dx.toStringAsFixed(3)),
    'y': double.parse(point.dy.toStringAsFixed(3)),
  };
}

Map<String, dynamic> _safeDiagnosticBounds(Map<String, int>? bounds) {
  if (bounds == null || !_hasValidSemanticBounds(bounds)) {
    return const {'available': false};
  }
  return {
    'available': true,
    'left': bounds['left'],
    'top': bounds['top'],
    'right': bounds['right'],
    'bottom': bounds['bottom'],
  };
}

String? _packageHashFromServiceId(String serviceId) {
  final packageName = serviceId.split('/').first.trim();
  if (!RegExp(r'^[A-Za-z0-9._]+$').hasMatch(packageName)) return null;
  final digest = sha256.convert(utf8.encode(packageName)).toString();
  return digest.length < 16 ? null : digest.substring(0, 16);
}

class PhoneUseModeCard extends StatefulWidget {
  const PhoneUseModeCard({
    super.key,
    this.deviceAutomationCoordinator,
    this.credentialSlotService,
  });

  final DeviceAutomationCoordinator? deviceAutomationCoordinator;
  final PhoneUseCredentialSlotService? credentialSlotService;

  @override
  State<PhoneUseModeCard> createState() => _PhoneUseModeCardState();
}

class _PhoneUseModeCardState extends State<PhoneUseModeCard>
    with WidgetsBindingObserver {
  static Map<String, dynamic>? _cachedLastProbe;
  static Map<String, dynamic>? _cachedLastActionProbe;
  static String? _cachedProbeFieldValue;

  final _probeFieldKey = GlobalKey();
  final _probeFieldController = TextEditingController();
  final _probeFocusNode = FocusNode();
  final _credentialSlotController = TextEditingController();
  final _credentialValueController = TextEditingController();
  late final DeviceAutomationCoordinator _deviceAutomationCoordinator;
  late final PhoneUseCredentialSlotService _credentialSlotService;
  PhoneUseAccessibilityStatus? _status;
  Map<String, dynamic>? _lastProbe;
  Map<String, dynamic>? _lastActionProbe;
  bool _checking = false;
  bool _running = false;
  bool _runningActionProbe = false;
  bool _savingCredential = false;
  String? _credentialStatus;
  AppLifecycleState _probeLifecycleState = AppLifecycleState.resumed;
  int _probeLifecycleEpoch = 0;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _probeFieldController.dispose();
    _probeFocusNode.dispose();
    _credentialSlotController.dispose();
    _credentialValueController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _probeLifecycleState =
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
    _deviceAutomationCoordinator = widget.deviceAutomationCoordinator ??
        DeviceAutomationCoordinator(
          provider: EmbeddedAccessibilityDeviceAutomationProvider(),
        );
    _credentialSlotService =
        widget.credentialSlotService ?? PhoneUseCredentialSlotService();
    _lastProbe = _cachedLastProbe;
    _lastActionProbe = _cachedLastActionProbe;
    final cachedProbeFieldValue = _cachedProbeFieldValue;
    if (cachedProbeFieldValue != null) {
      _probeFieldController.text = cachedProbeFieldValue;
    }
    unawaited(_refreshStatus());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _probeLifecycleState = state;
    if (state == AppLifecycleState.resumed) return;
    _probeLifecycleEpoch += 1;
    if (!mounted || !_runningActionProbe) return;
    final cancelled = _cancelledActionProbe();
    _cachedLastActionProbe = cancelled;
    setState(() {
      _runningActionProbe = false;
      _lastActionProbe = cancelled;
    });
  }

  Map<String, dynamic> _cancelledActionProbe() => {
        'status': 'cancelled',
        'actions': const <Map<String, dynamic>>[],
        'acceptedCount': 0,
        'totalActions': 0,
        'textLength': _probeFieldController.text.length,
        'textSet': false,
        'homeAccepted': false,
        'homeScheduled': false,
        'countsAsExperiment': false,
        'countsAsStrategyAblationResult': false,
        'rawTextIncluded': false,
        'redactionApplied': true,
        'evidenceIds': const <String>[],
      };

  bool get _probeInteractionCurrent {
    if (!mounted || _probeLifecycleState != AppLifecycleState.resumed) {
      return false;
    }
    final route = ModalRoute.of(context);
    return route == null || route.isCurrent;
  }

  Future<void> _refreshStatus() async {
    setState(() => _checking = true);
    final status = await PhoneUseAccessibilityService.instance.getStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      _checking = false;
    });
  }

  Future<void> _openSettings() async {
    await PhoneUseAccessibilityService.instance.openAccessibilitySettings();
    if (!mounted) return;
    await _refreshStatus();
  }

  Future<void> _runDryProbe() async {
    setState(() => _running = true);
    final execution = await _deviceAutomationCoordinator.execute(
      const DeviceAutomationRequest(action: DeviceAutomationActionKind.observe),
    );
    final probe = {
      ...execution.result.data,
      'evidenceId': execution.evidence.evidenceId,
    };
    final status = await PhoneUseAccessibilityService.instance.getStatus();
    if (!mounted) return;
    setState(() {
      _lastProbe = probe;
      _cachedLastProbe = probe;
      _status = status;
      _running = false;
    });
  }

  Future<void> _runActionProbe() async {
    if (_runningActionProbe || !_probeInteractionCurrent) return;
    setState(() => _runningActionProbe = true);
    final probeLifecycleEpoch = _probeLifecycleEpoch;
    bool isProbeCurrent() =>
        _probeInteractionCurrent && probeLifecycleEpoch == _probeLifecycleEpoch;
    final actions = <Map<String, dynamic>>[];
    Map<String, dynamic>? probeDiagnostics;

    void addBlockedAction(
      String type,
      String failureKind, {
      Map<String, dynamic>? diagnostics,
    }) {
      if (diagnostics != null) probeDiagnostics = diagnostics;
      actions.add({
        'type': type,
        'status': 'blocked',
        'accepted': false,
        'failureKind': failureKind,
        if (diagnostics != null) 'diagnostics': diagnostics,
      });
    }

    Future<DeviceAutomationExecution?> runAction(
      DeviceAutomationRequest request,
    ) async {
      if (!isProbeCurrent()) return null;
      late final DeviceAutomationExecution execution;
      try {
        execution = await _deviceAutomationCoordinator.execute(request);
      } on Object {
        if (!isProbeCurrent()) return null;
        actions.add({
          'type': request.action.name,
          'status': 'blocked',
          'accepted': false,
          'failureKind': 'automation_exception',
        });
        return null;
      }
      if (!isProbeCurrent()) return null;
      final result = execution.result.data;
      final failureDetail = _safeProbeFailureDetail(result);
      actions.add({
        'type': request.action.name,
        'status': result['status'],
        'accepted': execution.success,
        'failureKind': execution.evidence.failureKind,
        'evidenceId': execution.evidence.evidenceId,
        if (failureDetail.isNotEmpty) 'failureDetail': failureDetail,
      });
      return execution;
    }

    PhoneUseAccessibilityStatus? initialStatus;

    Map<String, dynamic> buildActionProbe(String status) {
      final accepted = actions.where((action) => action['accepted'] == true);
      final textSet = _probeFieldController.text == 'phone use probe';
      return {
        'status': status,
        'actions': actions,
        if (probeDiagnostics != null) 'diagnostics': probeDiagnostics,
        'acceptedCount': accepted.length,
        'totalActions': actions.length,
        'textLength': _probeFieldController.text.length,
        'textSet': textSet,
        'homeAccepted': false,
        'homeScheduled': false,
        'countsAsExperiment': false,
        'countsAsStrategyAblationResult': false,
        'rawTextIncluded': false,
        'redactionApplied': true,
        'evidenceIds': actions
            .map((action) => action['evidenceId'])
            .whereType<String>()
            .toList(growable: false),
      };
    }

    void markCancelled() {
      if (!mounted || probeLifecycleEpoch != _probeLifecycleEpoch) return;
      final actionProbe = buildActionProbe('cancelled');
      _cachedLastActionProbe = actionProbe;
      _cachedProbeFieldValue = _probeFieldController.text;
      setState(() {
        _lastActionProbe = actionProbe;
        _runningActionProbe = false;
      });
    }

    Future<void> finishActionProbe({
      PhoneUseAccessibilityStatus? statusOverride,
    }) async {
      if (!mounted) return;
      if (!isProbeCurrent()) {
        markCancelled();
        return;
      }
      var status = statusOverride;
      if (status == null) {
        try {
          status = await PhoneUseAccessibilityService.instance.getStatus();
        } on Object {
          // Keep the last known status. The action evidence remains useful even
          // when the status channel is unavailable during teardown.
        }
        if (!isProbeCurrent()) {
          markCancelled();
          return;
        }
      }
      final accepted = actions.where((action) => action['accepted'] == true);
      final textSet = _probeFieldController.text == 'phone use probe';
      final actionProbe = buildActionProbe(
        accepted.length == actions.length && textSet ? 'passed' : 'warning',
      );
      _cachedLastActionProbe = actionProbe;
      _cachedProbeFieldValue = _probeFieldController.text;
      if (!isProbeCurrent()) return;
      setState(() {
        _lastActionProbe = actionProbe;
        if (status != null) _status = status;
        _runningActionProbe = false;
      });
    }

    Future<bool> ensureProbeCurrent() async {
      if (isProbeCurrent()) return true;
      await finishActionProbe(statusOverride: initialStatus);
      return false;
    }

    try {
      initialStatus = await PhoneUseAccessibilityService.instance.getStatus();
    } on Object {
      // A missing status is a fail-closed precondition for a device mutation.
    }
    if (!await ensureProbeCurrent()) return;

    final expectedPackageHash = initialStatus == null
        ? null
        : _packageHashFromServiceId(initialStatus.serviceId);
    if (initialStatus == null ||
        expectedPackageHash == null ||
        !initialStatus.canObserveActiveWindow ||
        !initialStatus.canSetText ||
        !initialStatus.canPerformGestures) {
      addBlockedAction(
        'probe_precondition',
        expectedPackageHash == null
            ? 'probe_app_identity_unavailable'
            : initialStatus?.blockedReason ??
                'phone_use_capability_unavailable',
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    Future<_PhoneUseStableObservation?> observeStableTarget({
      required PhoneUseSemanticNode previous,
    }) async {
      _PhoneUseStableObservation? last;
      final stopwatch = Stopwatch()..start();
      for (var attempt = 0;
          attempt < _phoneUseStableObservationMaxAttempts;
          attempt += 1) {
        if (!await ensureProbeCurrent()) return null;
        await WidgetsBinding.instance.endOfFrame;
        if (!await ensureProbeCurrent()) return null;
        final execution = await runAction(
          const DeviceAutomationRequest(
            action: DeviceAutomationActionKind.observe,
          ),
        );
        if (!await ensureProbeCurrent()) return null;

        final snapshotMap = execution == null
            ? const <String, dynamic>{}
            : _mapValue(
                execution.result.data['snapshot'] ??
                    execution.result.data['observation'],
              );
        final nextSnapshot = snapshotMap.isEmpty
            ? null
            : PhoneUseSemanticSnapshot.fromMap(snapshotMap);
        final nextPlanResult = _buildCoordinatePlanResult(nextSnapshot);
        final nextPlan = nextPlanResult.plan;
        final nextTarget = _findProbeTarget(
          nextSnapshot,
          expectedPackageHash,
          previous: previous,
          displayPoint: nextPlan?.center,
        );
        final valid = execution?.success == true &&
            nextTarget != null &&
            nextPlan != null &&
            nextSnapshot?.digest?.trim().isNotEmpty == true &&
            _sameProbeTarget(
              previous,
              nextTarget,
              displayPoint: nextPlan.center,
              allowLabelChange: true,
            ) &&
            _displayPointInsideNode(nextPlan.center, nextTarget);
        final failureKind = valid
            ? null
            : nextPlan == null
                ? nextPlanResult.failureKind ??
                    'probe_coordinate_plan_unavailable'
                : nextTarget == null
                    ? 'probe_target_identity_changed'
                    : 'probe_observation_unstable';
        final current = _PhoneUseStableObservation(
          snapshot: nextSnapshot,
          target: nextTarget,
          coordinatePlanResult: nextPlanResult,
          stable: valid,
          failureKind: failureKind,
        );
        final withinBudget =
            stopwatch.elapsed <= _phoneUseStableObservationBudget;
        if (withinBudget &&
            valid &&
            last != null &&
            _sameStableObservation(last, current)) {
          return current;
        }
        last = current;
        if (stopwatch.elapsed >= _phoneUseStableObservationBudget ||
            attempt + 1 >= _phoneUseStableObservationMaxAttempts) {
          break;
        }
        await Future<void>.delayed(_phoneUseStableObservationRetryDelay);
      }
      if (last == null || !last.stable) return last;
      return _PhoneUseStableObservation(
        snapshot: last.snapshot,
        target: last.target,
        coordinatePlanResult: last.coordinatePlanResult,
        stable: false,
        failureKind: 'probe_observation_unstable',
      );
    }

    _probeFieldController.clear();
    _probeFocusNode.unfocus();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!await ensureProbeCurrent()) return;

    final observation = await runAction(
      const DeviceAutomationRequest(action: DeviceAutomationActionKind.observe),
    );
    if (!await ensureProbeCurrent()) return;
    if (observation == null || !observation.success) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    final snapshotMap = _mapValue(
      observation.result.data['snapshot'] ??
          observation.result.data['observation'],
    );
    var snapshot = snapshotMap.isEmpty
        ? null
        : PhoneUseSemanticSnapshot.fromMap(snapshotMap);

    var target = _findProbeTarget(snapshot, expectedPackageHash);
    var coordinatePlanResult = _buildCoordinatePlanResult(snapshot);
    var coordinatePlan = coordinatePlanResult.plan;
    final initialDigest = snapshot?.digest;
    if (target == null || coordinatePlan == null) {
      addBlockedAction(
        'probe_target',
        coordinatePlan == null
            ? coordinatePlanResult.failureKind ??
                'probe_coordinate_plan_unavailable'
            : 'probe_target_identity_unavailable',
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: target,
          expectedPackageHash: expectedPackageHash,
          stage: 'initial',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    if (!_displayPointInsideNode(coordinatePlan.center, target)) {
      addBlockedAction(
        'probe_target',
        'probe_target_geometry_mismatch',
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: target,
          expectedPackageHash: expectedPackageHash,
          stage: 'initial_geometry',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    final refsGeneration = snapshot?.refsGeneration;
    if (refsGeneration == null || initialDigest?.trim().isEmpty != false) {
      addBlockedAction(
        'tap_ref',
        refsGeneration == null
            ? 'probe_target_generation_unavailable'
            : 'probe_snapshot_digest_unavailable',
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    final tapRefExecution = await runAction(
      DeviceAutomationRequest(
        action: DeviceAutomationActionKind.tapRef,
        targetRef: target.pinnedRef(refsGeneration),
        approvalGranted: true,
        approvalSource: 'phone_use_probe_button',
        preconditionSnapshotDigest: initialDigest,
      ),
    );
    if (!await ensureProbeCurrent()) return;
    if (tapRefExecution == null || !tapRefExecution.success) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!await ensureProbeCurrent()) return;
    final refreshedObservation = await runAction(
      const DeviceAutomationRequest(
        action: DeviceAutomationActionKind.observe,
      ),
    );
    if (!await ensureProbeCurrent()) return;
    if (refreshedObservation == null || !refreshedObservation.success) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    final refreshedSnapshotMap = _mapValue(
      refreshedObservation.result.data['snapshot'] ??
          refreshedObservation.result.data['observation'],
    );
    snapshot = refreshedSnapshotMap.isEmpty
        ? null
        : PhoneUseSemanticSnapshot.fromMap(refreshedSnapshotMap);
    final refreshedTarget = _findProbeTarget(snapshot, expectedPackageHash);
    coordinatePlanResult = _buildCoordinatePlanResult(snapshot);
    coordinatePlan = coordinatePlanResult.plan;
    final refreshedGeneration = snapshot?.refsGeneration;
    final refreshedDigest = snapshot?.digest;
    if (refreshedTarget == null || coordinatePlan == null) {
      addBlockedAction(
        'set_text_ref',
        coordinatePlan == null
            ? coordinatePlanResult.failureKind ??
                'probe_coordinate_plan_unavailable'
            : 'probe_target_identity_changed',
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: refreshedTarget,
          expectedPackageHash: expectedPackageHash,
          stage: 'refreshed',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    if (!_sameProbeTarget(
          target,
          refreshedTarget,
          displayPoint: coordinatePlan.center,
        ) ||
        !_displayPointInsideNode(coordinatePlan.center, refreshedTarget)) {
      addBlockedAction(
        'set_text_ref',
        'probe_target_identity_changed',
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: refreshedTarget,
          expectedPackageHash: expectedPackageHash,
          stage: 'refreshed_identity',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    if (refreshedGeneration == null ||
        refreshedDigest?.trim().isEmpty != false) {
      addBlockedAction(
        'set_text_ref',
        refreshedGeneration == null
            ? 'probe_target_generation_unavailable'
            : 'probe_snapshot_digest_unavailable',
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    target = refreshedTarget;

    final setTextExecution = await runAction(
      DeviceAutomationRequest(
        action: DeviceAutomationActionKind.setTextRef,
        targetRef: target.pinnedRef(refreshedGeneration),
        text: 'phone use probe',
        approvalGranted: true,
        approvalSource: 'phone_use_probe_button',
        preconditionSnapshotDigest: refreshedDigest,
      ),
    );
    if (!await ensureProbeCurrent()) return;
    if (setTextExecution == null || !setTextExecution.success) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    // set_text may cause a layout/keyboard transition. Observe only until the
    // target, geometry, and digest are stable before the coordinate mutation.
    final postSetObservation = await observeStableTarget(previous: target);
    if (!await ensureProbeCurrent()) return;
    if (postSetObservation == null) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    snapshot = postSetObservation.snapshot;
    coordinatePlanResult = postSetObservation.coordinatePlanResult;
    coordinatePlan = coordinatePlanResult.plan;
    final postSetTarget = postSetObservation.target;
    final postSetDigest = snapshot?.digest;
    if (!postSetObservation.stable ||
        postSetTarget == null ||
        coordinatePlan == null) {
      addBlockedAction(
        'tap_coordinate',
        postSetObservation.failureKind ??
            (coordinatePlan == null
                ? coordinatePlanResult.failureKind ??
                    'probe_coordinate_plan_unavailable'
                : 'probe_target_identity_changed'),
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: postSetTarget,
          expectedPackageHash: expectedPackageHash,
          stage: 'post_set',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    if (postSetDigest?.trim().isEmpty != false) {
      addBlockedAction('tap_coordinate', 'probe_snapshot_digest_unavailable');
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    target = postSetTarget;

    final tapExecution = await runAction(
      DeviceAutomationRequest(
        action: DeviceAutomationActionKind.tapCoordinate,
        x: coordinatePlan.center.x,
        y: coordinatePlan.center.y,
        approvalGranted: true,
        approvalSource: 'phone_use_probe_button',
        preconditionSnapshotDigest: postSetDigest,
      ),
    );
    if (!await ensureProbeCurrent()) return;
    if (tapExecution == null || !tapExecution.success) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    // A coordinate tap expires the native ref frame. Observe only until the
    // target, geometry, and digest are stable before the swipe mutation.
    final postTapObservation = await observeStableTarget(previous: target);
    if (!await ensureProbeCurrent()) return;
    if (postTapObservation == null) {
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    snapshot = postTapObservation.snapshot;
    coordinatePlanResult = postTapObservation.coordinatePlanResult;
    coordinatePlan = coordinatePlanResult.plan;
    final postTapTarget = postTapObservation.target;
    final postTapDigest = snapshot?.digest;
    if (!postTapObservation.stable ||
        postTapTarget == null ||
        coordinatePlan == null) {
      addBlockedAction(
        'swipe',
        postTapObservation.failureKind ??
            (coordinatePlan == null
                ? coordinatePlanResult.failureKind ??
                    'probe_coordinate_plan_unavailable'
                : 'probe_target_identity_changed'),
        diagnostics: _buildProbeDiagnostics(
          snapshot,
          coordinatePlanResult: coordinatePlanResult,
          target: postTapTarget,
          expectedPackageHash: expectedPackageHash,
          stage: 'post_tap',
        ),
      );
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }
    if (postTapDigest?.trim().isEmpty != false) {
      addBlockedAction('swipe', 'probe_snapshot_digest_unavailable');
      await finishActionProbe(statusOverride: initialStatus);
      return;
    }

    await runAction(
      DeviceAutomationRequest(
        action: DeviceAutomationActionKind.swipe,
        x: coordinatePlan.swipeStart.x,
        y: coordinatePlan.swipeStart.y,
        x2: coordinatePlan.swipeEnd.x,
        y2: coordinatePlan.swipeEnd.y,
        durationMs: 180,
        approvalGranted: true,
        approvalSource: 'phone_use_probe_button',
        preconditionSnapshotDigest: postTapDigest,
      ),
    );
    if (!await ensureProbeCurrent()) return;

    await finishActionProbe(statusOverride: initialStatus);
  }

  PhoneUseSemanticNode? _findProbeTarget(
      PhoneUseSemanticSnapshot? snapshot, String? expectedPackageHash,
      {PhoneUseSemanticNode? previous, PhoneUseDisplayPoint? displayPoint}) {
    if (snapshot == null ||
        expectedPackageHash == null ||
        !snapshot.canObserveActiveWindow ||
        snapshot.frameState != 'active' ||
        snapshot.rootPackageNameHash != expectedPackageHash) {
      return null;
    }
    var candidates = snapshot.nodes
        .where(_isProbeTargetNode)
        .where((node) => node.label.trim() == _probeTargetLabel)
        .toList(growable: false);
    if (candidates.isEmpty && previous != null && displayPoint != null) {
      final previousRole = previous.role.trim().toLowerCase();
      candidates = snapshot.nodes
          .where(_isProbeTargetNode)
          .where(
            (node) =>
                node.role.trim().toLowerCase() == previousRole &&
                _displayPointInsideNode(displayPoint, node),
          )
          .toList(growable: false);
    }
    return candidates.length == 1 ? candidates.single : null;
  }

  _PhoneUseFieldMetrics _readProbeFieldMetrics() {
    if (!_probeInteractionCurrent) {
      return const _PhoneUseFieldMetrics(
        failureKind: 'probe_interaction_not_current',
      );
    }
    final fieldContext = _probeFieldKey.currentContext;
    if (fieldContext == null || !fieldContext.mounted) {
      return const _PhoneUseFieldMetrics(
        failureKind: 'probe_field_context_unavailable',
      );
    }
    final fieldObject = fieldContext.findRenderObject();
    if (fieldObject is! RenderBox ||
        !fieldObject.attached ||
        !fieldObject.hasSize ||
        fieldObject.size.isEmpty) {
      return const _PhoneUseFieldMetrics(
        failureKind: 'probe_field_geometry_unavailable',
      );
    }
    final mediaQuery = MediaQuery.maybeOf(fieldContext);
    if (mediaQuery == null ||
        !mediaQuery.size.width.isFinite ||
        !mediaQuery.size.height.isFinite ||
        mediaQuery.size.isEmpty) {
      return const _PhoneUseFieldMetrics(
        failureKind: 'probe_viewport_unavailable',
      );
    }
    final fieldRect = fieldObject.localToGlobal(Offset.zero) & fieldObject.size;
    final inset = mediaQuery.viewInsets.bottom;
    if (!inset.isFinite || inset < 0 || !mediaQuery.devicePixelRatio.isFinite) {
      return _PhoneUseFieldMetrics(
        failureKind: 'probe_viewport_unavailable',
        fieldRect: _finiteRect(fieldRect) ? fieldRect : null,
        viewInsetsBottom: inset.isFinite ? inset : null,
        devicePixelRatio: mediaQuery.devicePixelRatio.isFinite
            ? mediaQuery.devicePixelRatio
            : null,
      );
    }
    final bottomInset = inset.clamp(0.0, mediaQuery.size.height).toDouble();
    final visibleHeight = mediaQuery.size.height - bottomInset;
    final viewport = visibleHeight.isFinite
        ? Rect.fromLTWH(0, 0, mediaQuery.size.width, visibleHeight)
        : null;
    if (viewport == null || visibleHeight <= 0) {
      return _PhoneUseFieldMetrics(
        failureKind: 'probe_visible_viewport_unavailable',
        fieldRect: _finiteRect(fieldRect) ? fieldRect : null,
        viewport: viewport,
        viewInsetsBottom: bottomInset,
        devicePixelRatio: mediaQuery.devicePixelRatio,
      );
    }
    if (!_finiteRect(fieldRect) ||
        !fieldRect.overlaps(viewport) ||
        !viewport.contains(fieldRect.center)) {
      return _PhoneUseFieldMetrics(
        failureKind: 'probe_field_outside_visible_viewport',
        fieldRect: _finiteRect(fieldRect) ? fieldRect : null,
        viewport: viewport,
        viewInsetsBottom: bottomInset,
        devicePixelRatio: mediaQuery.devicePixelRatio,
      );
    }
    final dpr = mediaQuery.devicePixelRatio;
    if (!dpr.isFinite || dpr <= 0) {
      return _PhoneUseFieldMetrics(
        failureKind: 'probe_viewport_unavailable',
        fieldRect: fieldRect,
        viewport: viewport,
        viewInsetsBottom: bottomInset,
        devicePixelRatio: dpr.isFinite ? dpr : null,
      );
    }
    return _PhoneUseFieldMetrics(
      failureKind: null,
      fieldRect: fieldRect,
      viewport: viewport,
      viewInsetsBottom: bottomInset,
      devicePixelRatio: dpr,
    );
  }

  _PhoneUseCoordinatePlanResult _buildCoordinatePlanResult(
    PhoneUseSemanticSnapshot? snapshot,
  ) {
    final fieldMetrics = _readProbeFieldMetrics();
    final coordinateContract = snapshot?.coordinateContract;
    if (coordinateContract == null) {
      return _PhoneUseCoordinatePlanResult(
        plan: null,
        fieldMetrics: fieldMetrics,
        failureKind: 'probe_coordinate_contract_unavailable',
      );
    }
    if (fieldMetrics.failureKind != null || !fieldMetrics.available) {
      return _PhoneUseCoordinatePlanResult(
        plan: null,
        fieldMetrics: fieldMetrics,
        failureKind:
            fieldMetrics.failureKind ?? 'probe_coordinate_plan_unavailable',
      );
    }
    final fieldRect = fieldMetrics.fieldRect!;
    final swipeDelta = fieldRect.width / 4;
    if (!swipeDelta.isFinite || swipeDelta <= 0) {
      return _PhoneUseCoordinatePlanResult(
        plan: null,
        fieldMetrics: fieldMetrics,
        failureKind: 'probe_field_geometry_unavailable',
      );
    }
    final mapper = PhoneUseCoordinateMapper(
      contract: coordinateContract,
      devicePixelRatio: fieldMetrics.devicePixelRatio!,
    );
    final center = mapper.mapFlutterLogicalPoint(fieldRect.center);
    final swipeStart = mapper.mapFlutterLogicalPoint(
      Offset(
          fieldRect.center.dx + swipeDelta.clamp(0, 80), fieldRect.center.dy),
    );
    final swipeEnd = mapper.mapFlutterLogicalPoint(
      Offset(
          fieldRect.center.dx - swipeDelta.clamp(0, 80), fieldRect.center.dy),
    );
    if (center == null || swipeStart == null || swipeEnd == null) {
      return _PhoneUseCoordinatePlanResult(
        plan: null,
        fieldMetrics: fieldMetrics,
        failureKind: 'probe_coordinate_contract_unavailable',
      );
    }
    return _PhoneUseCoordinatePlanResult(
      plan: _PhoneUseCoordinatePlan(
        center: center,
        swipeStart: swipeStart,
        swipeEnd: swipeEnd,
      ),
      fieldMetrics: fieldMetrics,
    );
  }

  Map<String, dynamic> _buildProbeDiagnostics(
    PhoneUseSemanticSnapshot? snapshot, {
    required _PhoneUseCoordinatePlanResult coordinatePlanResult,
    required PhoneUseSemanticNode? target,
    required String? expectedPackageHash,
    required String stage,
  }) {
    final eligible = snapshot?.nodes.where(_isProbeTargetNode).toList() ??
        const <PhoneUseSemanticNode>[];
    final exactLabel =
        eligible.where((node) => node.label.trim() == _probeTargetLabel).length;
    final coordinatePlan = coordinatePlanResult.plan;
    final fallback = coordinatePlan == null
        ? 0
        : eligible
            .where(
                (node) => _displayPointInsideNode(coordinatePlan.center, node))
            .length;
    final fieldRect = coordinatePlanResult.fieldMetrics.fieldRect;
    return {
      'schema': 'phone_use_probe_diagnostics_v1',
      'redacted': true,
      'stage': stage,
      'packageMatches': snapshot != null &&
          expectedPackageHash != null &&
          snapshot.rootPackageNameHash == expectedPackageHash,
      'frameState': snapshot?.frameState ?? 'none',
      'candidateCounts': {
        'editable': eligible.length,
        'label': exactLabel,
        'fallback': fallback,
        'selected': target == null ? 0 : 1,
      },
      'fieldCenter': _safeDiagnosticOffset(fieldRect?.center),
      'viewport':
          _safeDiagnosticRect(coordinatePlanResult.fieldMetrics.viewport),
      'mappedCenter': _safeDiagnosticPoint(coordinatePlan?.center),
      'nativeCandidateBounds': eligible
          .take(4)
          .map((node) => _safeDiagnosticBounds(node.bounds))
          .toList(growable: false),
      'planFailureKind': coordinatePlanResult.failureKind ?? 'none',
    };
  }

  Future<void> _storeCredentialSlot() async {
    final slotId = _credentialSlotController.text;
    final value = _credentialValueController.text;
    setState(() {
      _savingCredential = true;
      _credentialStatus = null;
    });
    try {
      await _credentialSlotService.store(slotId, value);
      _credentialValueController.clear();
      if (!mounted) return;
      setState(() => _credentialStatus = 'Stored locally as $slotId.');
    } on Object {
      if (!mounted) return;
      setState(() => _credentialStatus =
          'Credential slot was not stored. Check the slot ID and device lock.');
    } finally {
      if (mounted) setState(() => _savingCredential = false);
    }
  }

  Future<void> _deleteCredentialSlot() async {
    final slotId = _credentialSlotController.text;
    setState(() {
      _savingCredential = true;
      _credentialStatus = null;
    });
    try {
      await _credentialSlotService.delete(slotId);
      _credentialValueController.clear();
      if (!mounted) return;
      setState(() => _credentialStatus = 'Deleted local slot $slotId.');
    } on Object {
      if (!mounted) return;
      setState(() => _credentialStatus =
          'Credential slot was not deleted. Check the slot ID and device lock.');
    } finally {
      if (mounted) setState(() => _savingCredential = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = _status;
    final ready = status?.ready == true;
    final blockedReason =
        _probeString('failureKind') ?? status?.blockedReason ?? 'none';
    return Card(
      elevation: 0,
      color: const Color(0xFFFFFFFF),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Color(0xFFDDE7F7)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF7FF),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(
                    Icons.accessibility_new_outlined,
                    color: Color(0xFF2555FF),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Mobile Phone Use',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: const Color(0xFF0B1020),
                        ),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Accessibility-gated UI observe/action probe; all traces are non-counted.',
                        style: TextStyle(
                          color: Color(0xFF536079),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _StatusPill(
                  icon: ready ? Icons.check_circle_outline : Icons.lock_outline,
                  text: ready ? 'Ready' : 'Permission gated',
                  color:
                      ready ? const Color(0xFF047857) : const Color(0xFFB7791F),
                ),
                const _StatusPill(
                  icon: Icons.fact_check_outlined,
                  text: 'counts_as_experiment=false',
                  color: Color(0xFF2555FF),
                ),
                if (status?.serviceConnected == true)
                  const _StatusPill(
                    icon: Icons.link_outlined,
                    text: 'Service connected',
                    color: Color(0xFF047857),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed:
                      _checking ? null : () => unawaited(_refreshStatus()),
                  icon: _checking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_outlined),
                  label: Text(_checking ? 'Checking' : 'Refresh'),
                ),
                OutlinedButton.icon(
                  onPressed: () => unawaited(_openSettings()),
                  icon: const Icon(Icons.settings_accessibility_outlined),
                  label: const Text('Open settings'),
                ),
                FilledButton.icon(
                  onPressed: _running ? null : () => unawaited(_runDryProbe()),
                  icon: _running
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_outlined),
                  label: Text(_running ? 'Running dry probe' : 'Run dry probe'),
                ),
                FilledButton.icon(
                  onPressed: _runningActionProbe
                      ? null
                      : () => unawaited(_runActionProbe()),
                  icon: _runningActionProbe
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.touch_app_outlined),
                  label: Text(
                    _runningActionProbe
                        ? 'Running action probe'
                        : 'Run action probe',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              key: _probeFieldKey,
              controller: _probeFieldController,
              focusNode: _probeFocusNode,
              keyboardType: TextInputType.none,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Probe target',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Automation-only target; software keyboard disabled.',
              style: TextStyle(
                color: Color(0xFF536079),
                fontSize: 11.5,
              ),
            ),
            const SizedBox(height: 12),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: const Text(
                'Controlled credential slot',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
              subtitle: const Text(
                'Stored in Keystore/Keychain. Agent evidence records only secret_id.',
                style: TextStyle(fontSize: 11.5),
              ),
              children: [
                TextField(
                  controller: _credentialSlotController,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Slot ID (for example takeout.qa.password)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _credentialValueController,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Credential value',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _savingCredential
                          ? null
                          : () => unawaited(_storeCredentialSlot()),
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Store locally'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _savingCredential
                          ? null
                          : () => unawaited(_deleteCredentialSlot()),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Delete slot'),
                    ),
                  ],
                ),
                if (_credentialStatus != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _credentialStatus!,
                    style: const TextStyle(
                      color: Color(0xFF536079),
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            _PhoneUseSummary(
              status: status,
              probe: _lastProbe,
              actionProbe: _lastActionProbe,
              blockedReason: blockedReason,
            ),
          ],
        ),
      ),
    );
  }

  String? _probeString(String key) {
    final value = _lastProbe?[key];
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty ? null : text;
  }
}

class _PhoneUseSummary extends StatelessWidget {
  const _PhoneUseSummary({
    required this.status,
    required this.probe,
    required this.actionProbe,
    required this.blockedReason,
  });

  final PhoneUseAccessibilityStatus? status;
  final Map<String, dynamic>? probe;
  final Map<String, dynamic>? actionProbe;
  final String blockedReason;

  @override
  Widget build(BuildContext context) {
    final status = this.status;
    if (status == null) {
      return const Text(
        'No status yet. Refresh to check the phone-use permission gate.',
        style: TextStyle(color: Color(0xFF536079), fontSize: 12),
      );
    }
    final observation = _mapValue(probe?['observation']);
    final actions = status.supportedActions.isEmpty
        ? 'none'
        : status.supportedActions.join(', ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SummaryLine('Platform: ${status.platform}'),
        _SummaryLine(
          'Accessibility: enabled=${status.accessibilityEnabled}, connected=${status.serviceConnected}',
        ),
        _SummaryLine('Lifecycle: ${status.lifecycleState.wireValue}'),
        _SummaryLine(
          'Capabilities: observe=${status.canObserveActiveWindow}, gestures=${status.canPerformGestures}, text=${status.canSetText}, screenshot=${status.canCaptureScreenshot}',
        ),
        _SummaryLine(
          'Background: restricted=${status.backgroundRestricted}, battery_exempt=${status.batteryOptimizationIgnored}',
        ),
        _SummaryLine('Supported actions: $actions'),
        _SummaryLine(
          'counts_as_experiment=${status.countsAsExperiment}',
        ),
        _SummaryLine('raw_text_included=${status.rawTextIncluded}'),
        _SummaryLine('Blocked reason: $blockedReason'),
        if (probe != null) ...[
          _SummaryLine('Dry probe status: ${probe!['status'] ?? 'unknown'}'),
          _SummaryLine(
            'Observed nodes: ${observation['nodeCount'] ?? 0}, clickable ${observation['clickableNodeCount'] ?? 0}, editable ${observation['editableNodeCount'] ?? 0}',
          ),
          _SummaryLine(
            'Semantic frame: ${observation['frameId'] ?? 'none'} state=${observation['frameState'] ?? 'none'} digest=${observation['digest'] ?? 'none'}',
          ),
          _SummaryLine(
            'Foreground: ${observation['rootPackageNameHash'] ?? 'unknown'} / ${observation['rootClassName'] ?? 'unknown'}',
          ),
        ],
        if (actionProbe != null) ...[
          _SummaryLine(
            'Action probe status: ${actionProbe!['status'] ?? 'unknown'}',
          ),
          _SummaryLine(
            'Actions accepted: ${actionProbe!['acceptedCount'] ?? 0}/${actionProbe!['totalActions'] ?? 0}',
          ),
          _SummaryLine('Set text: ${actionProbe!['textSet'] ?? false}'),
          _SummaryLine(
            'Home scheduled: ${actionProbe!['homeScheduled'] ?? false}',
          ),
          _SummaryLine('Home action: ${actionProbe!['homeAccepted'] ?? false}'),
          for (final action in _actionDetails(actionProbe!))
            _SummaryLine(
              'Action detail: ${action['type']} ${action['status']} accepted=${action['accepted']} failure=${action['failureKind'] ?? 'none'}${_probeFailureDetailSuffix(action['failureDetail'])}',
            ),
          for (final line in _probeDiagnosticLines(actionProbe!['diagnostics']))
            _SummaryLine('Probe diagnostics: $line'),
        ],
      ],
    );
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(
          text,
          style: const TextStyle(
            color: Color(0xFF0B1020),
            fontSize: 12,
            height: 1.25,
          ),
        ),
      );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.icon,
    required this.text,
    required this.color,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 16),
            const SizedBox(width: 6),
            Text(
              text,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
}

Map<String, dynamic> _mapValue(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return Map<String, dynamic>.from(value);
  return const {};
}

List<Map<String, dynamic>> _actionDetails(Map<String, dynamic> actionProbe) {
  final actions = actionProbe['actions'];
  if (actions is! List) return const [];
  return actions
      .whereType<Map<dynamic, dynamic>>()
      .map((action) => Map<String, dynamic>.from(action))
      .toList();
}

List<String> _probeDiagnosticLines(Object? value) {
  final diagnostics = _mapValue(value);
  if (diagnostics.isEmpty) return const [];
  final candidates = _mapValue(diagnostics['candidateCounts']);
  final fieldCenter = _mapValue(diagnostics['fieldCenter']);
  final viewport = _mapValue(diagnostics['viewport']);
  final mappedCenter = _mapValue(diagnostics['mappedCenter']);
  final nativeBounds = diagnostics['nativeCandidateBounds'];
  return [
    'stage=${diagnostics['stage'] ?? 'unknown'} planFailure=${_shortProbeFailure(diagnostics['planFailureKind'])} packageMatches=${diagnostics['packageMatches'] ?? false} frameState=${diagnostics['frameState'] ?? 'none'} candidates=${candidates['editable'] ?? 0}/${candidates['label'] ?? 0} fallback=${candidates['fallback'] ?? 0} selected=${candidates['selected'] ?? 0}',
    'fieldCenter=${_compactDiagnosticOffset(fieldCenter)} viewport=${_compactDiagnosticRect(viewport)} mappedCenter=${_compactDiagnosticPoint(mappedCenter)} nativeCandidateBounds=${_compactDiagnosticBoundsList(nativeBounds)}',
  ];
}

String _shortProbeFailure(Object? value) {
  final text = value?.toString() ?? 'none';
  return text.startsWith('probe_') ? text.substring('probe_'.length) : text;
}

String _compactDiagnosticRect(Map<String, dynamic> rect) {
  if (rect['available'] != true) return 'unavailable';
  return '${rect['left']},${rect['top']},${rect['right']},${rect['bottom']}';
}

String _compactDiagnosticPoint(Map<String, dynamic> point) {
  if (point['available'] != true) return 'unavailable';
  return '${point['x']},${point['y']}';
}

String _compactDiagnosticOffset(Map<String, dynamic> point) {
  if (point['available'] != true) return 'unavailable';
  return '${point['x']},${point['y']}';
}

String _compactDiagnosticBoundsList(Object? value) {
  if (value is! List || value.isEmpty) return 'unavailable';
  final bounds = value
      .whereType<Map<dynamic, dynamic>>()
      .map((item) => _compactDiagnosticBounds(Map<String, dynamic>.from(item)))
      .where((item) => item != 'unavailable')
      .toList(growable: false);
  return bounds.isEmpty ? 'unavailable' : bounds.join('|');
}

String _compactDiagnosticBounds(Map<String, dynamic> bounds) {
  if (bounds['available'] != true) return 'unavailable';
  return '${bounds['left']},${bounds['top']},${bounds['right']},${bounds['bottom']}';
}

String _probeFailureDetailSuffix(Object? value) {
  final detail = _mapValue(value);
  if (detail.isEmpty) return '';
  final parts = <String>[];
  for (final key in const [
    'resolutionFrameState',
    'digestMatched',
    'refFrameState',
    'expiredReason',
  ]) {
    if (detail.containsKey(key)) parts.add('$key=${detail[key]}');
  }
  return parts.isEmpty ? '' : ' detail=${parts.join(',')}';
}
