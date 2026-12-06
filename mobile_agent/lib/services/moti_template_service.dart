import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:path/path.dart' as p;

/// Metadata for one bundled HyperFrames starter composition.
class MotiStarterTemplate {
  const MotiStarterTemplate({
    required this.id,
    required this.title,
    required this.description,
    required this.aspectRatio,
    required this.width,
    required this.height,
    required this.durationSeconds,
    required this.supportsWebCodecsDraft,
    required this.assetPath,
    this.fps = 30,
  });

  final String id;
  final String title;
  final String description;
  final String aspectRatio;
  final int width;
  final int height;
  final double durationSeconds;

  /// True when the scene is drawn on `<canvas id="stage">`, so the director
  /// shell can export a 720p draft on device through WebCodecs.
  final bool supportsWebCodecsDraft;
  final String assetPath;
  final int fps;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'description': description,
        'aspectRatio': aspectRatio,
        'width': width,
        'height': height,
        'durationSeconds': durationSeconds,
        'fps': fps,
        'supportsWebCodecsDraft': supportsWebCodecsDraft,
        'assetPath': assetPath,
      };
}

/// Files written by [MotiTemplateService.scaffoldWorkspace].
class MotiScaffoldResult {
  const MotiScaffoldResult({
    required this.directory,
    required this.starter,
    required this.files,
    required this.timeline,
  });

  final Directory directory;
  final MotiStarterTemplate starter;

  /// Workspace-relative path -> absolute path, in write order.
  final Map<String, String> files;
  final Map<String, dynamic> timeline;
}

/// Lists Moti Studio starter compositions and scaffolds editable workspaces.
///
/// Assets load from Flutter's [AssetBundle] in the app. Headless tests and
/// tooling can pass [assetRoot] (the `mobile_agent` package directory) so the
/// same files are read straight from disk.
class MotiTemplateService {
  MotiTemplateService({AssetBundle? bundle, Directory? assetRoot})
      : _bundle = bundle,
        _assetRoot = assetRoot;

  final AssetBundle? _bundle;
  final Directory? _assetRoot;

  static const String assetsBase = 'assets/moti_templates';
  static const String directorShellAsset = '$assetsBase/director_shell.html';
  static const String timelineSolverAsset = '$assetsBase/timeline_solver.js';

  static const List<String> scaffoldFiles = [
    'index.html',
    'hyperframes.json',
    'director_shell.html',
    'timeline_solver.js',
    'Timeline.json',
  ];

  static const List<MotiStarterTemplate> starters = [
    MotiStarterTemplate(
      id: 'launch_16x9',
      title: 'Product launch',
      description: 'Kinetic headline, animated ring accent and progress bar.',
      aspectRatio: '16:9',
      width: 1920,
      height: 1080,
      durationSeconds: 6,
      supportsWebCodecsDraft: false,
      assetPath: '$assetsBase/starters/starter_launch_16x9.html',
    ),
    MotiStarterTemplate(
      id: 'vertical_9x16',
      title: 'Vertical promo card',
      description: 'Story-style progress, rising card and call to action.',
      aspectRatio: '9:16',
      width: 1080,
      height: 1920,
      durationSeconds: 6,
      supportsWebCodecsDraft: false,
      assetPath: '$assetsBase/starters/starter_vertical_9x16.html',
    ),
    MotiStarterTemplate(
      id: 'canvas_draft',
      title: 'Canvas waves',
      description: 'Pure canvas waves and type; exports a 720p draft on device.',
      aspectRatio: '16:9',
      width: 1280,
      height: 720,
      durationSeconds: 4,
      supportsWebCodecsDraft: true,
      assetPath: '$assetsBase/starters/starter_canvas_draft.html',
    ),
  ];

  static const String hyperframesJson = '{\n'
      '  "\$schema": "https://hyperframes.heygen.com/schema/hyperframes.json",\n'
      '  "paths": {\n'
      '    "blocks": "compositions",\n'
      '    "components": "compositions/components",\n'
      '    "assets": "assets"\n'
      '  }\n'
      '}\n';

  static final RegExp _timelineBlock = RegExp(
    r'(<script type="application/json" id="moti-timeline">)([\s\S]*?)(</script>)',
  );

  List<MotiStarterTemplate> listStarters() => List.unmodifiable(starters);

  MotiStarterTemplate starterById(String id) => starters.firstWhere(
        (starter) => starter.id == id,
        orElse: () => throw ArgumentError.value(
          id,
          'starterId',
          'Unknown starter. Known: ${starters.map((s) => s.id).join(', ')}',
        ),
      );

  /// Reads a bundled asset by its pubspec key, e.g.
  /// `assets/moti_templates/director_shell.html`.
  Future<String> loadAsset(String assetPath) async {
    final root = _assetRoot;
    if (root != null) return File(p.join(root.path, assetPath)).readAsString();
    try {
      return await (_bundle ?? rootBundle).loadString(assetPath, cache: false);
    } catch (bundleError) {
      // Headless fallback: running from the package directory without a binding.
      final local = File(p.join(Directory.current.path, assetPath));
      if (await local.exists()) return local.readAsString();
      throw StateError('Moti template asset is unavailable: $assetPath ($bundleError)');
    }
  }

  /// Parses the `<script id="moti-timeline">` shot table embedded in a starter.
  static Map<String, dynamic> extractTimeline(String html) {
    final match = _timelineBlock.firstMatch(html);
    if (match == null) {
      throw const FormatException('Starter HTML has no moti-timeline JSON block.');
    }
    final decoded = jsonDecode(match.group(2)!.trim());
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('moti-timeline must be a JSON object.');
    }
    return decoded;
  }

  /// Replaces the embedded shot table so `index.html` and `Timeline.json` agree.
  static String injectTimeline(String html, Map<String, dynamic> timeline) {
    if (!_timelineBlock.hasMatch(html)) {
      throw const FormatException('Starter HTML has no moti-timeline JSON block.');
    }
    // Escape "</" so a title such as "</script>" cannot end the block early.
    final pretty = const JsonEncoder.withIndent('  ')
        .convert(timeline)
        .replaceAll('</', r'<\/');
    return html.replaceFirstMapped(
      _timelineBlock,
      (match) => '${match.group(1)}\n$pretty\n${match.group(3)}',
    );
  }

  /// Writes a ready-to-edit HyperFrames workspace:
  /// `index.html`, `hyperframes.json`, `director_shell.html`,
  /// `timeline_solver.js` and the initial `Timeline.json`.
  ///
  /// Existing files are left alone unless [overwrite] is true.
  Future<MotiScaffoldResult> scaffoldWorkspace(
    Directory targetDir, {
    required String starterId,
    bool overwrite = false,
    Map<String, dynamic>? timeline,
  }) async {
    final starter = starterById(starterId);
    if (!overwrite) {
      final existing = <String>[
        for (final name in scaffoldFiles)
          if (File(p.join(targetDir.path, name)).existsSync()) name,
      ];
      if (existing.isNotEmpty) {
        throw FileSystemException(
          'Workspace already has ${existing.join(', ')}; pass overwrite: true to replace.',
          targetDir.path,
        );
      }
    }

    final starterHtml = await loadAsset(starter.assetPath);
    final shell = await loadAsset(directorShellAsset);
    final solver = await loadAsset(timelineSolverAsset);
    final plan = timeline ?? extractTimeline(starterHtml);
    final indexHtml = timeline == null ? starterHtml : injectTimeline(starterHtml, plan);

    final contents = <String, String>{
      'index.html': indexHtml,
      'hyperframes.json': hyperframesJson,
      'director_shell.html': shell,
      'timeline_solver.js': solver,
      'Timeline.json': '${const JsonEncoder.withIndent('  ').convert(plan)}\n',
    };
    await targetDir.create(recursive: true);
    final written = <String, String>{};
    for (final entry in contents.entries) {
      final file = File(p.join(targetDir.path, entry.key));
      await file.writeAsString(entry.value, flush: true);
      written[entry.key] = file.path;
    }
    return MotiScaffoldResult(
      directory: targetDir,
      starter: starter,
      files: written,
      timeline: plan,
    );
  }

  /// Compact first-draft guide for CodingDINO-Single (and any coding model)
  /// so the first `index.html` passes HyperFrames lint, render and the V4
  /// media verifier in one round.
  String firstDraftSystemPromptHint({String? starterId}) {
    final starter = starterId == null ? null : starterById(starterId);
    final width = starter?.width ?? 1920;
    final height = starter?.height ?? 1080;
    final seconds = _seconds(starter?.durationSeconds ?? 6);
    final buffer = StringBuffer()
      ..writeln('# Moti first draft (HyperFrames 0.9.61)')
      ..writeln(starter == null
          ? 'Target: ${width}x$height, ${seconds}s, 30 fps.'
          : 'Start from starter "${starter.id}" (${starter.title}): '
              '${starter.width}x${starter.height}, ${seconds}s, ${starter.aspectRatio}. '
              'Keep its structure; change copy, colors and motion.')
      ..writeln('Contract:')
      ..writeln('- One self-contained index.html. Root: <div id="root" data-composition-id="main" '
          'data-start="0" data-duration="$seconds" data-width="$width" data-height="$height">.')
      ..writeln("- Register window.__timelines['main'] with pause(), play(), duration(), "
          'totalTime(t), seek(t), progress(p). totalTime(t) must paint the frame for t.')
      ..writeln('- Every pixel is a pure function of t. Never use requestAnimationFrame, '
          'performance.now, Date.now, unseeded Math.random, timers or CSS animations/transitions.')
      ..writeln('- Offline only: no CDN scripts, web fonts or remote images. Use a system font stack.')
      ..writeln('- Keep <script type="application/json" id="moti-timeline"> in sync: shots '
          '{id,title,subtitle,accent,start,end} in seconds, contiguous from 0 to $seconds.')
      ..writeln('- Expose window.__moti = {kind, timeline(), apply(plan)} so the director shell can live-edit shots.');
    if (starter?.supportsWebCodecsDraft ?? false) {
      buffer.writeln("- Draw everything on <canvas id=\"stage\"> and set __moti.kind = 'canvas' "
          'so the phone can export a 720p draft.');
    }
    buffer
      ..writeln('Visual gates (V4 verifier):')
      ..writeln('- No dark frames: keep the background clearly above black.')
      ..writeln('- Keep something moving at all times; never hold a frozen frame longer than 1.5s.')
      ..writeln('- Text stays inside a 6% safe margin; on-screen copy speaks to the viewer, '
          'no technical or tool names.')
      ..writeln('Workflow: write the full index.html once, call render_motion to verify the current '
          'digest, fix defects with small apply_patch edits, then report_result. '
          'Repair shot timing with MotiTimelineSolver.repairMotionTimeline instead of hand-editing times.');
    return buffer.toString().trimRight();
  }

  static String _seconds(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();
}
