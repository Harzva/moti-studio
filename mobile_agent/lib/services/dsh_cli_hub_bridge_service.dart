import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/evidence/action_evidence_store.dart';
import '../core/evidence/action_runner.dart';
import '../core/evidence/evidence_model.dart';

const dshCliHubProtocol = 'mobilecode.clihub.v1';

class DshCliHubPendingRequest {
  DshCliHubPendingRequest(this.requestId, this.limit);

  final String requestId;
  final int limit;
  final _approval = Completer<bool>();
  final _cancellation = Completer<void>();
  bool _executing = false;
  bool get _cancelled => _cancellation.isCompleted;

  void _cancel() {
    if (!_cancellation.isCompleted) _cancellation.complete();
    if (!_approval.isCompleted) _approval.complete(false);
  }
}

/// Foreground-only, separately authenticated capability bridge. The caller
/// cannot supply a shell command, task kind, credentials, or approval flag.
/// Native read-only work cannot currently be killed here; cancellation revokes
/// pending approval and suppresses late output while retaining the busy gate.
class DshCliHubBridgeService extends ChangeNotifier {
  DshCliHubBridgeService({
    required this.privateDirectory,
    required this.cliHubTaskInvoker,
    ActionEvidenceStore? evidenceStore,
    this.approvalTimeout = const Duration(seconds: 60),
  }) : evidenceStore = evidenceStore ?? ActionEvidenceStore.shared;

  final Future<Directory> Function() privateDirectory;
  final ActionRunnerCliHubTaskInvoker cliHubTaskInvoker;
  final ActionEvidenceStore evidenceStore;
  final Duration approvalTimeout;
  HttpServer? _server;
  File? _descriptor;
  String? _token;
  Directory? _directory;
  Future<void> _lifecycle = Future<void>.value();
  DshCliHubPendingRequest? _active;
  final Set<String> _seenIds = {};
  int _generation = 0;
  bool _wanted = false;
  bool _disposed = false;
  String _lastStatus = '未启动';

  bool get enabled => _wanted && _server != null;
  bool get starting => _wanted && _server == null;
  bool get busy => _active != null;
  int? get port => enabled ? _server?.port : null;
  String get lastStatus => _lastStatus;
  DshCliHubPendingRequest? get pendingRequest {
    final active = _active;
    return active == null || active._executing || active._approval.isCompleted
        ? null
        : active;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() {
    if (_disposed || _wanted) return _lifecycle;
    _wanted = true;
    final generation = ++_generation;
    _lastStatus = '正在启动';
    _notify();
    return _lifecycle = _lifecycle.then((_) => _open(generation));
  }

  Future<void> _open(int generation) async {
    if (!_wanted || generation != _generation) return;
    try {
      final directory = await privateDirectory();
      await directory.create(recursive: true);
      // Connection files must live in app-private storage, not shared Alpine
      // HOME. A later local Host integration needs an explicit private mount.
      await _chmod(directory.path, '700');
      if (!_wanted || generation != _generation) return;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      _directory = directory;
      server.idleTimeout = const Duration(seconds: 10);
      final random = Random.secure();
      _token =
          base64UrlEncode(List<int>.generate(32, (_) => random.nextInt(256)))
              .replaceAll('=', '');
      _descriptor = File('${directory.path}/connection.json');
      await _descriptor!.writeAsString(
          jsonEncode({
            'protocol': dshCliHubProtocol,
            'baseUrl': 'http://127.0.0.1:${server.port}',
            'token': _token,
          }),
          flush: true);
      await _chmod(_descriptor!.path, '600');
      if (!_wanted || generation != _generation) {
        await _close();
        return;
      }
      _seenIds.clear();
      _lastStatus = '等待 DSH 请求';
      server.listen((request) => unawaited(_handle(request, generation)),
          onError: (Object _) {
        if (generation == _generation) unawaited(stop());
      });
    } on Object {
      if (generation == _generation) {
        _wanted = false;
        _lastStatus = '启动失败，请重试';
      }
      await _close();
    }
    _notify();
  }

  static Future<void> _chmod(String path, String mode) async {
    final result = await Process.run(
      Platform.isAndroid ? '/system/bin/chmod' : '/bin/chmod',
      [mode, path],
    );
    if (result.exitCode != 0) {
      throw const FileSystemException('Private permissions unavailable');
    }
  }

  Future<void> stop() {
    _wanted = false;
    _generation++;
    _token = null; // Revoke before awaiting any file/socket cleanup.
    _active?._cancel();
    _lastStatus = busy ? '已撤销连接；等待已启动的只读任务结束' : '已停止';
    _notify();
    return _lifecycle = _lifecycle.then((_) => _close());
  }

  Future<void> _close() async {
    final server = _server;
    final descriptor = _descriptor;
    _server = null;
    _descriptor = null;
    _token = null;
    try {
      if (server != null) await server.close(force: true);
    } on Object {
      // Authority was already revoked. Socket cleanup must not poison the
      // lifecycle queue or emit an unhandled error during widget disposal.
    }
    try {
      if (descriptor != null && await descriptor.exists()) {
        await descriptor.delete();
      }
    } on FileSystemException {
      // A stale descriptor has a revoked token and no listening server.
    }
  }

  void approvePending() {
    final pending = pendingRequest;
    if (!enabled || pending == null) return;
    pending._approval.complete(true);
    _notify();
  }

  void denyPending() {
    final pending = pendingRequest;
    if (pending == null) return;
    pending._approval.complete(false);
    _notify();
  }

  bool _authenticated(HttpRequest request) {
    final expected = _token;
    final supplied = request.headers.value(HttpHeaders.authorizationHeader);
    if (expected == null || supplied == null) return false;
    final target = 'Bearer $expected';
    if (target.length != supplied.length) return false;
    var difference = 0;
    for (var i = 0; i < target.length; i++) {
      difference |= target.codeUnitAt(i) ^ supplied.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<void> _reply(
      HttpRequest request, int code, Map<String, dynamic> value) async {
    try {
      request.response.statusCode = code;
      request.response.headers.contentType = ContentType.json;
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      request.response.headers.set('X-Content-Type-Options', 'nosniff');
      request.response.write(jsonEncode(value));
      await request.response.close();
    } on Object {
      // Disconnected clients and stopped generations do not publish output.
    }
  }

  Future<void> _handle(HttpRequest request, int generation) async {
    try {
      // No browser clients, CORS, DNS names, URL credentials or proxy URLs.
      if (!enabled || generation != _generation || !_authenticated(request)) {
        await _reply(request, 401, {'error': 'unauthorized'});
        return;
      }
      if (request.headers.value('origin') != null ||
          request.headers.value(HttpHeaders.hostHeader) !=
              '127.0.0.1:${_server!.port}' ||
          request.uri.hasQuery ||
          request.uri.hasFragment ||
          request.uri.hasScheme) {
        await _reply(request, 403, {'error': 'originRejected'});
        return;
      }
      final path = request.uri.path;
      if (request.method == 'GET' && path == '/v1/capabilities') {
        await _reply(request, 200, {
          'protocol': dshCliHubProtocol,
          'tools': ['github.repo_list'],
          'approval': 'local-per-request',
          'runtime': 'alpine',
        });
        return;
      }
      if (request.method != 'POST' ||
          !{'/v1/github/repos', '/v1/cancel'}.contains(path)) {
        await _reply(request, 404, {'error': 'notFound'});
        return;
      }
      if (request.headers.contentType?.mimeType != 'application/json' ||
          request.contentLength > 2048) {
        await _reply(request, 400, {'error': 'invalidRequest'});
        return;
      }
      final bytes = <int>[];
      final input = StreamIterator<List<int>>(request);
      try {
        await (() async {
          while (await input.moveNext()) {
            if (bytes.length + input.current.length > 2048) {
              throw const FormatException();
            }
            bytes.addAll(input.current);
          }
        })()
            .timeout(const Duration(seconds: 5));
      } finally {
        await input.cancel();
      }
      final data = jsonDecode(utf8.decode(bytes));
      final keys = path == '/v1/cancel'
          ? {'protocol', 'requestId'}
          : {'protocol', 'requestId', 'limit'};
      if (data is! Map<String, dynamic> ||
          data.keys.toSet().difference(keys).isNotEmpty ||
          data.length != keys.length ||
          data['protocol'] != dshCliHubProtocol ||
          data['requestId'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{8,64}$')
              .hasMatch(data['requestId'] as String)) {
        throw const FormatException();
      }
      final id = data['requestId'] as String;
      // Reading a slow body must not outlive revocation and open new work.
      if (!enabled || generation != _generation) {
        await _reply(request, 401, {'error': 'unauthorized'});
        return;
      }
      if (path == '/v1/cancel') {
        // Remember a cancellation that raced ahead of the original POST.
        if (!_seenIds.contains(id) && _seenIds.length < 128) _seenIds.add(id);
        if (_active?.requestId == id) _active!._cancel();
        _notify();
        await _reply(request, 200, _result(id, 'cancelled'));
        return;
      }
      final limit = data['limit'];
      if (limit is! int || limit < 1 || limit > 20) {
        throw const FormatException();
      }
      if (_seenIds.contains(id) || _seenIds.length >= 128 || busy) {
        if (_seenIds.length >= 128) {
          _lastStatus = '连接请求额度已用完，请停止后重新启用';
          _notify();
        }
        await _reply(request, 409, {'error': 'busyOrReplayed'});
        return;
      }
      _seenIds.add(id);
      final active = DshCliHubPendingRequest(id, limit);
      _active = active;
      _lastStatus = '等待手机批准';
      _notify();
      final result = await Future.any([
        _run(active, generation),
        active._cancellation.future.then((_) => _result(id, 'cancelled')),
      ]);
      if (generation == _generation) {
        _lastStatus = switch (result['status']) {
          'succeeded' => '查询成功：${(result['repositories'] as List).length} 个仓库',
          'denied' => '已拒绝或审批超时',
          'cancelled' => busy ? '已取消；等待只读任务结束' : '已取消',
          _ => '查询失败，请在 CLI Hub 检查 Alpine 和 GitHub 登录',
        };
        _notify();
      }
      // Revocation can happen after execution resolves but before this
      // continuation is scheduled. Recheck at the actual response boundary.
      await _reply(
        request,
        200,
        enabled && generation == _generation && !active._cancelled
            ? result
            : _result(id, 'cancelled'),
      );
    } on Object {
      await _reply(request, 400, {'error': 'invalidRequest'});
    }
  }

  Map<String, dynamic> _result(String id, String status,
          {String? failureKind,
          String? evidenceId,
          List<Map<String, dynamic>> repositories = const []}) =>
      {
        'protocol': dshCliHubProtocol,
        'requestId': id,
        'status': status,
        'repositories': repositories,
        if (failureKind != null) 'failureKind': failureKind,
        if (evidenceId != null) 'evidenceId': evidenceId,
      };

  Future<Map<String, dynamic>> _run(
      DshCliHubPendingRequest active, int generation) async {
    final id = active.requestId;
    try {
      final approved =
          await active._approval.future.timeout(approvalTimeout, onTimeout: () {
        if (!active._approval.isCompleted) active._approval.complete(false);
        return false;
      });
      if (active._cancelled || !enabled || generation != _generation) {
        return _result(id, 'cancelled');
      }
      if (!approved) {
        return _result(id, 'denied', failureKind: 'approvalDenied');
      }
      active._executing = true;
      _lastStatus = '执行只读查询';
      _notify();
      final runner = ActionRunner(
          workspaceRootPath: _directory!.path,
          evidenceStore: evidenceStore,
          cliHubTaskInvoker: (taskKind, payload) {
            // ActionRunner may await catalog loading. Check again at the final
            // native dispatch boundary so stop/cancel during preflight wins.
            if (active._cancelled || !enabled || generation != _generation) {
              return Future.value(<String, dynamic>{
                'success': false,
                'status': 'cancelled',
                'failureKind': 'cancelled',
              });
            }
            return cliHubTaskInvoker(taskKind, payload);
          });
      final result = await runner.run(ActionSchema(
        actionName: MobileCodeAction.cliHubTaskStart,
        requestId: 'dsh-$generation-$id',
        paramsSummary:
            'DSH github.repo_list; locally approved; limit=${active.limit}',
        // Approval was resolved on the device above, never from HTTP input.
        params: {
          'cliId': 'github-cli',
          'taskKind': 'github_cli_execute',
          'maxOutputBytes': 32768,
          'payload': {
            'commandId': 'repo_list',
            'limit': active.limit,
            'approved': true
          }
        },
      ));
      if (active._cancelled || !enabled || generation != _generation) {
        return _result(id, 'cancelled');
      }
      if (!result.success) {
        const safeKinds = {
          'dependencyMissing',
          'authFailed',
          'timeout',
          'commandBlocked',
          'processFailed',
          'runtimeLost',
          'cancelled'
        };
        return _result(id, 'failed',
            evidenceId: result.evidence.evidenceId,
            failureKind: safeKinds.contains(result.evidence.failureKind)
                ? result.evidence.failureKind
                : 'runtimeFailed');
      }
      final decoded =
          jsonDecode(result.evidence.metadata['stdout'] as String? ?? '');
      if (decoded is! List ||
          decoded.length > active.limit ||
          result.evidence.metadata['stdoutTruncated'] == true) {
        throw const FormatException();
      }
      final repositories = decoded.map((row) {
        if (row is! Map ||
            row['nameWithOwner'] is! String ||
            row['url'] is! String ||
            row['isPrivate'] is! bool ||
            (row['description'] != null && row['description'] is! String)) {
          throw const FormatException();
        }
        final name = row['nameWithOwner'] as String;
        final url = Uri.tryParse(row['url'] as String);
        if (!RegExp(r'^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$')
                .hasMatch(name) ||
            name.split('/').any((part) => part == '.' || part == '..') ||
            url == null ||
            url.scheme != 'https' ||
            url.host != 'github.com' ||
            url.userInfo.isNotEmpty ||
            url.hasPort ||
            url.hasQuery ||
            url.hasFragment ||
            url.path != '/$name') {
          throw const FormatException();
        }
        final description = row['description'] as String? ?? '';
        return <String, dynamic>{
          'nameWithOwner': name,
          'url': url.toString(),
          'isPrivate': row['isPrivate'],
          'description': description.substring(0, min(description.length, 500))
        };
      }).toList();
      return _result(id, 'succeeded',
          evidenceId: result.evidence.evidenceId, repositories: repositories);
    } on Object {
      return _result(id, active._cancelled ? 'cancelled' : 'failed',
          failureKind: 'invalidRuntimeResult');
    } finally {
      if (identical(_active, active)) _active = null;
      if (generation == _generation) {
        _lastStatus = enabled ? '查询已结束，等待下一次请求' : '已停止';
      }
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
