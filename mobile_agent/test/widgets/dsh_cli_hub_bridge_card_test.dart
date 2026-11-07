import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/dsh_cli_hub_bridge_service.dart';
import 'package:mobile_agent/services/runtime_manager.dart';
import 'package:mobile_agent/widgets/dsh_cli_hub_bridge_card.dart';

void main() {
  testWidgets('is off by default and explains local approval and sharing',
      (tester) async {
    final bridge = _FakeBridge();
    await _pumpCard(tester, bridge);

    expect(find.text('DSH CLI Hub（实验）'), findsOneWidget);
    expect(find.text('已关闭'), findsOneWidget);
    expect(find.textContaining('默认关闭'), findsOneWidget);
    expect(find.textContaining('github.repo_list'), findsOneWidget);
    expect(find.textContaining('私有仓库元数据'), findsOneWidget);
    expect(find.textContaining('不会远程自动批准'), findsOneWidget);
    expect(find.textContaining('127.0.0.1'), findsNothing);
    expect(find.textContaining('原生命令仍可能运行完成'), findsOneWidget);
    expect(bridge.starts, 0);
    expect(bridge.approvals, 0);
  });

  testWidgets('starts explicitly, shows only loopback endpoint, and stops',
      (tester) async {
    final bridge = _FakeBridge();
    await _pumpCard(tester, bridge);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.start')));
    await tester.pumpAndSettle();

    expect(bridge.starts, 1);
    expect(find.text('已开启'), findsOneWidget);
    expect(find.text('本机地址：127.0.0.1:43127'), findsOneWidget);
    expect(find.textContaining('sensitive-token'), findsNothing);
    expect(find.textContaining('/private/'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.stop')));
    await tester.pumpAndSettle();

    expect(bridge.stops, 1);
    expect(find.text('已关闭'), findsOneWidget);
    expect(find.textContaining('127.0.0.1'), findsNothing);
  });

  testWidgets('each pending request requires a separate allow-once action',
      (tester) async {
    final bridge = _FakeBridge()..showPending(limit: 7);
    await _pumpCard(tester, bridge);

    expect(find.text('请求读取 GitHub 仓库列表（最多 7 项）。'), findsOneWidget);
    expect(bridge.approvals, 0);
    expect(find.textContaining('untrusted-request-id'), findsNothing);

    await tester.ensureVisible(find.byKey(const ValueKey('dshCliHub.approve')));
    await tester.tap(find.byKey(const ValueKey('dshCliHub.approve')));
    await tester.pumpAndSettle();

    expect(bridge.approvals, 1);
    expect(find.text('仅允许这一次'), findsNothing);
    bridge.showPending(limit: 3);
    await tester.pumpAndSettle();
    expect(find.text('仅允许这一次'), findsOneWidget);
    expect(bridge.approvals, 1);
  });

  testWidgets('denies a pending request without approval', (tester) async {
    final bridge = _FakeBridge()..showPending();
    await _pumpCard(tester, bridge);

    await tester.ensureVisible(find.byKey(const ValueKey('dshCliHub.deny')));
    await tester.tap(find.byKey(const ValueKey('dshCliHub.deny')));
    await tester.pumpAndSettle();

    expect(bridge.denials, 1);
    expect(bridge.approvals, 0);
    expect(find.text('仅允许这一次'), findsNothing);
  });

  testWidgets('stops on background and does not restart on foreground',
      (tester) async {
    final bridge = _FakeBridge()..showPending();
    await _pumpCard(tester, bridge);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpAndSettle();

    expect(bridge.stops, 1);
    expect(bridge.pendingRequest, isNull);
    expect(bridge.approvals, 0);
    expect(find.text('已关闭'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('dshCliHub.start')))
          .onPressed,
      isNull,
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(bridge.starts, 0);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('IndexedStack inactive tab revokes and disables bridge actions',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final bridge = _FakeBridge();
    final runtimeManager = RuntimeManager(providers: []);
    final active = ValueNotifier<bool>(true);
    addTearDown(runtimeManager.dispose);
    addTearDown(bridge.dispose);
    addTearDown(active.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (context, isActive, child) => IndexedStack(
              index: isActive ? 1 : 0,
              children: [
                const Text('Another tab'),
                SingleChildScrollView(
                  child: DshCliHubBridgeCard(
                    runtimeManager: runtimeManager,
                    bridge: bridge,
                    active: isActive,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final staleStart = tester
        .widget<FilledButton>(find.byKey(const ValueKey('dshCliHub.start')))
        .onPressed!;
    bridge.showPending();
    await tester.pump();
    final staleApprove = tester
        .widget<FilledButton>(find.byKey(const ValueKey('dshCliHub.approve')))
        .onPressed!;

    active.value = false;
    await tester.pump();

    expect(bridge.stops, 1);
    expect(bridge.disposals, 0);
    expect(bridge.enabled, isFalse);
    expect(bridge.pendingRequest, isNull);
    expect(
      tester
          .widget<FilledButton>(find.byKey(
            const ValueKey('dshCliHub.start'),
            skipOffstage: false,
          ))
          .onPressed,
      isNull,
    );
    staleStart();
    staleApprove();
    expect(bridge.starts, 0);
    expect(bridge.approvals, 0);

    // A late stale snapshot must not re-enable hidden approval controls.
    bridge.showPending(enable: false);
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(
            const ValueKey('dshCliHub.approve'),
            skipOffstage: false,
          ))
          .onPressed,
      isNull,
    );
    active.value = true;
    await tester.pumpAndSettle();
    expect(bridge.enabled, isFalse);
    expect(bridge.starts, 0);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('a pushed route revokes bridge and popping does not restart it',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final bridge = _FakeBridge()..showPending();
    final runtimeManager = RuntimeManager(providers: []);
    final navigatorKey = GlobalKey<NavigatorState>();
    addTearDown(runtimeManager.dispose);
    addTearDown(bridge.dispose);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: SingleChildScrollView(
            child: DshCliHubBridgeCard(
              runtimeManager: runtimeManager,
              bridge: bridge,
            ),
          ),
        ),
      ),
    );
    final staleApprove = tester
        .widget<FilledButton>(find.byKey(const ValueKey('dshCliHub.approve')))
        .onPressed!;

    unawaited(navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (context) => const Scaffold(body: Text('Another route')),
      ),
    ));
    await tester.pumpAndSettle();

    expect(bridge.stops, 1);
    expect(bridge.disposals, 0);
    expect(bridge.pendingRequest, isNull);
    expect(bridge.enabled, isFalse);
    expect(
      tester
          .widget<FilledButton>(find.byKey(
            const ValueKey('dshCliHub.start'),
            skipOffstage: false,
          ))
          .onPressed,
      isNull,
    );
    staleApprove();
    expect(bridge.approvals, 0);
    bridge.showPending(enable: false);
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(
            const ValueKey('dshCliHub.approve'),
            skipOffstage: false,
          ))
          .onPressed,
      isNull,
    );

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(bridge.enabled, isFalse);
    expect(bridge.starts, 0);
    expect(bridge.approvals, 0);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('stops injected bridge on exit without disposing its owner',
      (tester) async {
    final bridge = _FakeBridge()..showPending();
    await _pumpCard(tester, bridge);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    expect(bridge.stops, 1);
    expect(bridge.disposals, 0);
    expect(bridge.pendingRequest, isNull);
  });

  testWidgets('stops the old bridge when an injected bridge is replaced',
      (tester) async {
    final oldBridge = _FakeBridge()..showPending();
    final newBridge = _FakeBridge();
    final runtimeManager = RuntimeManager(providers: []);
    addTearDown(runtimeManager.dispose);
    addTearDown(oldBridge.dispose);
    addTearDown(newBridge.dispose);
    await tester.pumpWidget(_app(oldBridge, runtimeManager));
    await tester.pumpWidget(_app(newBridge, runtimeManager));
    await tester.pumpAndSettle();

    expect(oldBridge.stops, 1);
    expect(oldBridge.disposals, 0);
    expect(newBridge.starts, 0);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('startup failure never displays exception details',
      (tester) async {
    final bridge = _FakeBridge()..failStart = true;
    await _pumpCard(tester, bridge);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.start')));
    await tester.pumpAndSettle();

    expect(find.text('桥接启动失败，请检查本机环境后重试。'), findsOneWidget);
    expect(find.textContaining('sensitive-token'), findsNothing);
    expect(find.textContaining('/private/'), findsNothing);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('shows generic startup failure when the service remains off',
      (tester) async {
    final bridge = _FakeBridge()..failStartSilently = true;
    await _pumpCard(tester, bridge);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.start')));
    await tester.pumpAndSettle();

    expect(find.text('桥接启动失败，请检查本机环境后重试。'), findsOneWidget);
    expect(find.textContaining('sensitive-token'), findsNothing);
    expect(find.text('已关闭'), findsOneWidget);
  });

  testWidgets('approval and long warnings fit 360px with larger text',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final bridge = _FakeBridge()..showPending();
    await _pumpCard(tester, bridge);

    await tester.ensureVisible(find.byKey(const ValueKey('dshCliHub.approve')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('仅允许这一次'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
  });

  testWidgets('can stop while startup is pending', (tester) async {
    final bridge = _FakeBridge()..startCompleter = Completer<void>();
    await _pumpCard(tester, bridge);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.start')));
    await tester.pump();
    expect(find.text('正在启动'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('dshCliHub.stop')));
    await tester.pumpAndSettle();
    expect(bridge.stops, 1);
    expect(find.text('已关闭'), findsOneWidget);
    bridge.startCompleter!.complete();
    await tester.pumpAndSettle();
    expect(find.text('已关闭'), findsOneWidget);
  });
}

Future<void> _pumpCard(WidgetTester tester, _FakeBridge bridge) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final runtimeManager = RuntimeManager(providers: []);
  addTearDown(runtimeManager.dispose);
  addTearDown(bridge.dispose);
  await tester.pumpWidget(_app(bridge, runtimeManager));
}

Widget _app(_FakeBridge bridge, RuntimeManager runtimeManager) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DshCliHubBridgeCard(
            runtimeManager: runtimeManager,
            bridge: bridge,
          ),
        ),
      ),
    );

class _FakeBridge extends DshCliHubBridgeService {
  _FakeBridge()
      : super(
          privateDirectory: () async =>
              throw StateError('No filesystem in UI tests.'),
          cliHubTaskInvoker: (_, __) async =>
              throw StateError('No native command in UI tests.'),
        );

  bool _enabled = false;
  bool _starting = false;
  DshCliHubPendingRequest? _pending;
  int starts = 0;
  int stops = 0;
  int approvals = 0;
  int denials = 0;
  int disposals = 0;
  bool failStart = false;
  bool failStartSilently = false;
  Completer<void>? startCompleter;

  @override
  bool get enabled => _enabled;

  @override
  bool get starting => _starting;

  @override
  bool get busy => _pending != null;

  @override
  int? get port => _enabled ? 43127 : null;

  @override
  String get lastStatus => 'sensitive-token /private/not-for-display';

  @override
  DshCliHubPendingRequest? get pendingRequest => _pending;

  @override
  Future<void> start() async {
    starts += 1;
    if (failStart) {
      throw StateError('sensitive-token /private/not-for-display');
    }
    if (failStartSilently) return;
    _starting = true;
    notifyListeners();
    if (startCompleter != null) await startCompleter!.future;
    if (!_starting) return;
    _starting = false;
    _enabled = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    stops += 1;
    _enabled = false;
    _starting = false;
    _pending = null;
    notifyListeners();
  }

  void showPending({int limit = 5, bool enable = true}) {
    if (enable) _enabled = true;
    _pending = DshCliHubPendingRequest('untrusted-request-id', limit);
    notifyListeners();
  }

  @override
  void approvePending() {
    approvals += 1;
    _pending = null;
    notifyListeners();
  }

  @override
  void denyPending() {
    denials += 1;
    _pending = null;
    notifyListeners();
  }

  @override
  void dispose() {
    disposals += 1;
    super.dispose();
  }
}
