import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/core/evidence/action_evidence_store.dart';
import 'package:mobile_agent/services/dsh_cli_hub_bridge_service.dart';

// These are actual loopback protocol tests, not widget HTTP mocks.
class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late DshCliHubBridgeService bridge;
  late Map<String, dynamic> connection;
  late ActionEvidenceStore evidence;
  var calls = 0;
  Map<String, dynamic>? lastPayload;
  Future<Map<String, dynamic>> Function()? runtime;
  final repository = {
    'nameWithOwner': 'sample/demo',
    'url': 'https://github.com/sample/demo',
    'isPrivate': true,
    'description': 'Fixture only'
  };

  Future<(int, Map<String, dynamic>)> request(
    String path, {
    String method = 'POST',
    Map<String, dynamic>? body,
    String? authorization,
    String? origin,
    String? host,
    Map<String, dynamic>? descriptor,
  }) async {
    final selected = descriptor ?? connection;
    final client = _LoopbackHttpOverrides().createHttpClient(null);
    try {
      final req = await client.openUrl(
          method, Uri.parse('${selected['baseUrl']}$path'));
      req.headers.set(HttpHeaders.authorizationHeader,
          authorization ?? 'Bearer ${selected['token']}');
      if (origin != null) req.headers.set('origin', origin);
      if (host != null) req.headers.set('host', host);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close();
      return (
        res.statusCode,
        jsonDecode(await utf8.decoder.bind(res).join()) as Map<String, dynamic>
      );
    } finally {
      client.close(force: true);
    }
  }

  Map<String, dynamic> query(String id, {int limit = 2}) => {
        'protocol': dshCliHubProtocol,
        'requestId': id,
        'limit': limit,
      };
  Future<void> pending() async {
    for (var i = 0; i < 200; i++) {
      if (bridge.pendingRequest != null) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Expected local approval request');
  }

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('mobilecode-dsh-test-');
    calls = 0;
    lastPayload = null;
    runtime = null;
    evidence = ActionEvidenceStore();
    bridge = DshCliHubBridgeService(
        privateDirectory: () async => temporary,
        evidenceStore: evidence,
        cliHubTaskInvoker: (kind, payload) async {
          expect(kind, 'github_cli_execute');
          calls++;
          lastPayload = payload;
          return runtime != null
              ? runtime!()
              : {
                  'success': true,
                  'exitCode': 0,
                  'stdout': jsonEncode([repository]),
                  'stderr': '',
                };
        });
    await bridge.start();
    expect(bridge.enabled, isTrue);
    connection = jsonDecode(
            await File('${temporary.path}/connection.json').readAsString())
        as Map<String, dynamic>;
  });
  tearDown(() async {
    await bridge.stop();
    bridge.dispose();
    await temporary.delete(recursive: true);
  });

  test(
      'private descriptor, authenticated capabilities, no broad helper surface',
      () async {
    expect(connection.keys.toSet(), {'protocol', 'baseUrl', 'token'});
    expect(connection['token'], matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(
        (await File('${temporary.path}/connection.json').stat()).mode & 0x1ff,
        0x180);
    expect((await temporary.stat()).mode & 0x1ff, 0x1c0);
    final capability = await request('/v1/capabilities', method: 'GET');
    expect(capability.$1, 200);
    expect(capability.$2['tools'], ['github.repo_list']);
    expect(jsonEncode(capability.$2), isNot(contains(connection['token'])));
    expect((await request('/v1/execute', body: {})).$1, 404);
    expect(calls, 0);
  });

  test('unauthorized, browser origin, forged host, and query rejected',
      () async {
    expect(
        (await request('/v1/capabilities',
                method: 'GET', authorization: 'Bearer invalid'))
            .$1,
        401);
    expect(
        (await request('/v1/capabilities',
                method: 'GET', origin: 'https://example.test'))
            .$1,
        403);
    expect(
        (await request('/v1/capabilities', method: 'GET', host: 'example.test'))
            .$1,
        403);
    expect((await request('/v1/capabilities?x=1', method: 'GET')).$1, 403);
    expect(calls, 0);
  });

  test(
      'strict schema rejects caller approval, commands, malformed IDs and limits',
      () async {
    final bodies = <Map<String, dynamic>>[
      {...query('schema-0001'), 'approved': true},
      {...query('schema-0002'), 'command': 'echo unsafe'},
      {...query('schema-0003'), 'token': 'not-a-secret'},
      query('short'),
      query('schema-0004', limit: 0),
      query('schema-0005', limit: 21),
      {...query('schema-0006'), 'limit': 1.5},
      {...query('schema-0007'), 'protocol': 'unknown'},
      {...query('schema-0008'), 'padding': 'a' * 2048},
    ];
    for (final body in bodies) {
      expect((await request('/v1/github/repos', body: body)).$1, 400);
    }
    expect(calls, 0);
    expect(bridge.pendingRequest, isNull);
  });

  test('only explicit local approval reaches ActionRunner and typed CLI',
      () async {
    final result = request('/v1/github/repos', body: query('approval-0001'));
    await pending();
    expect(calls, 0);
    expect(bridge.pendingRequest!.limit, 2);
    bridge.approvePending();
    final response = await result;
    expect(response.$1, 200);
    expect(response.$2['status'], 'succeeded');
    expect(response.$2['repositories'], [repository]);
    expect(lastPayload!['approved'], isTrue);
    expect(lastPayload!['commandId'], 'repo_list');
    expect(lastPayload!['limit'], 2);
    expect(lastPayload!.containsKey('command'), isFalse);
    expect(evidence.length, 1);
    expect(evidence.records.single.paramsSummary, contains('locally approved'));
    expect(bridge.lastStatus, '查询成功：1 个仓库');
  });

  test('denial never starts runtime, and request IDs cannot be replayed',
      () async {
    final result = request('/v1/github/repos', body: query('denied-0001'));
    await pending();
    bridge.denyPending();
    expect((await result).$2['status'], 'denied');
    expect((await request('/v1/github/repos', body: query('denied-0001'))).$1,
        409);
    expect(calls, 0);
  });

  test('cancel pending request and cancel-before-request prevent approval',
      () async {
    final result = request('/v1/github/repos', body: query('cancel-0001'));
    await pending();
    await request('/v1/cancel',
        body: {'protocol': dshCliHubProtocol, 'requestId': 'cancel-0001'});
    expect((await result).$2['status'], 'cancelled');
    bridge.approvePending();
    await request('/v1/cancel',
        body: {'protocol': dshCliHubProtocol, 'requestId': 'cancel-0002'});
    expect((await request('/v1/github/repos', body: query('cancel-0002'))).$1,
        409);
    expect(calls, 0);
  });

  test(
      'in-flight cancellation drops result and retains busy gate until native ends',
      () async {
    final completion = Completer<Map<String, dynamic>>();
    runtime = () => completion.future;
    final result = request('/v1/github/repos', body: query('running-0001'));
    await pending();
    bridge.approvePending();
    while (calls == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await request('/v1/cancel',
        body: {'protocol': dshCliHubProtocol, 'requestId': 'running-0001'});
    final cancelled = await result;
    expect(cancelled.$2['status'], 'cancelled');
    expect(cancelled.$2['repositories'], isEmpty);
    expect(bridge.busy, isTrue);
    expect((await request('/v1/github/repos', body: query('running-0002'))).$1,
        409);
    completion.complete({
      'success': true,
      'stdout': jsonEncode([repository])
    });
    for (var i = 0; i < 100 && bridge.busy; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(bridge.busy, isFalse);
  });

  test('stop removes descriptor and restart rotates authority', () async {
    final old = Map<String, dynamic>.from(connection);
    await bridge.stop();
    expect(bridge.enabled, isFalse);
    expect(await File('${temporary.path}/connection.json').exists(), isFalse);
    await bridge.start();
    connection = jsonDecode(
            await File('${temporary.path}/connection.json').readAsString())
        as Map<String, dynamic>;
    expect(connection['token'], isNot(old['token']));
    expect(
        (await request('/v1/capabilities',
                method: 'GET', authorization: 'Bearer ${old['token']}'))
            .$1,
        401);
  });

  test('runtime stderr and arbitrary errors never cross bridge', () async {
    runtime = () async => {
          'success': false,
          'status': 'failed',
          'failureKind': 'authFailed',
          'stderr': 'private-runtime-error',
          'stdout': ''
        };
    final result = request('/v1/github/repos', body: query('failure-0001'));
    await pending();
    bridge.approvePending();
    final response = (await result).$2;
    expect(response['status'], 'failed');
    expect(response['failureKind'], 'authFailed');
    expect(jsonEncode(response), isNot(contains('private-runtime-error')));
  });

  test('malformed runtime data fails closed', () async {
    runtime = () async => {
          'success': true,
          'stdout': jsonEncode([
            {...repository, 'url': 'https://example.test/unsafe'}
          ])
        };
    final result = request('/v1/github/repos', body: query('output-0001'));
    await pending();
    bridge.approvePending();
    expect((await result).$2['failureKind'], 'invalidRuntimeResult');
  });

  test('stop during startup cannot leave a listening generation', () async {
    await bridge.stop();
    final starting = bridge.start();
    final stopping = bridge.stop();
    await Future.wait([starting, stopping]);
    expect(bridge.enabled, isFalse);
    expect(await File('${temporary.path}/connection.json').exists(), isFalse);
  });

  test('approval expiration is a denial and never reaches native', () async {
    final invoker = bridge.cliHubTaskInvoker;
    await bridge.stop();
    bridge.dispose();
    bridge = DshCliHubBridgeService(
      privateDirectory: () async => temporary,
      cliHubTaskInvoker: invoker,
      approvalTimeout: const Duration(milliseconds: 50),
    );
    await bridge.start();
    connection = jsonDecode(
            await File('${temporary.path}/connection.json').readAsString())
        as Map<String, dynamic>;
    final response =
        await request('/v1/github/repos', body: query('timeout-0001'));
    expect(response.$2['status'], 'denied');
    bridge.approvePending();
    expect(calls, 0);
    expect(bridge.pendingRequest, isNull);
  });

  test('stop immediately after approval prevents native preflight dispatch',
      () async {
    final result = request('/v1/github/repos', body: query('preflight-0001'))
        .then<Object?>((value) => value, onError: (Object _) => null);
    await pending();
    bridge.approvePending();
    await bridge.stop();
    await result;
    expect(calls, 0);
    expect(bridge.pendingRequest, isNull);
  });

  test(
      'Node plugin transport reaches Dart bridge and ActionRunner after approval',
      () async {
    final probe =
        File('../packages/dsh-mobilecode-clihub/scripts/call-once.mjs')
            .absolute;
    expect(await probe.exists(), isTrue);
    final process = await Process.start(
        'node', [probe.path, '${temporary.path}/connection.json', '2']);
    final output = utf8.decoder.bind(process.stdout).join();
    final errors = utf8.decoder.bind(process.stderr).join();
    try {
      await pending();
      expect(calls, 0);
      bridge.approvePending();
      expect(await process.exitCode.timeout(const Duration(seconds: 10)), 0);
      expect(jsonDecode(await output), {'status': 'succeeded', 'count': 1});
      expect(await errors, isEmpty);
      expect(calls, 1);
      expect(evidence.length, 1);
    } finally {
      process.kill();
    }
  });

  test('Node plugin transport respects the phone denial', () async {
    final probe =
        File('../packages/dsh-mobilecode-clihub/scripts/call-once.mjs')
            .absolute;
    final process = await Process.start(
        'node', [probe.path, '${temporary.path}/connection.json', '2']);
    final output = utf8.decoder.bind(process.stdout).join();
    final errors = utf8.decoder.bind(process.stderr).join();
    try {
      await pending();
      bridge.denyPending();
      await process.exitCode.timeout(const Duration(seconds: 10));
      final result = jsonDecode(await output) as Map<String, dynamic>;
      expect(result['status'], 'denied');
      expect(result['count'], 0);
      expect(await errors, isEmpty);
      expect(calls, 0);
    } finally {
      process.kill();
    }
  });

  test('replay ledger is bounded and requires explicit rekey at capacity',
      () async {
    for (var index = 0; index < 128; index++) {
      await request('/v1/cancel', body: {
        'protocol': dshCliHubProtocol,
        'requestId': 'bounded-id-$index',
      });
    }
    expect(
        (await request('/v1/github/repos', body: query('bounded-overflow'))).$1,
        409);
    expect(bridge.lastStatus, contains('请求额度已用完'));
    expect(calls, 0);
  });
}
