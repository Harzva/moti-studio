import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/screens/motion_market_screen.dart';
import 'package:mobile_agent/screens/motion_video_studio_screen.dart';
import 'package:mobile_agent/services/moti_market_service.dart';

class _FakeMotiMarketService extends MotiMarketService {
  _FakeMotiMarketService() : super(baseUrl: 'http://127.0.0.1:3847');

  final List<String> queries = [];
  final List<bool> commercialFlags = [];

  static const _htmlItems = [
    MotiHtmlTemplateItem(
      id: 'tpl-safe-1',
      title: 'AI Answer Rank',
      repoName: 'heygen-com/hyperframes',
      license: 'Apache-2.0',
      commercialSafe: true,
      category: 'block',
      engineContract: 'hyperframes',
      aspect: '16:9',
      tags: ['block', 'ai'],
      description: 'Commercial-safe ranked answer motion.',
      previewUrl: '/api/studio/html-templates/tpl-safe-1/preview/',
    ),
    MotiHtmlTemplateItem(
      id: 'tpl-ref-2',
      title: 'Experimental Reference Wave',
      repoName: 'vibe-motion/auto-motion',
      license: 'UNLICENSED-REF',
      commercialSafe: false,
      category: '3d-webgl',
      engineContract: 'threejs-canvas',
      aspect: '16:9',
      tags: ['webgl'],
      description: 'Reference-only showcase.',
    ),
  ];

  static const _sfxItems = [
    MotiSfxItem(
      id: 'sfx-1',
      title: 'Crisp Arcade Click',
      repoName: 'romainsimon/uisfx',
      license: 'CC0-1.0',
      commercialSafe: true,
      category: 'click',
      pack: 'arcade',
      format: 'mp3',
      sizeBytes: 8192,
      cueJson: MotiSfxCue(sample: 'sfx-1', level: 0.5),
      audioUrl: '/api/studio/sfx-library/sfx-1/audio',
    ),
  ];

  @override
  Future<MotiMarketPage<MotiHtmlTemplateItem>> fetchHtmlTemplates({
    String query = '',
    String repo = '',
    String category = '',
    String engine = '',
    bool commercialOnly = true,
    int page = 1,
    int limit = 24,
  }) async {
    queries.add(query);
    commercialFlags.add(commercialOnly);
    final q = query.trim().toLowerCase();
    final filtered = _htmlItems.where((it) {
      if (commercialOnly && !it.commercialSafe) return false;
      if (category.isNotEmpty && it.category != category) return false;
      if (q.isNotEmpty && !it.title.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    return MotiMarketPage<MotiHtmlTemplateItem>(
      items: filtered,
      summary: const MotiMarketSummary(
        total: 1274,
        commercialSafe: 1238,
        referenceOnly: 36,
        repoCount: 15,
      ),
      total: filtered.length,
      page: page,
      limit: limit,
    );
  }

  @override
  Future<MotiMarketPage<MotiSfxItem>> fetchSfxLibrary({
    String query = '',
    String repo = '',
    String category = '',
    bool commercialOnly = true,
    int page = 1,
    int limit = 24,
  }) async {
    final q = query.trim().toLowerCase();
    final filtered = _sfxItems.where((it) {
      if (commercialOnly && !it.commercialSafe) return false;
      if (category.isNotEmpty && it.category != category) return false;
      if (q.isNotEmpty && !it.title.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    return MotiMarketPage<MotiSfxItem>(
      items: filtered,
      summary: const MotiMarketSummary(
        total: 1993,
        commercialSafe: 1882,
        repoCount: 11,
      ),
      total: filtered.length,
      page: page,
      limit: limit,
    );
  }

  @override
  Future<MotiSyncStatus> fetchSyncStatus() async => const MotiSyncStatus(
        ok: true,
        running: false,
        scheduleInstalled: true,
        scheduleLabel: 'Daily sync',
        totalRepos: 20,
      );
}

void main() {
  testWidgets(
    'MotionMarketScreen renders both tabs, filters commercial-safe, searches, and attaches SFX',
    (tester) async {
      tester.view.physicalSize = const Size(376, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeService = _FakeMotiMarketService();
      await tester.pumpWidget(
        MaterialApp(
          home: MotionMarketScreen(marketService: fakeService),
        ),
      );
      await tester.pumpAndSettle();

      // Both tabs render with summary totals
      expect(find.text('HTML Templates (1,274)'), findsOneWidget);
      expect(find.text('SFX Studio (1,993)'), findsOneWidget);
      expect(find.text('AI Answer Rank'), findsOneWidget);
      expect(find.text('Experimental Reference Wave'), findsNothing);

      // Toggling "Commercial-safe only" off reveals reference-only templates
      await tester.tap(find.text('Commercial-safe only'));
      await tester.pumpAndSettle();
      expect(fakeService.commercialFlags.last, false);
      expect(find.text('Experimental Reference Wave'), findsOneWidget);

      // Search filters HTML templates
      await tester.enterText(find.byType(TextField), 'Wave');
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      expect(fakeService.queries.last, 'Wave');
      expect(find.text('Experimental Reference Wave'), findsOneWidget);
      expect(find.text('AI Answer Rank'), findsNothing);

      // Clear search and verify template detail sheet
      await tester.enterText(find.byType(TextField), '');
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI Answer Rank'));
      await tester.pumpAndSettle();
      expect(find.text('Remake in Video Studio'), findsOneWidget);
      expect(find.text('Clone to Workspace'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pumpAndSettle();

      // Switch to SFX Studio tab and attach SFX cue
      await tester.tap(find.text('SFX Studio (1,993)'));
      await tester.pumpAndSettle();
      expect(find.text('Crisp Arcade Click'), findsOneWidget);

      await tester.tap(find.text('Crisp Arcade Click'));
      await tester.pumpAndSettle();
      expect(find.text('1 SFX cue(s) attached'), findsOneWidget);
    },
  );

  testWidgets(
    'MotionVideoStudioScreen renders key-free Qwen Token Plan UI without overflow at 376px',
    (tester) async {
      tester.view.physicalSize = const Size(376, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: MotionVideoStudioScreen(
            initialTemplateTitle: 'AI Answer Rank',
            initialPrompt: 'Launch teaser',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Moti Video Studio'), findsOneWidget);
      expect(find.text('Qwen Token Plan'), findsOneWidget);
      expect(find.text('qwen4-max'), findsOneWidget);
      expect(find.text('Enter Key Below'), findsOneWidget);
      expect(find.text('Template: AI Answer Rank'), findsOneWidget);
      expect(find.text('Auto-Mix Real SFX'), findsOneWidget);
      expect(find.text('Generate & Render MP4'), findsOneWidget);
    },
  );
}
