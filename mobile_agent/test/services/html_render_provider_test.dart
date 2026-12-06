import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mobile_agent/services/html_render_provider.dart';

void main() {
  test('render request carries the artifact contract', () {
    final request = HtmlRenderRequest(
      sourceUrl: 'file:///workspace/index.html',
      viewportWidth: 390,
      viewportHeight: 844,
      deviceScaleFactor: 2,
      format: HtmlRenderFormat.mp4,
      inlineHtml: '<!doctype html><html></html>',
    );

    expect(request.toPlatformArguments(), containsPair('format', 'mp4'));
    expect(
        request.toPlatformArguments(), containsPair('inlineHtml', isNotEmpty));
    expect(request.format.mimeType, 'video/mp4');
  });

  test('PPTX provider carries slide navigation and visual mode', () {
    const request = HtmlRenderRequest(
      sourceUrl: 'file:///workspace/deck/index.html',
      viewportWidth: 1920,
      viewportHeight: 1080,
      format: HtmlRenderFormat.pptx,
      slideCount: 8,
      slideAspectRatio: '16:9',
      pptxMode: HtmlPptxMode.visual,
    );
    final arguments = request.toPlatformArguments();
    final provider = HtmlPptxRenderProvider(
      endpoint: Uri.parse('http://127.0.0.1:8792/v1/render/pptx'),
    );

    expect(arguments, containsPair('format', 'pptx'));
    expect(arguments, containsPair('slideCount', 8));
    expect(arguments, containsPair('pptxMode', 'visual'));
    expect(provider.engine, 'html_pptx');
    expect(provider.outputFormat, HtmlRenderFormat.pptx);
  });

  test('fromBytes and artifact store preserve verified bytes', () async {
    final request = HtmlRenderRequest(
      sourceUrl: 'file:///workspace/index.html',
      viewportWidth: 390,
      viewportHeight: 844,
      format: HtmlRenderFormat.pdf,
    );
    final artifact = await HtmlRenderArtifact.fromBytes(
      <int>[37, 80, 68, 70, 45, 49, 46, 55],
      request,
      backend: 'test_worker',
    );
    final directory =
        await Directory.systemTemp.createTemp('mobilecode-artifact-test-');
    addTearDown(() => directory.delete(recursive: true));

    final stored = await const HtmlArtifactStore().materialize(
      artifact,
      directory: directory,
      fileName: 'preview output.pdf',
    );

    expect(stored.path, endsWith('preview_output.pdf'));
    expect(stored.format, HtmlRenderFormat.pdf);
    expect(stored.bytes, 8);
    expect(stored.sha256, isNotEmpty);
    expect(await File(stored.path).readAsBytes(),
        <int>[37, 80, 68, 70, 45, 49, 46, 55]);
  });

  test('HyperFrames provider downloads and verifies a worker artifact',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      if (request.method == 'POST') {
        await request.drain();
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'success': true,
            'backend': 'test_hyperframes_worker',
            'artifactUrl':
                'http://127.0.0.1:${server.port}/v1/render/artifacts/test',
            'metadata': {'engine': 'hyperframes'},
          }),
        );
      } else {
        request.response.headers.contentType = ContentType('video', 'mp4');
        request.response.add(<int>[0, 1, 2, 3]);
      }
      await request.response.close();
    });

    final artifact = await HyperFramesHtmlRenderProvider(
      endpoint: Uri.parse('http://127.0.0.1:${server.port}/v1/render/html'),
    ).render(
      const HtmlRenderRequest(
        sourceUrl: 'http://worker-visible.test/index.html',
        viewportWidth: 390,
        viewportHeight: 844,
        format: HtmlRenderFormat.mp4,
      ),
    );

    expect(artifact.backend, 'test_hyperframes_worker');
    expect(artifact.format, HtmlRenderFormat.mp4);
    expect(artifact.mimeType, 'video/mp4');
    expect(artifact.bytes, 4);
    expect(artifact.sha256, hasLength(64));
  });

  group('canonical contentDigest', () {
    test('matches the Python worker cross-language vectors', () {
      expect(
        computeFilesContentDigest({
          'styles/app.css': 'body{margin:0}',
          'index.html': '<h1>Moti</h1>',
        }),
        '2a3b577efca555a9b54e51aac4ff8f63bf225ab5360a43fa7bd4a5a0dd324f11',
      );
      expect(
        computeFilesContentDigest({'index.html': '<p>é</p>'}),
        'bd0755b9ba12d188d7cfbc9f20053ba510fe929cde3be9649d8f71ef6dd94dc5',
      );
    });

    test('is order independent and content sensitive', () {
      final a = computeFilesContentDigest({'a.css': 'x', 'b.js': 'y'});
      final b = computeFilesContentDigest({'b.js': 'y', 'a.css': 'x'});
      final c = computeFilesContentDigest({'a.css': 'x', 'b.js': 'z'});
      expect(a, b);
      expect(a, isNot(c));
      expect(a, hasLength(64));
    });

    test('collectHtmlProjectFiles keeps sources and skips build dirs',
        () async {
      final dir = await Directory.systemTemp.createTemp('moti-collect-');
      addTearDown(() => dir.delete(recursive: true));
      Future<void> put(String rel, String content) async {
        final file = File('${dir.path}/$rel');
        await file.parent.create(recursive: true);
        await file.writeAsString(content);
      }

      await put('index.html', '<h1>Moti</h1>');
      await put('styles/app.css', 'body{margin:0}');
      await put('node_modules/x/index.js', 'skip');
      await put('.git/config', 'skip');
      await put('build/out.html', 'skip');
      await put('exports/a.json', 'skip');
      await put('tmp/a.txt', 'skip');
      await put('.mobilecode_cache/a.js', 'skip');
      await put('image.png', 'binary');

      final files = await collectHtmlProjectFiles(dir);
      expect(files.keys, ['index.html', 'styles/app.css']);
      expect(
        await computeProjectContentDigest(dir),
        '2a3b577efca555a9b54e51aac4ff8f63bf225ab5360a43fa7bd4a5a0dd324f11',
      );
    });

    test('collectHtmlProjectFiles enforces file and byte limits', () async {
      final dir = await Directory.systemTemp.createTemp('moti-limits-');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/a.html').writeAsString('a' * 64);
      await File('${dir.path}/b.css').writeAsString('b');
      expect(
        () => collectHtmlProjectFiles(dir, maxFiles: 1),
        throwsA(isA<HtmlRenderException>().having(
            (e) => e.errorKind, 'kind', HtmlRenderErrorKind.contentError)),
      );
      expect(
        () => collectHtmlProjectFiles(dir, maxTotalBytes: 10),
        throwsA(isA<HtmlRenderException>()),
      );
    });
  });

  test('request carries project bundle and render options', () {
    const request = HtmlRenderRequest(
      sourceUrl: 'http://127.0.0.1:1/index.html',
      viewportWidth: 1920,
      viewportHeight: 1080,
      format: HtmlRenderFormat.mp4,
      projectFiles: {'index.html': '<h1>Moti</h1>'},
      contentDigest: 'abc',
      fps: 30,
      quality: 'looks',
      composition: 'scenes/intro.html',
    );
    final args = request.toPlatformArguments();
    expect(args['projectFiles'], {'index.html': '<h1>Moti</h1>'});
    expect(args['contentDigest'], 'abc');
    expect(args['fps'], 30);
    expect(args['quality'], 'looks');
    expect(args['composition'], 'scenes/intro.html');
    expect(args['verify'], true);
    final legacy = const HtmlRenderRequest(
      sourceUrl: 'x',
      viewportWidth: 1,
      viewportHeight: 1,
    ).toPlatformArguments();
    expect(legacy.containsKey('projectFiles'), false);
    expect(legacy.containsKey('fps'), false);
  });

  group('HtmlWorkerRenderProvider error separation', () {
    Future<HttpServer> serve(
        Future<void> Function(HttpRequest request) handler) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await handler(request);
        await request.response.close();
      });
      return server;
    }

    Future<void> reply(HttpRequest request, int status, Object body,
        {bool drain = true}) async {
      if (drain && request.method == 'POST') await request.drain();
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
    }

    HyperFramesHtmlRenderProvider providerFor(HttpServer server,
            {String? token}) =>
        HyperFramesHtmlRenderProvider(
          endpoint: Uri.parse('http://127.0.0.1:${server.port}/v1/render/html'),
          authToken: token,
          timeout: const Duration(seconds: 5),
        );

    const mp4Request = HtmlRenderRequest(
      sourceUrl: 'http://127.0.0.1/index.html',
      viewportWidth: 1920,
      viewportHeight: 1080,
      format: HtmlRenderFormat.mp4,
      projectFiles: {'index.html': '<h1>Moti</h1>'},
      contentDigest: 'digest-1',
    );

    test('POST /v1/render/html sends explicit Content-Length without chunked',
        () async {
      String? contentLengthHeader;
      int? requestContentLength;
      String? transferEncodingHeader;
      bool? chunkedTransferEncoding;
      List<int>? rawBodyBytes;
      final server = await serve((request) async {
        if (request.method == 'POST') {
          contentLengthHeader =
              request.headers.value(HttpHeaders.contentLengthHeader);
          requestContentLength = request.contentLength;
          transferEncodingHeader =
              request.headers.value(HttpHeaders.transferEncodingHeader);
          chunkedTransferEncoding = request.headers.chunkedTransferEncoding;
          rawBodyBytes = await request.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          await reply(
            request,
            200,
            {
              'success': true,
              'artifactBase64': base64Encode(<int>[0, 1, 2, 3]),
              'contentDigest': 'digest-utf8',
              'verifiedCurrentRender': true,
            },
            drain: false,
          );
        }
      });

      final utf8Request = const HtmlRenderRequest(
        sourceUrl: 'http://127.0.0.1/index.html',
        viewportWidth: 1080,
        viewportHeight: 1920,
        format: HtmlRenderFormat.mp4,
        projectFiles: {'index.html': '<h1>Moti 动画 ✨</h1>'},
        contentDigest: 'digest-utf8',
      );
      await providerFor(server).render(utf8Request);

      expect(rawBodyBytes, isNotNull);
      expect(rawBodyBytes!.length, greaterThan(0));
      expect(contentLengthHeader, isNotNull);
      final parsedLength = int.tryParse(contentLengthHeader!);
      expect(parsedLength, isNotNull);
      expect(parsedLength, greaterThan(0));
      expect(parsedLength, rawBodyBytes!.length);
      expect(requestContentLength, rawBodyBytes!.length);
      expect(chunkedTransferEncoding, isFalse);
      expect(
        transferEncodingHeader?.toLowerCase().contains('chunked') ?? false,
        isFalse,
      );
      final decoded =
          jsonDecode(utf8.decode(rawBodyBytes!)) as Map<String, dynamic>;
      expect(decoded['protocolVersion'], 'moti.html-render.v1');
      expect(
        (decoded['request'] as Map<String, dynamic>)['projectFiles'],
        {'index.html': '<h1>Moti 动画 ✨</h1>'},
      );
    });

    test('503 unknown status is infrastructure, not an HTML error', () async {
      final server = await serve((r) => reply(r, 503, {
            'success': false,
            'status': 'unknown',
            'errorKind': 'infrastructure_error',
            'error': 'render queue busy',
          }));
      await expectLater(
        providerFor(server).render(mp4Request),
        throwsA(isA<HtmlRenderException>()
            .having((e) => e.errorKind, 'kind',
                HtmlRenderErrorKind.infrastructureError)
            .having((e) => e.isUnknownInfrastructure, 'unknown', true)
            .having((e) => e.statusCode, 'status', 503)
            .having((e) => e.recoveryActions, 'recovery', isNotEmpty)),
      );
    });

    test('unreachable worker is classified as infrastructure', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final provider = HyperFramesHtmlRenderProvider(
        endpoint: Uri.parse('http://127.0.0.1:$port/v1/render/html'),
        timeout: const Duration(seconds: 3),
      );
      await expectLater(
        provider.render(mp4Request),
        throwsA(isA<HtmlRenderException>()
            .having((e) => e.isUnknownInfrastructure, 'unknown', true)
            .having((e) => e.recoveryActions.single, 'recovery',
                contains('127.0.0.1:8790'))),
      );
    });

    test('422 content_error surfaces defects', () async {
      final server = await serve((r) => reply(r, 422, {
            'success': false,
            'status': 'failed',
            'errorKind': 'content_error',
            'error': 'verifier gate failed',
            'contentDigest': 'digest-1',
            'defects': [
              {
                'code': 'blackout_window',
                'summary': 'Frames 1.0s-2.0s are black',
                'timeRangeSec': [1, 2],
              }
            ],
          }));
      await expectLater(
        providerFor(server).render(mp4Request),
        throwsA(isA<HtmlRenderException>()
            .having((e) => e.errorKind, 'kind',
                HtmlRenderErrorKind.contentError)
            .having((e) => e.isUnknownInfrastructure, 'unknown', false)
            .having((e) => e.defects.single.code, 'code', 'blackout_window')
            .having((e) => e.defects.single.timeRangeSec, 'range', [1.0, 2.0])
            .having((e) => e.contentDigest, 'digest', 'digest-1')),
      );
    });

    test('401 is authFailed', () async {
      final server = await serve((r) => reply(r, 401, {
            'success': false,
            'errorKind': 'auth_failed',
            'error': 'bad token',
          }));
      await expectLater(
        providerFor(server, token: 'wrong').render(mp4Request),
        throwsA(isA<HtmlRenderException>().having(
            (e) => e.errorKind, 'kind', HtmlRenderErrorKind.authFailed)),
      );
    });

    test('success strips verifier scores and binds the verified digest',
        () async {
      Map<String, dynamic>? received;
      final server = await serve((request) async {
        if (request.method == 'POST') {
          received = jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>;
          await reply(request, 200, {
            'success': true,
            'protocolVersion': 'moti.html-render.v1',
            'backend': 'moti_hyperframes_worker',
            'artifactUrl': '/v1/render/artifacts/a1/output.mp4',
            'contentDigest': 'digest-1',
            'verifiedCurrentRender': true,
            'keyframeStripUrl': '/v1/render/artifacts/a1/keyframes.png',
            'verification': {
              'passed': true,
              'status': 'passed',
              'contentDigest': 'digest-1',
              'defects': <Object>[],
              'rawScore': 0.93,
            },
            'metadata': {
              'engine': 'hyperframes',
              'dinoScore': 0.8,
              'verifierWeights': {'a': 1},
              'nested': {'pixelDiff': 'x', 'keep': 1},
            },
          }, drain: false);
        } else {
          request.response.headers.contentType = ContentType('video', 'mp4');
          request.response.add(<int>[0, 1, 2, 3, 4]);
        }
      });
      final artifact = await providerFor(server).render(mp4Request);

      expect(received!['protocolVersion'], 'moti.html-render.v1');
      final sent = received!['request'] as Map<String, dynamic>;
      expect(sent['projectFiles'], {'index.html': '<h1>Moti</h1>'});
      expect(sent['contentDigest'], 'digest-1');
      expect(artifact.bytes, 5);
      expect(artifact.contentDigest, 'digest-1');
      expect(artifact.verifiedCurrentRender, true);
      expect(artifact.keyframeStripUrl,
          'http://127.0.0.1:${server.port}/v1/render/artifacts/a1/keyframes.png');
      final encoded = jsonEncode(artifact.metadata);
      for (final key in ['rawScore', 'dinoScore', 'verifierWeights', 'pixelDiff']) {
        expect(encoded, isNot(contains(key)));
      }
      expect(artifact.metadata['verification'], isA<Map<String, dynamic>>());
      expect((artifact.metadata['nested'] as Map)['keep'], 1);
      expect(artifact.isStaleForDigest('digest-1'), false);
      expect(artifact.isStaleForDigest('digest-2'), true);
    });

    test('render for a different digest is never marked verified', () async {
      final server = await serve((request) async {
        await reply(request, 200, {
          'success': true,
          'artifactBase64': base64Encode(<int>[9, 9]),
          'contentDigest': 'older-digest',
          'verifiedCurrentRender': true,
        });
      });
      final artifact = await providerFor(server).render(mp4Request);
      expect(artifact.verifiedCurrentRender, false);
      expect(artifact.isStaleForDigest('digest-1'), true);
    });

    test('checkHealth parses /v1/health with Bearer auth', () async {
      String? auth;
      String? path;
      final server = await serve((request) async {
        auth = request.headers.value(HttpHeaders.authorizationHeader);
        path = request.uri.path;
        await reply(request, 200, {
          'ok': true,
          'service': 'moti_hyperframes_worker',
          'renderConcurrency': 2,
          'activeRenders': 1,
          'availableRenderSlots': 1,
          'capabilities': ['mp4', 'projectFiles', 'contentDigest'],
        });
      });
      final health = await providerFor(server, token: 'secret').checkHealth();
      expect(path, '/v1/health');
      expect(auth, 'Bearer secret');
      expect(health.ok, true);
      expect(health.service, 'moti_hyperframes_worker');
      expect(health.renderConcurrency, 2);
      expect(health.availableRenderSlots, 1);
      expect(health.capabilities, contains('contentDigest'));
    });

    test('checkHealth reports an offline worker without throwing', () async {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final health = await HyperFramesHtmlRenderProvider(
        endpoint: Uri.parse('http://127.0.0.1:$port/v1/render/html'),
      ).checkHealth(timeout: const Duration(seconds: 2));
      expect(health.ok, false);
      expect(health.error, contains('127.0.0.1:8790'));
    });
  });
}
