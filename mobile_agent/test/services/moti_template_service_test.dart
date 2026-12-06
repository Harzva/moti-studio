import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/services/moti_template_service.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // `flutter test` runs from the mobile_agent package directory.
  final packageRoot = Directory.current;
  final diskService = MotiTemplateService(assetRoot: packageRoot);

  Future<Directory> tempWorkspace() async {
    final dir = await Directory.systemTemp.createTemp('moti-template-test-');
    addTearDown(() => dir.delete(recursive: true));
    return dir;
  }

  group('starter catalog', () {
    test('lists three starters with complete metadata', () {
      final starters = diskService.listStarters();
      expect(starters.map((s) => s.id), ['launch_16x9', 'vertical_9x16', 'canvas_draft']);
      final launch = diskService.starterById('launch_16x9');
      expect(launch.toJson(), containsPair('width', 1920));
      expect(launch.height, 1080);
      expect(launch.aspectRatio, '16:9');
      expect(launch.durationSeconds, 6);
      expect(launch.supportsWebCodecsDraft, isFalse);
      final vertical = diskService.starterById('vertical_9x16');
      expect([vertical.width, vertical.height, vertical.aspectRatio], [1080, 1920, '9:16']);
      final canvas = diskService.starterById('canvas_draft');
      expect([canvas.width, canvas.height, canvas.durationSeconds], [1280, 720, 4]);
      expect(canvas.supportsWebCodecsDraft, isTrue);
      expect(() => diskService.starterById('nope'), throwsArgumentError);
    });

    for (final starter in MotiTemplateService.starters) {
      test('${starter.id} honours the HyperFrames contract', () async {
        final html = await diskService.loadAsset(starter.assetPath);
        expect(html, contains('data-composition-id="main"'));
        expect(html, contains('data-start="0"'));
        expect(html, contains('data-duration="${starter.durationSeconds.toInt()}"'));
        expect(html, contains('data-width="${starter.width}"'));
        expect(html, contains('data-height="${starter.height}"'));
        expect(html, contains("window.__timelines['main'] = timeline"));
        for (final method in ['pause()', 'play()', 'duration()', 'totalTime(value)', 'seek(value)', 'progress(value)']) {
          expect(html, contains(method), reason: method);
        }
        // Offline and deterministic: nothing remote, no wall clock.
        expect(RegExp(r'''(src|href)\s*=\s*["']https?:''').hasMatch(html), isFalse);
        expect(html, isNot(contains('@import')));
        for (final banned in ['requestAnimationFrame', 'performance.now', 'Date.now', 'Math.random', 'setTimeout', 'setInterval']) {
          expect(html, isNot(contains(banned)), reason: banned);
        }
        if (starter.supportsWebCodecsDraft) {
          expect(html, contains('<canvas id="stage" width="${starter.width}" height="${starter.height}">'));
          expect(html, contains("kind: 'canvas'"));
        }
      });

      test('${starter.id} ships a contiguous, audience-facing shot table', () async {
        final html = await diskService.loadAsset(starter.assetPath);
        final plan = MotiTemplateService.extractTimeline(html);
        expect(plan['duration'], starter.durationSeconds);
        final shots = (plan['shots'] as List<dynamic>).cast<Map<String, dynamic>>();
        expect(shots, isNotEmpty);
        expect(shots.first['start'], 0);
        expect(shots.last['end'], starter.durationSeconds);
        for (var i = 1; i < shots.length; i++) {
          expect(shots[i]['start'], shots[i - 1]['end']);
        }
        for (final shot in shots) {
          expect(shot['title'], isA<String>().having((s) => s.isNotEmpty, 'non-empty', isTrue));
          expect(shot['accent'], matches(RegExp(r'^#[0-9a-f]{6}$')));
        }
        final copy = jsonEncode(plan).toLowerCase();
        for (final jargon in ['gemini', 'tts', '1080p', '720p', 'new release', 'ai demo', 'hyperframes', 'webcodecs', 'demo']) {
          expect(copy, isNot(contains(jargon)), reason: jargon);
        }
      });
    }
  });

  group('scaffoldWorkspace', () {
    test('writes the five workspace files from disk assets', () async {
      final dir = await tempWorkspace();
      final result = await diskService.scaffoldWorkspace(dir, starterId: 'canvas_draft');
      expect(result.files.keys, MotiTemplateService.scaffoldFiles);
      for (final path in result.files.values) {
        expect(File(path).existsSync(), isTrue, reason: path);
        expect(p.isWithin(dir.path, path), isTrue);
      }
      final index = await File(p.join(dir.path, 'index.html')).readAsString();
      expect(index, contains('<canvas id="stage"'));
      final timeline = jsonDecode(await File(p.join(dir.path, 'Timeline.json')).readAsString());
      expect(timeline, MotiTemplateService.extractTimeline(index));
      expect(result.timeline, timeline);
      final hyperframes = jsonDecode(await File(p.join(dir.path, 'hyperframes.json')).readAsString());
      expect((hyperframes as Map<String, dynamic>)['paths'], containsPair('assets', 'assets'));
      final shell = await File(p.join(dir.path, 'director_shell.html')).readAsString();
      expect(shell, contains('Auto-Fix Timeline'));
      expect(shell, contains('Export Timeline.json'));
      expect(shell, contains('<script src="timeline_solver.js"></script>'));
      expect(shell, contains("codec: 'avc1.42001f'"));
      expect(shell, isNot(contains('MediaRecorder(')));
      final solver = await File(p.join(dir.path, 'timeline_solver.js')).readAsString();
      expect(solver, contains('root.MotiTimelineSolver = api'));
      expect(solver, contains('function repairMotionTimeline'));
    });

    test('refuses to clobber an existing workspace unless overwrite is set', () async {
      final dir = await tempWorkspace();
      await File(p.join(dir.path, 'index.html')).writeAsString('<p>mine</p>');
      expect(
        () => diskService.scaffoldWorkspace(dir, starterId: 'launch_16x9'),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(p.join(dir.path, 'index.html')).readAsString(), '<p>mine</p>');
      await diskService.scaffoldWorkspace(dir, starterId: 'launch_16x9', overwrite: true);
      expect(await File(p.join(dir.path, 'index.html')).readAsString(), contains('Meet Lumen'));
    });

    test('injects a custom shot table into index.html and Timeline.json', () async {
      final dir = await tempWorkspace();
      final custom = <String, dynamic>{
        'version': 1,
        'unit': 'second',
        'fps': 30,
        'duration': 6,
        'shots': [
          {'id': 'a', 'title': 'Hello </script> world', 'subtitle': 'One', 'accent': '#123456', 'start': 0, 'end': 3},
          {'id': 'b', 'title': 'Goodbye', 'subtitle': 'Two', 'accent': '#abcdef', 'start': 3, 'end': 6},
        ],
      };
      await diskService.scaffoldWorkspace(dir, starterId: 'vertical_9x16', timeline: custom);
      final index = await File(p.join(dir.path, 'index.html')).readAsString();
      expect(MotiTemplateService.extractTimeline(index), custom);
      expect(index, contains(r'Hello <\/script> world'));
      expect(jsonDecode(await File(p.join(dir.path, 'Timeline.json')).readAsString()), custom);
    });

    test('loads the same assets through the Flutter asset bundle', () async {
      final bundled = MotiTemplateService();
      for (final starter in MotiTemplateService.starters) {
        expect(await bundled.loadAsset(starter.assetPath), await diskService.loadAsset(starter.assetPath));
      }
      final dir = await tempWorkspace();
      final result = await bundled.scaffoldWorkspace(dir, starterId: 'launch_16x9');
      expect(result.files, hasLength(5));
    });
  });

  group('firstDraftSystemPromptHint', () {
    test('carries the HyperFrames contract and stays compact', () {
      final hint = diskService.firstDraftSystemPromptHint();
      expect(hint, contains('data-composition-id="main"'));
      expect(hint, contains("window.__timelines['main']"));
      expect(hint, contains('requestAnimationFrame'));
      expect(hint, contains('render_motion'));
      expect(hint, contains('1920x1080'));
      expect(hint.length, lessThan(3000));
    });

    test('is specific to the chosen starter', () {
      final vertical = diskService.firstDraftSystemPromptHint(starterId: 'vertical_9x16');
      expect(vertical, contains('"vertical_9x16"'));
      expect(vertical, contains('data-width="1080" data-height="1920"'));
      expect(vertical, isNot(contains('<canvas id="stage">')));
      final canvas = diskService.firstDraftSystemPromptHint(starterId: 'canvas_draft');
      expect(canvas, contains('data-duration="4"'));
      expect(canvas, contains('<canvas id="stage">'));
      expect(() => diskService.firstDraftSystemPromptHint(starterId: 'nope'), throwsArgumentError);
    });
  });
}
