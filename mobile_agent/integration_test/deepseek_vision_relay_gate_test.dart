import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mobile_agent/services/deepseek_flash_vision_service.dart';
import 'package:mobile_agent/services/deepseek_vision_picker_gate.dart';
import 'package:mobile_agent/services/model_provider_preset_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('disabled relay capability blocks picker and provider upload',
      (tester) async {
    final relay = await _FakeVisionRelay.start(visionEnabled: false);
    addTearDown(relay.close);
    final gate = DeepSeekVisionPickerGate(relay.service());
    final completed = Completer<void>();
    var pickerCalls = 0;
    String? failureCode;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FilledButton(
          key: const Key('deepseek-vision-picker'),
          onPressed: () async {
            try {
              await gate.pickIfEnabled<void>(picker: () async {
                pickerCalls += 1;
              });
            } on DeepSeekVisionException catch (error) {
              failureCode = error.code;
            } finally {
              completed.complete();
            }
          },
          child: const Text('Select image'),
        ),
      ),
    ));

    await tester.tap(find.byKey(const Key('deepseek-vision-picker')));
    await completed.future.timeout(const Duration(seconds: 10));
    await tester.pump();

    expect(failureCode, 'vision_relay_not_enabled');
    expect(pickerCalls, 0);
    expect(relay.capabilityRequests, 1);
    expect(relay.providerRequests, 0);
    expect(relay.unexpectedRequests, 0);
  });

  testWidgets('one approval cannot be replayed for a second upload',
      (tester) async {
    final relay = await _FakeVisionRelay.start(visionEnabled: true);
    addTearDown(relay.close);
    final service = relay.service();
    const scopeId = 'integration-approval-once';
    final approval = DeepSeekVisionApproval(
      scopeId: scopeId,
      approvedAt: DateTime.now(),
    );

    final first = await service.observeImage(
      imageBytes: _validPng(),
      mimeType: 'image/png',
      taskText: 'Return bounded synthetic facts.',
      scopeId: scopeId,
      approval: approval,
      mediaPolicy: DeepSeekVisionMediaPolicy.cloudExplicit,
    );
    expect(first.observation.summary, 'Synthetic integration observation.');
    expect(relay.providerRequests, 1);

    await expectLater(
      service.observeImage(
        imageBytes: _validPng(),
        mimeType: 'image/png',
        taskText: 'Return bounded synthetic facts.',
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

    expect(relay.capabilityRequests, 2);
    expect(relay.providerRequests, 1);
    expect(relay.unexpectedRequests, 0);
  });

  testWidgets('MIME mismatch opens no relay connection', (tester) async {
    final relay = await _FakeVisionRelay.start(visionEnabled: true);
    addTearDown(relay.close);

    await expectLater(
      relay.service().observeImage(
            imageBytes: _validPng(),
            mimeType: 'image/jpeg',
            taskText: 'Return bounded synthetic facts.',
            scopeId: 'integration-mime-mismatch',
            approval: DeepSeekVisionApproval(
              scopeId: 'integration-mime-mismatch',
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

    expect(relay.capabilityRequests, 0);
    expect(relay.providerRequests, 0);
    expect(relay.unexpectedRequests, 0);
  });
}

Uint8List _validPng() => Uint8List.fromList(
      const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    );

class _FakeVisionRelay {
  _FakeVisionRelay._(this.server, this.visionEnabled);

  final HttpServer server;
  final bool visionEnabled;
  int capabilityRequests = 0;
  int providerRequests = 0;
  int unexpectedRequests = 0;

  static Future<_FakeVisionRelay> start({required bool visionEnabled}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final relay = _FakeVisionRelay._(server, visionEnabled);
    server.listen(relay._handle);
    return relay;
  }

  DeepSeekFlashVisionService service() =>
      DeepSeekFlashVisionService.managedRelay(
        relayUri: Uri.parse('http://127.0.0.1:${server.port}'),
      );

  Future<void> close() => server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    await request.drain<void>();
    request.response.headers.contentType = ContentType.json;
    if (request.uri.path == '/v1/capabilities') {
      capabilityRequests += 1;
      request.response.write(jsonEncode({
        'schema': 'mobilecode.relay.capabilities.v1',
        'providers': {
          'deepSeek': {
            'chat': true,
            'vision': visionEnabled,
            'visionModels': visionEnabled
                ? [ModelProviderPresetService.deepSeekFlashVisionModel]
                : <String>[],
          },
        },
      }));
    } else if (request.uri.path == '/v1/provider') {
      providerRequests += 1;
      request.response.write(jsonEncode({
        'model': ModelProviderPresetService.deepSeekFlashVisionModel,
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'summary': 'Synthetic integration observation.',
                'objects': <Object>[],
                'visibleText': <String>[],
                'warnings': <String>[],
                'confidence': 1.0,
              }),
            },
          },
        ],
      }));
    } else {
      unexpectedRequests += 1;
      request.response.statusCode = HttpStatus.notFound;
      request.response.write(jsonEncode({'error': 'unexpected_test_path'}));
    }
    await request.response.close();
  }
}
