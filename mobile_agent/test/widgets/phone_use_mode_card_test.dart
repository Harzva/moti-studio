import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/device_automation_provider.dart';
import 'package:mobile_agent/widgets/phone_use_mode_card.dart';

const _phoneUseTestChannel = MethodChannel('mobilecode/system_tools');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = _phoneUseTestChannel;

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets(
      'uses no-keyboard configuration while preserving editable semantics',
      (tester) async {
    final semanticsHandle = tester.ensureSemantics();
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PhoneUseModeCard()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final probeField = find.widgetWithText(TextField, 'Probe target');
    expect(probeField, findsOneWidget);
    final field = tester.widget<TextField>(probeField);
    expect(field.keyboardType, TextInputType.none);
    expect(field.readOnly, isFalse);
    expect(
      find.text('Automation-only target; software keyboard disabled.'),
      findsOneWidget,
    );

    await tester.tap(probeField);
    await tester.pump();
    final editableFinder =
        find.descendant(of: probeField, matching: find.byType(EditableText));
    final editable = tester.widget<EditableText>(editableFinder);
    expect(editable.focusNode.hasFocus, isTrue);
    expect(
      tester
          .getSemantics(editableFinder)
          .getSemanticsData()
          .hasAction(SemanticsAction.setText),
      isTrue,
    );

    await tester.tap(find.text('Controlled credential slot'));
    await tester.pump(const Duration(milliseconds: 250));
    final textFields = tester.widgetList<TextField>(find.byType(TextField));
    expect(textFields, hasLength(3));
    expect(
      textFields.skip(1).map((field) => field.keyboardType),
      everyElement(isNot(TextInputType.none)),
    );
    semanticsHandle.dispose();
  });

  testWidgets('shows permission-gated non-counted phone-use status',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getPhoneUseAccessibilityStatus':
          return _status(accessibilityEnabled: false, serviceConnected: false);
        default:
          return false;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PhoneUseModeCard()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Mobile Phone Use'), findsOneWidget);
    expect(find.text('Permission gated'), findsOneWidget);
    expect(find.text('counts_as_experiment=false'), findsWidgets);
    expect(find.textContaining('Accessibility: enabled=false'), findsOneWidget);
    expect(
      find.textContaining('Blocked reason: accessibility_permission_required'),
      findsOneWidget,
    );
  });

  testWidgets('runs dry probe and renders blocked evidence', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getPhoneUseAccessibilityStatus':
          return _status(accessibilityEnabled: false, serviceConnected: false);
        case 'performPhoneUseAction':
          expect((call.arguments as Map)['action'], {
            'type': 'semantic_snapshot',
            'approved': false,
          });
          return {
            'status': 'blocked',
            'requestedAction': 'semantic_snapshot',
            'failureKind': 'accessibility_permission_required',
            'countsAsExperiment': false,
            'countsAsStrategyAblationResult': false,
            'rawTextIncluded': false,
            'redactionApplied': true,
          };
        default:
          return false;
      }
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PhoneUseModeCard()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Run dry probe'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Dry probe status: blocked'), findsOneWidget);
    expect(
      find.textContaining('Blocked reason: accessibility_permission_required'),
      findsOneWidget,
    );
    expect(find.textContaining('raw_text_included=false'), findsOneWidget);
  });

  testWidgets('re-observes after focusing an editable semantic target',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getPhoneUseAccessibilityStatus') {
        return _status(accessibilityEnabled: true, serviceConnected: true);
      }
      return false;
    });
    var observeCount = 0;
    var setTextUsedRefreshedGeneration = false;
    final provider = _ActionProbeProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        final generation = 6 + observeCount;
        final digest =
            observeCount >= 3 ? 'stable-snapshot' : 'snapshot-$generation';
        return DeviceAutomationProviderResult(
          success: true,
          data: {
            'status': 'passed',
            'snapshot': {
              'canObserveActiveWindow': true,
              'frameId': 's$generation',
              'refsGeneration': generation,
              'frameState': 'active',
              'digest': digest,
              'rootPackageNameHash': '8d21e78bb3bab2f2',
              'coordinateContract': _coordinateContract(),
              'interactiveNodes': [
                {
                  'ref': '@e$observeCount',
                  'role': 'EditText',
                  'label': 'Probe target',
                  'identityHash': 'probe-editable',
                  'bounds': {
                    'left': 0,
                    'top': 0,
                    'right': 2400,
                    'bottom': 1200
                  },
                  'actions': ['set_text'],
                  'clickable': true,
                  'editable': true,
                  'enabled': true,
                  'sensitive': false,
                },
              ],
              'nodeCount': 1,
              'interactiveNodeCount': 1,
              'rawTextIncluded': false,
              'redactionApplied': true,
            },
          },
        );
      }
      if (request.action == DeviceAutomationActionKind.tapRef) {
        expect(request.targetRef, '@e1~s7');
      }
      if (request.action == DeviceAutomationActionKind.setTextRef) {
        setTextUsedRefreshedGeneration = request.targetRef == '@e2~s8';
      }
      return const DeviceAutomationProviderResult(
        success: true,
        data: {'status': 'passed', 'accepted': true},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Run action probe'));
    await tester.tap(find.text('Run action probe'));
    await tester.pumpAndSettle();

    expect(setTextUsedRefreshedGeneration, isTrue);
    expect(provider.requests.map((request) => request.action), [
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.tapRef,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.setTextRef,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.tapCoordinate,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.swipe,
    ]);
  });

  testWidgets(
      'reports a post-set coordinate-plan failure with redacted diagnostics',
      (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ActionProbeProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        return DeviceAutomationProviderResult(
          success: true,
          data: {
            'status': 'passed',
            'snapshot': _snapshot(
              generation: 6 + observeCount,
              digest: 'snapshot-$observeCount',
              nodes: [_node(ref: '@probe$observeCount')],
              includeCoordinateContract: observeCount < 3,
            ),
          },
        );
      }
      return const DeviceAutomationProviderResult(
        success: true,
        data: {'status': 'passed', 'accepted': true},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Run action probe'));
    await tester.tap(find.text('Run action probe'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Action detail: tap_coordinate blocked accepted=false failure=probe_coordinate_contract_unavailable',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Probe diagnostics: stage=post_set planFailure=coordinate_contract_unavailable',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('candidates=1/1'), findsOneWidget);
    expect(find.textContaining('mappedCenter=unavailable'), findsOneWidget);
    expect(
      provider.requests.map((request) => request.action),
      [
        DeviceAutomationActionKind.observe,
        DeviceAutomationActionKind.tapRef,
        DeviceAutomationActionKind.observe,
        DeviceAutomationActionKind.setTextRef,
        DeviceAutomationActionKind.observe,
        DeviceAutomationActionKind.observe,
        DeviceAutomationActionKind.observe,
      ],
    );
  });

  testWidgets('blocks tap when post-set digest never stabilizes',
      (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ActionProbeProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        return DeviceAutomationProviderResult(
          success: true,
          data: {
            'status': 'passed',
            'snapshot': _snapshot(
              generation: 6 + observeCount,
              digest: 'changing-$observeCount',
              nodes: [
                _node(
                  ref: '@probe$observeCount',
                  identityHash: 'stable-probe-identity',
                ),
              ],
            ),
          },
        );
      }
      return const DeviceAutomationProviderResult(
        success: true,
        data: {'status': 'passed', 'accepted': true},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Run action probe'));
    await tester.tap(find.text('Run action probe'));
    await tester.pumpAndSettle();

    expect(observeCount, 5);
    expect(
      provider.requests.map((request) => request.action),
      contains(DeviceAutomationActionKind.tapRef),
    );
    expect(
      provider.requests.map((request) => request.action),
      contains(DeviceAutomationActionKind.setTextRef),
    );
    expect(
      provider.requests.map((request) => request.action),
      isNot(contains(DeviceAutomationActionKind.tapCoordinate)),
    );
    expect(find.textContaining('probe_observation_unstable'), findsOneWidget);
  });

  testWidgets('blocks swipe when post-tap digest never stabilizes',
      (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ActionProbeProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        final digest = observeCount <= 2
            ? 'pre-$observeCount'
            : observeCount <= 4
                ? 'post-set-stable'
                : 'post-tap-$observeCount';
        return DeviceAutomationProviderResult(
          success: true,
          data: {
            'status': 'passed',
            'snapshot': _snapshot(
              generation: 6 + observeCount,
              digest: digest,
              nodes: [
                _node(
                  ref: '@probe$observeCount',
                  identityHash: 'stable-probe-identity',
                ),
              ],
            ),
          },
        );
      }
      return const DeviceAutomationProviderResult(
        success: true,
        data: {'status': 'passed', 'accepted': true},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Run action probe'));
    await tester.tap(find.text('Run action probe'));
    await tester.pumpAndSettle();

    expect(observeCount, 7);
    expect(
      provider.requests.map((request) => request.action),
      contains(DeviceAutomationActionKind.tapCoordinate),
    );
    expect(
      provider.requests.map((request) => request.action),
      isNot(contains(DeviceAutomationActionKind.swipe)),
    );
    expect(find.textContaining('probe_observation_unstable'), findsOneWidget);
  });

  testWidgets('cancels an inactive run and allows a fresh run after resume',
      (tester) async {
    _installReadyStatusHandler();
    final firstObservation = Completer<DeviceAutomationProviderResult>();
    var observeCount = 0;
    final provider = _ActionProbeProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        if (observeCount == 1) return firstObservation.future;
        return DeviceAutomationProviderResult(
          success: true,
          data: {
            'status': 'passed',
            'snapshot': _snapshot(
              generation: 6 + observeCount,
              digest: 'snapshot-$observeCount',
              nodes: [_node(ref: '@probe$observeCount')],
            ),
          },
        );
      }
      return const DeviceAutomationProviderResult(
        success: true,
        data: {'status': 'passed', 'accepted': true},
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Run action probe'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(provider.requests, hasLength(1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    firstObservation.complete(
      DeviceAutomationProviderResult(
        success: true,
        data: {
          'status': 'passed',
          'snapshot': _snapshot(
            generation: 7,
            digest: 'snapshot-cancelled',
            nodes: [_node(ref: '@probe-cancelled')],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(
        find.textContaining('Action probe status: cancelled'), findsOneWidget);
    expect(provider.requests.map((request) => request.action), [
      DeviceAutomationActionKind.observe,
    ]);
    await tester.tap(find.text('Run action probe'));
    await tester.pumpAndSettle();
    expect(
      provider.requests.where(
        (request) => request.action == DeviceAutomationActionKind.tapRef,
      ),
      isNotEmpty,
    );
  });

  testWidgets('stores a controlled credential slot without rendering its value',
      (tester) async {
    final values = <String, String>{};
    final slots = PhoneUseCredentialSlotService(
      writer: (key, value) async => values[key] = value,
      reader: (key) async => values[key],
      deleter: (key) async => values.remove(key),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getPhoneUseAccessibilityStatus') {
        return _status(accessibilityEnabled: false, serviceConnected: false);
      }
      return false;
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(credentialSlotService: slots),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Controlled credential slot'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(
          TextField, 'Slot ID (for example takeout.qa.password)'),
      'takeout.qa.password',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Credential value'),
      'controlled-fake-account-value',
    );
    await tester.tap(find.text('Store locally'));
    await tester.pumpAndSettle();

    expect(
      values['phone_use_slot_takeout.qa.password'],
      'controlled-fake-account-value',
    );
    expect(find.text('controlled-fake-account-value'), findsNothing);
    expect(find.text('Stored locally as takeout.qa.password.'), findsOneWidget);
  });
}

void _installReadyStatusHandler() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_phoneUseTestChannel, (call) async {
    if (call.method == 'getPhoneUseAccessibilityStatus') {
      return _status(accessibilityEnabled: true, serviceConnected: true);
    }
    return false;
  });
}

Map<String, dynamic> _snapshot({
  required int generation,
  required String digest,
  required List<Map<String, dynamic>> nodes,
  bool includeCoordinateContract = true,
}) {
  return {
    'canObserveActiveWindow': true,
    'frameId': 's$generation',
    'refsGeneration': generation,
    'frameState': 'active',
    'digest': digest,
    'rootPackageNameHash': '8d21e78bb3bab2f2',
    if (includeCoordinateContract) 'coordinateContract': _coordinateContract(),
    'interactiveNodes': nodes,
    'nodeCount': nodes.length,
    'interactiveNodeCount': nodes.length,
    'rawTextIncluded': false,
    'redactionApplied': true,
  };
}

Map<String, dynamic> _node({
  required String ref,
  String label = 'Probe target',
  String? identityHash,
  Map<String, int>? bounds,
}) {
  return {
    'ref': ref,
    'role': 'EditText',
    'label': label,
    'identityHash': identityHash ?? 'identity-$ref',
    'bounds': bounds ?? _fullBounds(),
    'actions': ['set_text'],
    'clickable': true,
    'editable': true,
    'enabled': true,
    'sensitive': false,
  };
}

Map<String, int> _fullBounds() => {
      'left': 0,
      'top': 0,
      'right': 2400,
      'bottom': 1800,
    };

Map<String, dynamic> _status({
  required bool accessibilityEnabled,
  required bool serviceConnected,
}) {
  return {
    'platform': 'android',
    'supported': true,
    'serviceId': 'com.mobilecode.app/.PhoneUseAccessibilityService',
    'accessibilityEnabled': accessibilityEnabled,
    'serviceConnected': serviceConnected,
    'canObserveActiveWindow': accessibilityEnabled && serviceConnected,
    'canPerformGestures': accessibilityEnabled && serviceConnected,
    'canSetText': accessibilityEnabled && serviceConnected,
    'supportedActions': [
      'observe_ui',
      'global_back',
      'global_home',
      'tap',
      'swipe',
      'set_text',
    ],
    'blockedReason': accessibilityEnabled && serviceConnected
        ? null
        : 'accessibility_permission_required',
    'eventCount': 0,
    'countsAsExperiment': false,
    'countsAsStrategyAblationResult': false,
    'rawTextIncluded': false,
    'redactionApplied': true,
  };
}

Map<String, dynamic> _coordinateContract({
  int sourceWidth = 2400,
  int sourceHeight = 2400,
  int inputWidth = 2400,
  int inputHeight = 2400,
  double scaleX = 1,
  double scaleY = 1,
  String sourceSpace = 'accessibility_screen_pixels',
}) {
  return {
    'sourceSpace': sourceSpace,
    'inputSpace': 'android_display_pixels',
    'sourceWidth': sourceWidth,
    'sourceHeight': sourceHeight,
    'inputWidth': inputWidth,
    'inputHeight': inputHeight,
    'scaleX': scaleX,
    'scaleY': scaleY,
    'origin': 'top_left',
  };
}

class _ActionProbeProvider implements DeviceAutomationProvider {
  _ActionProbeProvider(this.handler);

  final Future<DeviceAutomationProviderResult> Function(
    DeviceAutomationRequest request,
  ) handler;
  final List<DeviceAutomationRequest> requests = [];

  @override
  String get name => 'action-probe-test';

  @override
  DeviceAutomationProviderType get type =>
      DeviceAutomationProviderType.embeddedAccessibility;

  @override
  Future<DeviceAutomationProviderResult> execute(
    DeviceAutomationRequest request,
  ) async {
    requests.add(request);
    return handler(request);
  }

  @override
  Future<DeviceAutomationHealth> healthCheck() async =>
      const DeviceAutomationHealth(
        available: true,
        ready: true,
        state: 'ready',
        failureKind: null,
        recoveryActions: [],
        capabilities: DeviceAutomationCapabilities(
          semanticSnapshots: true,
          semanticRefs: true,
          coordinateActions: true,
          screenshots: true,
          video: false,
          logs: false,
          replay: false,
          physicalDevices: false,
          simulators: true,
        ),
      );
}
