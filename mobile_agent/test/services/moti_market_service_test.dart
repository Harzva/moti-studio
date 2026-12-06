import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/model_provider_preset_service.dart';
import 'package:mobile_agent/services/moti_market_service.dart';
import 'package:mobile_agent/services/moti_template_service.dart';
import 'package:path/path.dart' as p;

void main() {
  group('MotiMarketService', () {
    test('parses live HTML templates JSON and resolves relative URLs', () async {
      Uri? capturedUri;
      final service = MotiMarketService(
        baseUrl: 'http://192.168.31.212:3847/',
        httpFetcher: (uri, {method = 'GET', headers, body, timeout = const Duration(seconds: 6)}) async {
          capturedUri = uri;
          return MotiHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'available': true,
              'total': 1238,
              'page': 1,
              'pageSize': 24,
              'summary': {
                'total': 1274,
                'commercialSafe': 1238,
                'referenceOnly': 36,
                'repoCount': 15,
                'byCategory': {'block': 219, 'component': 502},
                'byEngine': {'hyperframes': 1182},
              },
              'items': [
                {
                  'id': '1cf472922587fb7b',
                  'title': 'AI Answer Rank',
                  'repoId': 'heygen-com__hyperframes',
                  'repoName': 'heygen-com/hyperframes',
                  'repoUrl': 'https://github.com/heygen-com/hyperframes',
                  'license': 'Apache-2.0',
                  'commercialSafe': true,
                  'category': 'block',
                  'styleGroup': 'registry-blocks',
                  'engineContract': 'hyperframes',
                  'aspect': '16:9',
                  'tags': ['block', 'hyperframes', 'svg'],
                  'description': 'Ranked answer showcase.',
                  'agentPrompt': 'Remake cleanly.',
                  'previewUrl': '/api/studio/html-templates/1cf472922587fb7b/preview/',
                  'thumbUrl': '/api/studio/html-templates/1cf472922587fb7b/thumb',
                },
              ],
            }),
          );
        },
      );

      final page = await service.fetchHtmlTemplates(
        query: 'rank',
        category: 'block',
        commercialOnly: true,
      );

      expect(capturedUri?.queryParameters['q'], 'rank');
      expect(capturedUri?.queryParameters['category'], 'block');
      expect(capturedUri?.queryParameters['commercial'], '1');
      expect(page.offlineFallback, false);
      expect(page.summary.total, 1274);
      expect(page.summary.commercialSafe, 1238);
      expect(page.total, 1238);
      expect(page.hasMore, true);
      expect(page.items, hasLength(1));
      expect(page.items.first.title, 'AI Answer Rank');
      expect(
        service.resolveUrl(page.items.first.previewUrl),
        'http://192.168.31.212:3847/api/studio/html-templates/1cf472922587fb7b/preview/',
      );
    });

    test('parses live SFX library JSON including cueJson', () async {
      final service = MotiMarketService(
        httpFetcher: (uri, {method = 'GET', headers, body, timeout = const Duration(seconds: 6)}) async {
          return MotiHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'available': true,
              'total': 1882,
              'page': 1,
              'pageSize': 24,
              'summary': {
                'total': 1993,
                'commercialSafe': 1882,
                'repoCount': 11,
                'byCategory': {'notification': 353, 'click': 514},
              },
              'items': [
                {
                  'id': '77557bf13023171e',
                  'title': 'Achievement',
                  'repoId': 'romainsimon__uisfx',
                  'repoName': 'romainsimon/uisfx',
                  'license': 'CC0-1.0',
                  'commercialSafe': true,
                  'category': 'notification',
                  'pack': 'arcade',
                  'format': 'mp3',
                  'sizeBytes': 8820,
                  'tags': ['notification', 'arcade'],
                  'cueJson': {
                    'time': 0,
                    'sample': '77557bf13023171e',
                    'file': '/Volumes/SanDisk/Builds/html-motion-library/repos/romainsimon__uisfx/sounds/achievement.mp3',
                    'level': 0.45,
                    'duckGroup': 'ui',
                  },
                  'agentPrompt': 'Mix cleanly.',
                  'audioUrl': '/api/studio/sfx-library/77557bf13023171e/audio',
                },
              ],
            }),
          );
        },
      );

      final page = await service.fetchSfxLibrary(category: 'notification');
      expect(page.offlineFallback, false);
      expect(page.summary.total, 1993);
      expect(page.items.single.cueJson.sample, '77557bf13023171e');
      expect(page.items.single.cueJson.level, 0.45);
      expect(
        page.items.single.cueJson.toWorkerSfxEvent(timeOverride: 1.5),
        {'time': 1.5, 'sample': '77557bf13023171e', 'level': 0.45},
      );
    });

    test('parses sync-status and triggerSync responses', () async {
      final methods = <String>[];
      final service = MotiMarketService(
        httpFetcher: (uri, {method = 'GET', headers, body, timeout = const Duration(seconds: 6)}) async {
          methods.add('$method ${uri.path}');
          return MotiHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'running': false,
              'scheduleInstalled': true,
              'scheduleLabel': '每日 09:00 / 21:00 自动巡检',
              'latest': {
                'lastSyncAt': '2026-12-06T04:22:20.305Z',
                'updatedRepoCount': 2,
                'totalRepos': 20,
              },
            }),
          );
        },
      );

      final status = await service.fetchSyncStatus();
      expect(status.ok, true);
      expect(status.scheduleInstalled, true);
      expect(status.totalRepos, 20);
      expect(status.updatedRepoCount, 2);
      expect(status.lastSyncAt, '2026-12-06T04:22:20.305Z');

      final triggered = await service.triggerSync();
      expect(triggered.ok, true);
      expect(methods, [
        'GET /api/studio/html-templates/sync-status',
        'POST /api/studio/html-templates/sync',
      ]);
    });

    test('falls back gracefully to offline starters when server is unreachable', () async {
      final service = MotiMarketService(
        httpFetcher: (uri, {method = 'GET', headers, body, timeout = const Duration(seconds: 6)}) async {
          throw const SocketException('Connection refused');
        },
      );

      final htmlPage = await service.fetchHtmlTemplates();
      expect(htmlPage.offlineFallback, true);
      expect(htmlPage.items.length, MotiTemplateService.starters.length);
      expect(htmlPage.items.first.isOfflineStarter, true);

      final sfxPage = await service.fetchSfxLibrary();
      expect(sfxPage.offlineFallback, true);
      expect(sfxPage.items, isNotEmpty);

      final sync = await service.fetchSyncStatus();
      expect(sync.offlineFallback, true);
      expect(sync.ok, false);
    });

    test('clones template to workspace with index.html, hyperframes.json and sfx-cues.json', () async {
      final tempDir = await Directory.systemTemp.createTemp('moti_market_clone_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final service = MotiMarketService(
        httpFetcher: (uri, {method = 'GET', headers, body, timeout = const Duration(seconds: 6)}) async {
          return const MotiHttpResponse(
            statusCode: 200,
            body: '<!doctype html><html><body><div id="root" data-composition-id="main"></div></body></html>',
          );
        },
      );

      const detail = MotiHtmlTemplateItem(
        id: 'tpl-123',
        title: 'Kinetic Launch',
        repoName: 'heygen-com/hyperframes',
        license: 'Apache-2.0',
        previewUrl: '/api/studio/html-templates/tpl-123/preview/',
      );
      const sfx = MotiSfxItem(
        id: 'sfx-click-1',
        title: 'Soft Click',
        license: 'CC0-1.0',
        cueJson: MotiSfxCue(sample: 'click', level: 0.6),
        audioUrl: '/api/studio/sfx-library/sfx-click-1/audio',
      );

      final indexPath = await service.cloneTemplateToWorkspace(
        detail,
        tempDir,
        selectedSfx: const [sfx],
      );

      expect(indexPath, p.join(tempDir.path, 'index.html'));
      expect(await File(indexPath).readAsString(), contains('data-composition-id="main"'));
      expect(await File(p.join(tempDir.path, 'hyperframes.json')).exists(), true);
      final sfxJson = jsonDecode(
        await File(p.join(tempDir.path, 'sfx-cues.json')).readAsString(),
      ) as Map<String, dynamic>;
      expect(sfxJson['templateId'], 'tpl-123');
      expect((sfxJson['sfxEvents'] as List).single['sample'], 'click');
    });

    test('MotiStudioRenderRequest includes autoSfx and sfxEvents in platform args', () {
      const request = MotiStudioRenderRequest(
        sourceUrl: 'http://127.0.0.1/index.html',
        viewportWidth: 1920,
        viewportHeight: 1080,
        autoSfx: true,
        sfxEvents: [
          {'time': 0.2, 'sample': 'click', 'level': 0.55},
        ],
      );
      final args = request.toPlatformArguments();
      expect(args['autoSfx'], true);
      expect(args['sfxEvents'], hasLength(1));
    });
  });

  group('ModelProviderPresetService Qwen Token Plan', () {
    test('exposes key-free Qwen Token Plan constants and endpoint helpers', () {
      expect(
        ModelProviderPresetService.qwenTokenPlanBaseUrl,
        'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1',
      );
      expect(ModelProviderPresetService.qwenTokenPlanDefaultModel, 'qwen4-max');
      expect(
        ModelProviderPresetService.qwenTokenPlanModels,
        containsAll(['qwen4-max', 'qwen3.8-max', 'qwen3.8-flash', 'glm-5.4']),
      );
      expect(
        ModelProviderPresetService.isQwenTokenPlanEndpoint(
          ModelProviderPresetService.qwenTokenPlanBaseUrl,
        ),
        true,
      );
      expect(
        ModelProviderPresetService.isQwenTokenPlanEndpoint('https://api.openai.com/v1'),
        false,
      );
      expect(
        ModelProviderPresetService.qwenTokenPlanChatCompletionsUrl(),
        'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1/chat/completions',
      );
    });
  });
}
