import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/dsh_cli_hub_bridge_service.dart';
import '../services/runtime_manager.dart';
import '../services/runtime_provider.dart';

/// An opt-in, foreground-only bridge with approval on this device for each read.
class DshCliHubBridgeCard extends StatefulWidget {
  const DshCliHubBridgeCard({
    super.key,
    required this.runtimeManager,
    this.bridge,
    this.active = true,
  });

  final RuntimeManager runtimeManager;
  final DshCliHubBridgeService? bridge;
  final bool active;

  @override
  State<DshCliHubBridgeCard> createState() => _DshCliHubBridgeCardState();
}

class _DshCliHubBridgeCardState extends State<DshCliHubBridgeCard>
    with WidgetsBindingObserver {
  late DshCliHubBridgeService _bridge;
  late bool _ownsBridge;
  bool _inForeground = true;
  bool _routeIsCurrent = true;
  int _actionGeneration = 0;
  String? _error;

  bool get _canInteract => widget.active && _routeIsCurrent && _inForeground;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _inForeground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _attachBridge();
    WidgetsBinding.instance.addObserver(this);
  }

  void _attachBridge() {
    _ownsBridge = widget.bridge == null;
    final runtimeManager = widget.runtimeManager;
    _bridge = widget.bridge ??
        DshCliHubBridgeService(
          privateDirectory: () async {
            final supportDirectory = await getApplicationSupportDirectory();
            return Directory(p.join(supportDirectory.path, 'dsh-clihub'));
          },
          cliHubTaskInvoker: (taskKind, payload) {
            if (!runtimeManager.providers.any(
              (provider) =>
                  provider.type == RuntimeProviderType.linuxSandbox &&
                  provider is RuntimeTypedTaskRunner,
            )) {
              throw StateError('A typed Linux Sandbox runner is required.');
            }
            return runtimeManager.startCliHubTask(taskKind, payload);
          },
        );
    _bridge.addListener(_onBridgeChanged);
    if (!_canInteract) _suspendBridge();
  }

  @override
  void didUpdateWidget(covariant DshCliHubBridgeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bridge != widget.bridge ||
        (_ownsBridge && oldWidget.runtimeManager != widget.runtimeManager)) {
      _releaseBridge();
      _error = null;
      _attachBridge();
    } else if (oldWidget.active && !widget.active) {
      _suspendBridge();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (_routeIsCurrent && !routeIsCurrent) _suspendBridge();
    _routeIsCurrent = routeIsCurrent;
  }

  void _suspendBridge() {
    _actionGeneration++;
    // stop() revokes authentication and approval before its first async wait.
    unawaited(_stopQuietly(_bridge));
  }

  void _onBridgeChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inForeground = state == AppLifecycleState.resumed;
    if (!_inForeground) _suspendBridge();
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    if (!_canInteract) return;
    final bridge = _bridge;
    final generation = ++_actionGeneration;
    setState(() => _error = null);
    try {
      await bridge.start();
      if (mounted &&
          generation == _actionGeneration &&
          !bridge.enabled &&
          !bridge.starting) {
        setState(() => _error = '桥接启动失败，请检查本机环境后重试。');
      }
    } on Object {
      if (mounted && generation == _actionGeneration) {
        setState(() => _error = '桥接启动失败，请检查本机环境后重试。');
      }
    }
  }

  Future<void> _stop() async {
    final bridge = _bridge;
    final generation = ++_actionGeneration;
    setState(() => _error = null);
    try {
      await bridge.stop();
    } on Object {
      if (mounted && generation == _actionGeneration) {
        setState(() => _error = '桥接停止未完成，请退出此页面后重试。');
      }
    }
  }

  void _approvePending() {
    if (!_canInteract || !_bridge.enabled) return;
    _bridge.approvePending();
  }

  Future<void> _stopQuietly(DshCliHubBridgeService bridge) async {
    try {
      await bridge.stop();
    } on Object {
      // Never expose server exceptions, local paths, or credentials in the UI.
    }
  }

  void _releaseBridge() {
    _actionGeneration++;
    _bridge.removeListener(_onBridgeChanged);
    if (_ownsBridge) {
      // Service disposal also stops the bridge and revokes pending approval.
      _bridge.dispose();
    } else {
      unawaited(_stopQuietly(_bridge));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseBridge();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pending = _bridge.pendingRequest;
    final canStop = _bridge.enabled || _bridge.starting || _bridge.busy;
    final port = _bridge.port;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('DSH CLI Hub（实验）', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text('默认关闭，仅监听本机回环地址。'),
            const SizedBox(height: 8),
            const Text(
              '仅支持 github.repo_list；每次请求都需在此本地批准，不会远程自动批准。',
            ),
            const SizedBox(height: 8),
            const Text(
              '批准后，仓库列表（包括私有仓库元数据）将共享给已连接的 DSH／模型。',
            ),
            const SizedBox(height: 12),
            Text(
              _bridge.starting
                  ? '正在启动'
                  : _bridge.enabled
                      ? '已开启'
                      : '已关闭',
              key: const ValueKey('dshCliHub.status'),
            ),
            if (_bridge.enabled && port != null) ...[
              const SizedBox(height: 4),
              Text('本机地址：127.0.0.1:$port'),
            ],
            if (_bridge.enabled && pending == null) ...[
              const SizedBox(height: 4),
              Text(_bridge.busy ? '正在执行已批准的只读请求。' : '等待本地请求。'),
            ],
            if (!_bridge.enabled && _bridge.busy) ...[
              const SizedBox(height: 4),
              const Text('连接已撤销，等待已启动的只读任务结束。'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 12),
            if (canStop)
              OutlinedButton(
                key: const ValueKey('dshCliHub.stop'),
                onPressed: () => unawaited(_stop()),
                child: const Text('停止桥接'),
              )
            else
              FilledButton(
                key: const ValueKey('dshCliHub.start'),
                onPressed: _canInteract ? () => unawaited(_start()) : null,
                child: const Text('启用桥接'),
              ),
            if (pending != null) ...[
              const Divider(height: 24),
              Text('请求读取 GitHub 仓库列表（最多 ${pending.limit} 项）。'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    key: const ValueKey('dshCliHub.approve'),
                    onPressed: _canInteract && _bridge.enabled
                        ? _approvePending
                        : null,
                    child: const Text('仅允许这一次'),
                  ),
                  OutlinedButton(
                    key: const ValueKey('dshCliHub.deny'),
                    onPressed: _bridge.denyPending,
                    child: const Text('拒绝'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Text(
              '停止后不再返回输出；已启动的只读原生命令仍可能运行完成。',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
