import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/deepseek_flash_vision_service.dart';
import 'package:mobile_agent/services/model_provider_preset_service.dart';

Uint8List _validPng() => Uint8List.fromList(
      const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    );

void main() {
  group('DeepSeekFlashVisionService', () {
    test('sends an inference-only image request and returns structured facts',
        () async {
      Map<String, dynamic>? capturedBody;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        capturedBody = jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'summary': 'Synthetic screen with three geometric controls.',
                  'objects': [
                    {
                      'label': 'button',
                      'attributes': ['blue', 'rectangular'],
                      'confidence': 0.94,
                    },
                  ],
                  'visibleText': ['SCREEN TITLE'],
                  'warnings': ['synthetic test content'],
                  'confidence': 0.91,
                }),
              },
            },
          ],
        }));
        await request.response.close();
      });

      final service = DeepSeekFlashVisionService.direct(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        apiKey: 'unit-test-placeholder',
      );
      const scopeId = 'vision-request-1';
      final approval = DeepSeekVisionApproval(
        scopeId: scopeId,
        approvedAt: DateTime.now(),
      );
      final result = await service.observeImage(
        imageBytes: _validPng(),
        mimeType: 'image/png',
        taskText: 'Return structured visual facts.',
        scopeId: scopeId,
        approval: approval,
        mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
      );

      expect(capturedBody, isNotNull);
      expect(
        capturedBody!['model'],
        ModelProviderPresetService.deepSeekFlashVisionModel,
      );
      expect(capturedBody!.containsKey('tools'), isFalse);
      expect(capturedBody!['thinking'], {'type': 'disabled'});
      final messages = capturedBody!['messages'] as List<dynamic>;
      final userContent =
          (messages.last as Map<String, dynamic>)['content'] as List<dynamic>;
      final imagePart = userContent.last as Map<String, dynamic>;
      final imageUrl = imagePart['image_url'] as Map<String, dynamic>;
      expect(imageUrl['url'], startsWith('data:image/png;base64,'));

      expect(result.observation.objects.single.label, 'button');
      expect(result.observation.visibleText, ['SCREEN TITLE']);
      expect(result.observation.responseDigest, hasLength(64));
      final evidence = jsonEncode(result.evidenceMetadata);
      expect(evidence, isNot(contains('Synthetic screen')));
      expect(evidence, isNot(contains('SCREEN TITLE')));
      expect(evidence, isNot(contains('unit-test-placeholder')));
      expect(evidence, isNot(contains('data:image')));
      expect(result.evidenceMetadata['toolSurface'], 'none');

      await expectLater(
        service.observeImage(
          imageBytes: _validPng(),
          mimeType: 'image/png',
          taskText: 'Return structured visual facts.',
          scopeId: scopeId,
          approval: approval,
          mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'cloud_media_approval_required',
          ),
        ),
      );

      await server.close(force: true);
    });

    test('uses managed relay envelope without requiring a provider key',
        () async {
      Map<String, dynamic>? capturedEnvelope;
      String? capturedAuthorization;
      String? capturedProviderHeader;
      String? capturedPath;
      String? capturedCapabilityBody;
      final requestedPaths = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestedPaths.add(request.uri.path);
        if (request.uri.path == '/v1/capabilities') {
          capturedCapabilityBody = await utf8.decoder.bind(request).join();
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({
            'schema': 'mobilecode.relay.capabilities.v1',
            'providers': {
              'deepSeek': {
                'chat': true,
                'vision': true,
                'visionModels': [
                  ModelProviderPresetService.deepSeekFlashVisionModel,
                ],
              },
            },
          }));
          await request.response.close();
          return;
        }
        capturedPath = request.uri.path;
        capturedAuthorization =
            request.headers.value(HttpHeaders.authorizationHeader);
        capturedProviderHeader = request.headers.value('x-mobilecode-provider');
        capturedEnvelope = jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'summary': 'Synthetic relay observation.',
                  'objects': [],
                  'visibleText': [],
                  'warnings': [],
                  'confidence': 0.8,
                }),
              },
            },
          ],
        }));
        await request.response.close();
      });

      final service = DeepSeekFlashVisionService.managedRelay(
        relayUri: Uri.parse('http://127.0.0.1:${server.port}'),
        relayToken: 'relay-test-placeholder',
      );
      const scopeId = 'vision-relay-request-1';
      final result = await service.observeImage(
        imageBytes: _validPng(),
        mimeType: 'image/png',
        taskText: 'Return structured visual facts.',
        scopeId: scopeId,
        approval: DeepSeekVisionApproval(
          scopeId: scopeId,
          approvedAt: DateTime.now(),
        ),
        mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
      );

      expect(requestedPaths, ['/v1/capabilities', '/v1/provider']);
      expect(capturedCapabilityBody, '{}');
      expect(capturedPath, '/v1/provider');
      expect(capturedAuthorization, 'Bearer relay-test-placeholder');
      expect(capturedProviderHeader, 'deepSeekAuto');
      expect(capturedEnvelope!['provider'], 'deepSeekAuto');
      expect(capturedEnvelope!['flavor'], 'openai');
      final body = capturedEnvelope!['body'] as Map<String, dynamic>;
      expect(
        body['model'],
        ModelProviderPresetService.deepSeekFlashVisionModel,
      );
      expect(body.containsKey('tools'), isFalse);
      expect(body['stream'], isFalse);
      expect(result.evidenceMetadata['transport'], 'managed_relay');
      expect(result.evidenceMetadata['relayCapabilityVerified'], isTrue);
      final evidence = jsonEncode(result.evidenceMetadata);
      expect(evidence, isNot(contains('relay-test-placeholder')));
      expect(evidence, isNot(contains('data:image')));

      await server.close(force: true);
    });

    test('fails closed when managed relay has not enabled vision', () async {
      final requestedPaths = <String>[];
      final requestBodies = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestedPaths.add(request.uri.path);
        requestBodies.add(await utf8.decoder.bind(request).join());
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'schema': 'mobilecode.relay.capabilities.v1',
          'providers': {
            'deepSeek': {
              'chat': true,
              'vision': false,
              'visionModels': <String>[],
            },
          },
        }));
        await request.response.close();
      });

      final service = DeepSeekFlashVisionService.managedRelay(
        relayUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );
      const scopeId = 'vision-relay-disabled';
      await expectLater(
        service.observeImage(
          imageBytes: _validPng(),
          mimeType: 'image/png',
          taskText: 'Return structured visual facts.',
          scopeId: scopeId,
          approval: DeepSeekVisionApproval(
            scopeId: scopeId,
            approvedAt: DateTime.now(),
          ),
          mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'vision_relay_not_enabled',
          ),
        ),
      );

      expect(requestedPaths, ['/v1/capabilities']);
      expect(requestBodies, ['{}']);
      expect(requestBodies.single, isNot(contains('data:image')));
      await server.close(force: true);
    });

    test('rejects local-only media before opening a network request', () async {
      var requestCount = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestCount += 1;
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
      });
      final service = DeepSeekFlashVisionService.direct(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        apiKey: 'unit-test-placeholder',
      );
      const scopeId = 'vision-request-local-only';

      await expectLater(
        service.observeImage(
          imageBytes: Uint8List.fromList([1, 2, 3]),
          mimeType: 'image/png',
          taskText: 'Inspect image.',
          scopeId: scopeId,
          approval: DeepSeekVisionApproval(
            scopeId: scopeId,
            approvedAt: DateTime.now(),
          ),
          mediaPolicy: DeepSeekVisionMediaPolicy.localOnly,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'local_only_media',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(requestCount, 0);
      await server.close(force: true);
    });

    test('rejects stale or mismatched single-request approval', () async {
      final service = DeepSeekFlashVisionService.direct(
        baseUri: Uri.parse('https://api.deepseek.com'),
        apiKey: 'unit-test-placeholder',
      );

      await expectLater(
        service.observeImage(
          imageBytes: _validPng(),
          mimeType: 'image/png',
          taskText: 'Inspect image.',
          scopeId: 'vision-request-2',
          approval: DeepSeekVisionApproval(
            scopeId: 'another-request',
            approvedAt: DateTime.now(),
          ),
          mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'cloud_media_approval_required',
          ),
        ),
      );
    });

    test('rejects a declared MIME type that does not match image bytes',
        () async {
      var requestCount = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestCount += 1;
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
      });
      final service = DeepSeekFlashVisionService.direct(
        baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
        apiKey: 'unit-test-placeholder',
      );

      await expectLater(
        service.observeImage(
          imageBytes: _validPng(),
          mimeType: 'image/jpeg',
          taskText: 'Inspect image.',
          scopeId: 'vision-mime-mismatch',
          approval: DeepSeekVisionApproval(
            scopeId: 'vision-mime-mismatch',
            approvedAt: DateTime.now(),
          ),
          mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'media_signature_mismatch',
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(requestCount, 0);
      await server.close(force: true);
    });

    test('rejects ambiguous endpoint components before network I/O', () async {
      final service = DeepSeekFlashVisionService.direct(
        baseUri: Uri.parse('https://user@example.invalid/v1?route=vision'),
        apiKey: 'unit-test-placeholder',
      );

      await expectLater(
        service.observeImage(
          imageBytes: _validPng(),
          mimeType: 'image/png',
          taskText: 'Inspect image.',
          scopeId: 'vision-ambiguous-endpoint',
          approval: DeepSeekVisionApproval(
            scopeId: 'vision-ambiguous-endpoint',
            approvedAt: DateTime.now(),
          ),
          mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
        ),
        throwsA(
          isA<DeepSeekVisionException>().having(
            (error) => error.code,
            'code',
            'insecure_vision_endpoint',
          ),
        ),
      );
    });
  });
}
