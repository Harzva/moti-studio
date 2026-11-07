import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/device_automation_provider.dart';
import 'package:mobile_agent/widgets/phone_use_mode_card.dart';

const _phoneUseTestChannel = MethodChannel('mobilecode/system_tools');
const _expectedPackageHash = '8d21e78bb3bab2f2';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_phoneUseTestChannel, null);
  });

  testWidgets('does not mutate when the observed package is wrong',
      (tester) async {
    _installReadyStatusHandler();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return _passedObservation(
          _snapshot(rootPackageNameHash: 'another-package-hash'),
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
    expect(
      find.textContaining('probe_target_identity_unavailable'),
      findsOneWidget,
    );
  });

  testWidgets('does not mutate when the Probe target is not unique',
      (tester) async {
    _installReadyStatusHandler();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return _passedObservation(
          _snapshot(
            nodes: [
              _node(ref: '@probe-one', identityHash: 'identity-one'),
              _node(ref: '@probe-two', identityHash: 'identity-two'),
            ],
          ),
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
    expect(
      find.textContaining('probe_target_identity_unavailable'),
      findsOneWidget,
    );
  });

  testWidgets('does not mutate when native bounds miss the rendered target',
      (tester) async {
    _installReadyStatusHandler();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return _passedObservation(
          _snapshot(
            nodes: [
              _node(
                ref: '@probe-off-target',
                bounds: const {
                  'left': 0,
                  'top': 0,
                  'right': 1,
                  'bottom': 1,
                },
              ),
            ],
          ),
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
    expect(
        find.textContaining('probe_target_geometry_mismatch'), findsOneWidget);
  });

  testWidgets('only observes when the coordinate contract is invalid',
      (tester) async {
    _installReadyStatusHandler();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return _passedObservation(
          _snapshot(
            coordinateContract: {
              ..._coordinateContract(),
              'sourceSpace': 'unknown_space',
            },
          ),
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
    expect(
      find.textContaining('failure=probe_coordinate_contract_unavailable'),
      findsOneWidget,
    );
  });

  testWidgets('stops after provider observe failure', (tester) async {
    _installReadyStatusHandler();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return const DeviceAutomationProviderResult(
          success: false,
          data: {'status': 'blocked'},
          failureKind: 'observe_failed',
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
    expect(find.textContaining('observe_failed'), findsOneWidget);
  });

  testWidgets('stops after provider tap failure', (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        return _passedObservation(
          _snapshot(
            generation: 6 + observeCount,
            digest: 'observe-$observeCount',
            nodes: [_node(ref: '@probe$observeCount')],
          ),
        );
      }
      if (request.action == DeviceAutomationActionKind.tapRef) {
        return const DeviceAutomationProviderResult(
          success: false,
          data: {'status': 'blocked'},
          failureKind: 'tap_failed',
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.tapRef,
    ]);
    expect(find.textContaining('tap_failed'), findsOneWidget);
  });

  testWidgets('stops after provider set-text failure', (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        return _passedObservation(
          _snapshot(
            generation: 6 + observeCount,
            digest: 'observe-$observeCount',
            nodes: [_node(ref: '@probe$observeCount')],
          ),
        );
      }
      if (request.action == DeviceAutomationActionKind.setTextRef) {
        return const DeviceAutomationProviderResult(
          success: false,
          data: {'status': 'blocked'},
          failureKind: 'set_text_failed',
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    expect(_actions(provider), [
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.tapRef,
      DeviceAutomationActionKind.observe,
      DeviceAutomationActionKind.setTextRef,
    ]);
    expect(find.textContaining('set_text_failed'), findsOneWidget);
  });

  testWidgets(
      'does not dispatch coordinate actions when post-set geometry is stale',
      (tester) async {
    _installReadyStatusHandler();
    var observeCount = 0;
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        observeCount += 1;
        final postSet = observeCount >= 3;
        return _passedObservation(
          _snapshot(
            generation: 6 + observeCount,
            digest: 'observe-$observeCount',
            nodes: [
              _node(
                ref: postSet ? '@probe-post-set' : '@probe-$observeCount',
                identityHash: 'stable-probe-identity',
                bounds: postSet
                    ? const {
                        'left': 0,
                        'top': 0,
                        'right': 1,
                        'bottom': 1,
                      }
                    : _probeBounds(),
              ),
            ],
          ),
        );
      }
      return _passedAction();
    });

    await _runActionProbe(tester, provider);

    final actions = _actions(provider);
    expect(actions, contains(DeviceAutomationActionKind.tapRef));
    expect(actions, contains(DeviceAutomationActionKind.setTextRef));
    expect(
      actions.where(
        (action) =>
            action == DeviceAutomationActionKind.tapCoordinate ||
            action == DeviceAutomationActionKind.swipe,
      ),
      isEmpty,
    );
  });

  testWidgets(
      'does not dispatch after a pending observe completes post-unmount',
      (tester) async {
    _installReadyStatusHandler();
    final observation = Completer<DeviceAutomationProviderResult>();
    final provider = _ScriptedProvider((request) async {
      if (request.action == DeviceAutomationActionKind.observe) {
        return observation.future;
      }
      return _passedAction();
    });

    await tester.pumpWidget(_cardFor(provider));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Run action probe'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(_actions(provider), [DeviceAutomationActionKind.observe]);

    await tester.pumpWidget(const SizedBox.shrink());
    observation.complete(
      _passedObservation(
        _snapshot(nodes: [_node(ref: '@probe-after-unmount')]),
      ),
    );
    await tester.pumpAndSettle();

    expect(_actions(provider), [DeviceAutomationActionKind.observe]);
  });
}

Future<void> _runActionProbe(
  WidgetTester tester,
  DeviceAutomationProvider provider,
) async {
  await tester.pumpWidget(_cardFor(provider));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Run action probe'));
  await tester.tap(find.text('Run action probe'));
  await tester.pumpAndSettle();
}

Widget _cardFor(DeviceAutomationProvider provider) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(
          size: Size(800, 600),
        ),
        child: Scaffold(
          body: SingleChildScrollView(
            child: PhoneUseModeCard(
              deviceAutomationCoordinator:
                  DeviceAutomationCoordinator(provider: provider),
            ),
          ),
        ),
      ),
    );

List<DeviceAutomationActionKind> _actions(_ScriptedProvider provider) =>
    provider.requests.map((request) => request.action).toList(growable: false);

void _installReadyStatusHandler() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_phoneUseTestChannel, (call) async {
    if (call.method == 'getPhoneUseAccessibilityStatus') {
      return _readyStatus();
    }
    return false;
  });
}

Map<String, dynamic> _readyStatus() => {
      'platform': 'android',
      'supported': true,
      'serviceId': 'com.mobilecode.app/.PhoneUseAccessibilityService',
      'accessibilityEnabled': true,
      'serviceConnected': true,
      'lifecycleState': 'ready',
      'canObserveActiveWindow': true,
      'canPerformGestures': true,
      'canSetText': true,
      'canCaptureScreenshot': false,
      'batteryOptimizationIgnored': true,
      'backgroundRestricted': false,
      'supportedActions': [
        'observe_ui',
        'global_back',
        'global_home',
        'tap',
        'swipe',
        'set_text',
      ],
      'blockedReason': null,
      'recoveryActions': <String>[],
      'eventCount': 0,
      'countsAsExperiment': false,
      'countsAsStrategyAblationResult': false,
      'rawTextIncluded': false,
      'redactionApplied': true,
      'fallback': false,
    };

DeviceAutomationProviderResult _passedObservation(
  Map<String, dynamic> snapshot,
) =>
    DeviceAutomationProviderResult(
      success: true,
      data: {
        'status': 'passed',
        'snapshot': snapshot,
      },
    );

const _passedAction = _passedActionResult;

DeviceAutomationProviderResult _passedActionResult() =>
    const DeviceAutomationProviderResult(
      success: true,
      data: {'status': 'passed', 'accepted': true},
    );

Map<String, dynamic> _snapshot({
  int generation = 7,
  String digest = 'snapshot',
  String rootPackageNameHash = _expectedPackageHash,
  List<Map<String, dynamic>>? nodes,
  Map<String, dynamic>? coordinateContract,
}) {
  final resolvedNodes = nodes ?? [_node(ref: '@probe')];
  return {
    'canObserveActiveWindow': true,
    'frameId': 'frame-$generation',
    'refsGeneration': generation,
    'frameState': 'active',
    'digest': digest,
    'rootPackageNameHash': rootPackageNameHash,
    'rootClassName': 'android.widget.EditText',
    'coordinateContract': coordinateContract ?? _coordinateContract(),
    'interactiveNodes': resolvedNodes,
    'nodeCount': resolvedNodes.length,
    'interactiveNodeCount': resolvedNodes.length,
    'rawTextIncluded': false,
    'redactionApplied': true,
  };
}

Map<String, dynamic> _node({
  required String ref,
  String label = 'Probe target',
  String? identityHash,
  Map<String, int>? bounds,
}) =>
    {
      'ref': ref,
      'role': 'EditText',
      'label': label,
      'identityHash': identityHash ?? 'identity-$ref',
      'bounds': bounds ?? _probeBounds(),
      'actions': ['set_text'],
      'clickable': true,
      'editable': true,
      'enabled': true,
      'sensitive': false,
    };

Map<String, int> _probeBounds() => {
      'left': 0,
      'top': 0,
      'right': 10000,
      'bottom': 10000,
    };

Map<String, dynamic> _coordinateContract() => {
      'sourceSpace': 'accessibility_screen_pixels',
      'inputSpace': 'android_display_pixels',
      'sourceWidth': 10000,
      'sourceHeight': 10000,
      'inputWidth': 10000,
      'inputHeight': 10000,
      'scaleX': 1,
      'scaleY': 1,
      'origin': 'top_left',
    };

class _ScriptedProvider implements DeviceAutomationProvider {
  _ScriptedProvider(this.handler);

  final Future<DeviceAutomationProviderResult> Function(
    DeviceAutomationRequest request,
  ) handler;
  final List<DeviceAutomationRequest> requests = [];

  @override
  String get name => 'phone-use-safety-test';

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
