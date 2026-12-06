import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/html_render_provider.dart';
import '../services/model_provider_preset_service.dart';
import '../services/moti_market_service.dart';
import '../services/moti_render_worker_config.dart';
import '../services/moti_template_service.dart';
import '../services/preview_service.dart';

class _StudioPalette {
  static const bg = Color(0xFF0F0F1F);
  static const surface = Color(0xFF16162C);
  static const card = Color(0xFF1D1D38);
  static const input = Color(0xFF131326);
  static const border = Color(0xFF2B2B52);
  static const iceBlue = Color(0xFF56CCF2);
  static const violet = Color(0xFF8B5CF6);
  static const gold = Color(0xFFF5B74F);
  static const coral = Color(0xFFFF6B8A);
  static const textPrimary = Color(0xFFF4F6FF);
  static const textSecondary = Color(0xFFA2A9CC);
  static const textMuted = Color(0xFF6E759C);
}

enum _StudioStage { idle, generatingHtml, savingWorkspace, renderingMp4, done, error }

/// Rapid mobile AI motion studio: Qwen Token Plan -> HyperFrames HTML ->
/// Mac Render Worker (:8790) -> V4 Verifier + Keyframes + In-App MP4 Preview.
class MotionVideoStudioScreen extends StatefulWidget {
  const MotionVideoStudioScreen({
    super.key,
    this.workspacePath,
    this.initialTemplateHtml,
    this.initialTemplateTitle,
    this.initialPrompt,
    this.initialSfxItems = const [],
  });

  final String? workspacePath;
  final String? initialTemplateHtml;
  final String? initialTemplateTitle;
  final String? initialPrompt;
  final List<MotiSfxItem> initialSfxItems;

  @override
  State<MotionVideoStudioScreen> createState() =>
      _MotionVideoStudioScreenState();
}

class _MotionVideoStudioScreenState extends State<MotionVideoStudioScreen> {
  static const _prefBaseUrl = 'moti_video_studio.qwen_base_url';
  static const _prefModel = 'moti_video_studio.qwen_model';
  static const _secureApiKey = 'moti_video_studio.qwen_api_key';

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  final MotiRenderWorkerConfigStore _workerStore =
      const MotiRenderWorkerConfigStore();
  final PreviewService _previewService = PreviewService();

  late final TextEditingController _baseUrlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _promptCtrl;

  String _selectedModel = ModelProviderPresetService.qwenTokenPlanDefaultModel;
  bool _obscureApiKey = true;
  bool _apiKeySaved = false;
  bool _isPortrait = false;
  bool _autoMixSfx = true;
  String? _templateTitle;
  String? _templateHtml;
  late List<MotiSfxItem> _selectedSfx;

  MotiRenderWorkerConfig _workerConfig = const MotiRenderWorkerConfig();
  HtmlWorkerHealth? _workerHealth;
  bool _checkingWorker = false;

  _StudioStage _stage = _StudioStage.idle;
  String _statusMessage = '';
  String? _errorMessage;
  String? _generatedHtml;
  String? _activeProjectDir;
  String? _htmlPreviewUrl;
  String? _mp4PreviewUrl;
  HtmlRenderArtifact? _renderedArtifact;
  List<HtmlRenderDefect> _defects = const [];
  bool _showMp4Tab = false;
  WebViewController? _webViewController;
  String? _webViewError;

  @override
  void initState() {
    super.initState();
    _baseUrlCtrl = TextEditingController(
      text: ModelProviderPresetService.qwenTokenPlanBaseUrl,
    );
    _apiKeyCtrl = TextEditingController();
    _promptCtrl = TextEditingController(text: widget.initialPrompt ?? '');
    _templateTitle = widget.initialTemplateTitle;
    _templateHtml = widget.initialTemplateHtml;
    _generatedHtml = widget.initialTemplateHtml;
    _selectedSfx = List<MotiSfxItem>.from(widget.initialSfxItems);
    unawaited(_loadSavedSettings());
    unawaited(_loadWorkerAndCheckHealth());
  }

  @override
  void dispose() {
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _promptCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSavedSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = prefs.getString(_prefBaseUrl)?.trim();
      final savedModel = prefs.getString(_prefModel)?.trim();
      String? savedKey;
      try {
        savedKey = await _secureStorage.read(key: _secureApiKey);
      } catch (_) {
        savedKey = prefs.getString(_secureApiKey);
      }
      if (!mounted) return;
      setState(() {
        if (savedUrl != null && savedUrl.isNotEmpty) {
          _baseUrlCtrl.text = savedUrl;
        }
        if (savedModel != null &&
            ModelProviderPresetService.qwenTokenPlanModels
                .contains(savedModel)) {
          _selectedModel = savedModel;
        }
        if (savedKey != null && savedKey.trim().isNotEmpty) {
          _apiKeyCtrl.text = savedKey.trim();
          _apiKeySaved = true;
        }
      });
    } catch (_) {
      // Ignore storage errors on headless environments.
    }
  }

  Future<void> _saveProviderSettings({bool showToast = false}) async {
    final baseUrl = _baseUrlCtrl.text.trim().isEmpty
        ? ModelProviderPresetService.qwenTokenPlanBaseUrl
        : _baseUrlCtrl.text.trim();
    final key = _apiKeyCtrl.text.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefBaseUrl, baseUrl);
      await prefs.setString(_prefModel, _selectedModel);
      try {
        if (key.isEmpty) {
          await _secureStorage.delete(key: _secureApiKey);
        } else {
          await _secureStorage.write(key: _secureApiKey, value: key);
        }
      } catch (_) {
        if (key.isEmpty) {
          await prefs.remove(_secureApiKey);
        } else {
          await prefs.setString(_secureApiKey, key);
        }
      }
      if (mounted) {
        setState(() => _apiKeySaved = key.isNotEmpty);
        if (showToast) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Qwen Token Plan settings saved locally'),
            ),
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _loadWorkerAndCheckHealth() async {
    try {
      final cfg = await _workerStore.load();
      if (!mounted) return;
      setState(() => _workerConfig = cfg);
      await _checkWorkerHealth();
    } catch (_) {}
  }

  Future<void> _checkWorkerHealth() async {
    if (_checkingWorker) return;
    setState(() => _checkingWorker = true);
    final health = await _workerConfig.toProvider().checkHealth(
          timeout: const Duration(seconds: 4),
        );
    if (!mounted) return;
    setState(() {
      _workerHealth = health;
      _checkingWorker = false;
    });
  }

  Future<void> _editWorkerConfig() async {
    final urlCtrl = TextEditingController(text: _workerConfig.endpointUrl);
    final tokCtrl = TextEditingController(text: _workerConfig.authToken);
    final saved = await showDialog<MotiRenderWorkerConfig>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _StudioPalette.surface,
        title: const Text('Mac Render Worker',
            style: TextStyle(color: _StudioPalette.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: urlCtrl,
              style: const TextStyle(color: _StudioPalette.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Endpoint URL',
                hintText: 'http://127.0.0.1:8790/v1/render/html',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: tokCtrl,
              obscureText: true,
              style: const TextStyle(color: _StudioPalette.textPrimary),
              decoration: const InputDecoration(
                labelText: 'Bearer Token (optional)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _StudioPalette.violet),
            onPressed: () => Navigator.pop(
              ctx,
              _workerConfig.copyWith(
                endpointUrl: urlCtrl.text.trim(),
                authToken: tokCtrl.text.trim(),
              ),
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    urlCtrl.dispose();
    tokCtrl.dispose();
    if (saved == null || !mounted) return;
    await _workerStore.save(saved);
    setState(() => _workerConfig = saved);
    unawaited(_checkWorkerHealth());
  }

  String _buildHyperFramesSystemPrompt() {
    final w = _isPortrait ? 1080 : 1920;
    final h = _isPortrait ? 1920 : 1080;
    return '''You are Moti Motion Studio, an expert HyperFrames 0.9.61 motion engineer.
Output ONE complete, self-contained HTML5 document (starting with <!doctype html>) that renders a crisp 6-second 30fps motion graphic at ${w}x$h.
Hard rules:
1. Root element MUST be: <div id="root" data-composition-id="main" data-start="0" data-duration="6" data-width="$w" data-height="$h">.
2. Register window.__timelines = window.__timelines || {}; window.__timelines['main'] = { pause(){}, play(){}, duration(){ return 6; }, totalTime(t){ render(t); return t; }, seek(t){ render(t); return t; }, progress(p){ render(p*6); return p; } }; and call render(0) on load.
3. Deterministic pure function render(t): NEVER use requestAnimationFrame, setInterval, setTimeout, Date.now, performance.now, unseeded Math.random, or CSS animations/transitions.
4. Color palette rule: NEVER use dark-green or army-green backgrounds! Use clean obsidian-indigo (#0F0F1F), electric-violet (#8B5CF6), ice-blue (#56CCF2), and warm gold (#F5B74F) or coral (#FF6B8A) highlights. Keep backgrounds clearly lit above pure black.
5. Offline-only: zero external scripts, CDNs, or web fonts. Use clean system sans-serif typography, 6% safe margins, continuous fluid motion (no frozen holds > 1.2s), and real audience-facing copy with zero tool/debug labels.
6. Return ONLY the complete HTML document (optionally inside a single ```html fenced block).''';
  }

  Future<String> _generateHtmlWithQwen(String userPrompt) async {
    final apiKey = _apiKeyCtrl.text.trim();
    if (apiKey.isEmpty) {
      throw StateError(
        'Enter your Qwen Token Plan API key first (stored locally, never hardcoded).',
      );
    }
    final endpoint = Uri.parse(
      ModelProviderPresetService.qwenTokenPlanChatCompletionsUrl(
        _baseUrlCtrl.text,
      ),
    );
    final userMsg = StringBuffer()
      ..writeln('Create a polished ${_isPortrait ? "9:16 vertical" : "16:9 widescreen"} motion video:')
      ..writeln(userPrompt.trim());
    if (_templateHtml != null && _templateHtml!.trim().isNotEmpty) {
      final snippet = _templateHtml!.length > 6000
          ? _templateHtml!.substring(0, 6000)
          : _templateHtml!;
      userMsg
        ..writeln('\nRemake / adapt based on template "${_templateTitle ?? "Motion Market Template"}":')
        ..writeln(snippet);
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(endpoint).timeout(const Duration(seconds: 25));
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      final payload = utf8.encode(jsonEncode({
        'model': _selectedModel,
        'temperature': 0.35,
        'messages': [
          {'role': 'system', 'content': _buildHyperFramesSystemPrompt()},
          {'role': 'user', 'content': userMsg.toString()},
        ],
      }));
      req.contentLength = payload.length;
      req.add(payload);
      final res = await req.close().timeout(const Duration(seconds: 90));
      final body = await utf8.decoder.bind(res).join().timeout(const Duration(seconds: 90));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final preview = body.length > 260 ? '${body.substring(0, 260)}...' : body;
        throw HttpException('Qwen API HTTP ${res.statusCode}: $preview', uri: endpoint);
      }
      final decoded = jsonDecode(body);
      final choices = decoded is Map ? decoded['choices'] : null;
      final content = (choices is List && choices.isNotEmpty)
          ? (choices.first['message']?['content']?.toString() ?? '')
          : '';
      return _extractHtmlDocument(content);
    } finally {
      client.close(force: true);
    }
  }

  String _extractHtmlDocument(String raw) {
    final trimmed = raw.trim();
    final fence = RegExp(r'```(?:html|HTML)?\s*([\s\S]*?)```').firstMatch(trimmed);
    final candidate = (fence?.group(1) ?? trimmed).trim();
    final docStart = candidate.toLowerCase().indexOf('<!doctype');
    final htmlStart = candidate.toLowerCase().indexOf('<html');
    final start = docStart >= 0 ? docStart : htmlStart;
    if (start >= 0) {
      final htmlEnd = candidate.toLowerCase().lastIndexOf('</html>');
      if (htmlEnd > start) {
        return candidate.substring(start, htmlEnd + 7).trim();
      }
      return candidate.substring(start).trim();
    }
    if (candidate.contains('<div') && candidate.contains('__timelines')) {
      return '<!doctype html><html><body>$candidate</body></html>';
    }
    throw const FormatException(
      'Model response did not contain a valid HTML document.',
    );
  }

  Future<Directory> _resolveStudioDirectory() async {
    final explicit = widget.workspacePath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      final dir = Directory(explicit);
      await dir.create(recursive: true);
      return dir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'moti_video_studio', 'current'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<Map<String, String>> _saveWorkspaceAndPreview(String html) async {
    final dir = await _resolveStudioDirectory();
    final indexFile = File(p.join(dir.path, 'index.html'));
    final configFile = File(p.join(dir.path, 'hyperframes.json'));
    await indexFile.writeAsString(html, flush: true);
    await configFile.writeAsString(
      MotiTemplateService.hyperframesJson,
      flush: true,
    );
    _activeProjectDir = dir.path;
    try {
      final url = await _previewService.startPreview(dir.path);
      _htmlPreviewUrl = '$url/index.html?t=${DateTime.now().millisecondsSinceEpoch}';
      _loadWebViewUrl(_htmlPreviewUrl!);
    } catch (error) {
      _webViewError = 'Local preview server unavailable: $error';
    }
    return {
      'index.html': html,
      'hyperframes.json': MotiTemplateService.hyperframesJson,
    };
  }

  void _loadWebViewUrl(String url) {
    try {
      _webViewController ??= WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(_StudioPalette.bg);
      _webViewController!.loadRequest(Uri.parse(url));
      _webViewError = null;
    } catch (error) {
      _webViewError = 'Inline WebView preview unavailable here: $error';
    }
  }

  Future<String?> _writeMp4PlayerPage(String mp4Path) async {
    final dirPath = _activeProjectDir;
    if (dirPath == null) return null;
    final targetMp4 = File(p.join(dirPath, 'studio_preview.mp4'));
    await File(mp4Path).copy(targetMp4.path);
    const playerHtml = '''<!doctype html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<style>
  html,body{margin:0;padding:0;width:100%;height:100%;background:#0F0F1F;display:flex;align-items:center;justify-content:center;overflow:hidden;}
  video{width:100%;height:100%;max-height:100vh;object-fit:contain;background:#0F0F1F;}
</style>
</head>
<body>
  <video controls playsinline autoplay loop src="studio_preview.mp4"></video>
</body>
</html>''';
    await File(p.join(dirPath, 'video_preview.html'))
        .writeAsString(playerHtml, flush: true);
    final base = _previewService.previewUrl ?? await _previewService.startPreview(dirPath);
    return '$base/video_preview.html?t=${DateTime.now().millisecondsSinceEpoch}';
  }

  List<Map<String, dynamic>>? _buildSfxEventsPayload() {
    if (!_autoMixSfx || _selectedSfx.isEmpty) return null;
    return [
      for (var i = 0; i < _selectedSfx.length && i < 40; i++)
        _selectedSfx[i].cueJson.toWorkerSfxEvent(
              timeOverride: _selectedSfx[i].cueJson.time > 0
                  ? _selectedSfx[i].cueJson.time
                  : double.parse((0.2 + i * 1.4).toStringAsFixed(2)),
            ),
    ];
  }

  Future<void> _runGenerateAndRender() async {
    final prompt = _promptCtrl.text.trim();
    if (prompt.isEmpty) {
      setState(() => _errorMessage = 'Describe the motion video you want to generate.');
      return;
    }
    await _saveProviderSettings();
    setState(() {
      _stage = _StudioStage.generatingHtml;
      _statusMessage = 'Generating deterministic HyperFrames HTML via $_selectedModel...';
      _errorMessage = null;
      _defects = const [];
      _renderedArtifact = null;
      _mp4PreviewUrl = null;
      _showMp4Tab = false;
    });
    try {
      final html = await _generateHtmlWithQwen(prompt);
      if (!mounted) return;
      setState(() {
        _generatedHtml = html;
        _stage = _StudioStage.savingWorkspace;
        _statusMessage = 'Saving workspace & launching live HTML preview...';
      });
      final projectFiles = await _saveWorkspaceAndPreview(html);
      await _dispatchToRenderWorker(projectFiles);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _StudioStage.error;
        _errorMessage = error.toString();
      });
    }
  }

  Future<void> _renderCurrentHtmlOnly() async {
    final html = _generatedHtml?.trim();
    if (html == null || html.isEmpty) return;
    setState(() {
      _stage = _StudioStage.savingWorkspace;
      _statusMessage = 'Preparing current HTML for Mac Render Worker...';
      _errorMessage = null;
      _defects = const [];
      _showMp4Tab = false;
    });
    try {
      final projectFiles = await _saveWorkspaceAndPreview(html);
      await _dispatchToRenderWorker(projectFiles);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _StudioStage.error;
        _errorMessage = error.toString();
      });
    }
  }

  Future<void> _dispatchToRenderWorker(Map<String, String> projectFiles) async {
    if (!mounted) return;
    setState(() {
      _stage = _StudioStage.renderingMp4;
      _statusMessage = _autoMixSfx
          ? 'Rendering verified MP4 + mixing SFX on Mac Worker...'
          : 'Rendering verified MP4 on Mac Worker...';
    });
    final digest = computeFilesContentDigest(projectFiles);
    final w = _isPortrait ? 1080 : 1920;
    final h = _isPortrait ? 1920 : 1080;
    try {
      final artifact = await _workerConfig.toProvider().render(
            MotiStudioRenderRequest(
              sourceUrl: _htmlPreviewUrl ?? 'http://127.0.0.1/index.html',
              viewportWidth: w,
              viewportHeight: h,
              format: HtmlRenderFormat.mp4,
              suggestedName: 'moti-studio',
              inlineHtml: projectFiles['index.html'],
              projectFiles: projectFiles,
              contentDigest: digest,
              fps: _workerConfig.fps,
              quality: _workerConfig.quality,
              verify: true,
              autoSfx: _autoMixSfx,
              sfxEvents: _buildSfxEventsPayload(),
            ),
          );
      final mp4Url = await _writeMp4PlayerPage(artifact.path);
      if (!mounted) return;
      setState(() {
        _renderedArtifact = artifact;
        _mp4PreviewUrl = mp4Url;
        _showMp4Tab = mp4Url != null;
        _stage = _StudioStage.done;
        _statusMessage = 'Render complete (${(artifact.bytes / 1024).toStringAsFixed(0)} KB)';
      });
      if (mp4Url != null) _loadWebViewUrl(mp4Url);
    } on HtmlRenderException catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _StudioStage.error;
        _defects = error.defects;
        _errorMessage = error.message;
      });
    }
  }

  Future<void> _shareMp4() async {
    final artifact = _renderedArtifact;
    if (artifact == null) return;
    await Share.shareXFiles(
      [XFile(artifact.path, mimeType: 'video/mp4')],
      subject: _templateTitle ?? 'Moti Studio MP4',
    );
  }

  Future<void> _saveMp4ToMovies() async {
    final artifact = _renderedArtifact;
    if (artifact == null) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final moviesDir = Directory(p.join(docs.path, 'Movies', 'Moti'));
      final stored = await const HtmlArtifactStore().materialize(
        artifact,
        directory: moviesDir,
        fileName: 'moti-${DateTime.now().millisecondsSinceEpoch}.mp4',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved MP4 to ${stored.path}')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: $error')),
      );
    }
  }

  bool get _isBusy =>
      _stage == _StudioStage.generatingHtml ||
      _stage == _StudioStage.savingWorkspace ||
      _stage == _StudioStage.renderingMp4;

  @override
  Widget build(BuildContext context) {
    final workerOnline = _workerHealth?.ok == true;
    return Scaffold(
      backgroundColor: _StudioPalette.bg,
      appBar: AppBar(
        backgroundColor: _StudioPalette.surface,
        foregroundColor: _StudioPalette.textPrimary,
        elevation: 0,
        title: const Text(
          'Moti Video Studio',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          InkWell(
            onTap: _editWorkerConfig,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _StudioPalette.card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: workerOnline
                      ? _StudioPalette.iceBlue.withValues(alpha: 0.6)
                      : _StudioPalette.gold.withValues(alpha: 0.6),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    workerOnline ? Icons.bolt_rounded : Icons.lan_outlined,
                    size: 14,
                    color: workerOnline
                        ? _StudioPalette.iceBlue
                        : _StudioPalette.gold,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _checkingWorker
                        ? 'Worker...'
                        : (workerOnline ? 'Worker :8790' : 'Worker Config'),
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _StudioPalette.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          _buildProviderCard(),
          const SizedBox(height: 12),
          _buildPromptCard(),
          if (_isBusy || _statusMessage.isNotEmpty || _errorMessage != null) ...[
            const SizedBox(height: 12),
            _buildStatusCard(),
          ],
          if (_htmlPreviewUrl != null || _mp4PreviewUrl != null) ...[
            const SizedBox(height: 12),
            _buildPreviewCard(),
          ],
          if (_renderedArtifact != null || _defects.isNotEmpty) ...[
            const SizedBox(height: 12),
            _buildVerifierAndExportCard(),
          ],
        ],
      ),
    );
  }

  Widget _buildProviderCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _StudioPalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _StudioPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome_rounded,
                        size: 16, color: _StudioPalette.iceBlue),
                    SizedBox(width: 6),
                    Text(
                      'Qwen Token Plan',
                      style: TextStyle(
                        color: _StudioPalette.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _apiKeySaved
                        ? _StudioPalette.iceBlue.withValues(alpha: 0.16)
                        : _StudioPalette.gold.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _apiKeySaved ? 'Key Saved Locally' : 'Enter Key Below',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _apiKeySaved
                          ? _StudioPalette.iceBlue
                          : _StudioPalette.gold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: ModelProviderPresetService.qwenTokenPlanModels.map((m) {
                final selected = m == _selectedModel;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(m),
                    selected: selected,
                    onSelected: (_) => setState(() => _selectedModel = m),
                    selectedColor: _StudioPalette.violet,
                    backgroundColor: _StudioPalette.card,
                    side: BorderSide(
                      color: selected
                          ? _StudioPalette.iceBlue
                          : _StudioPalette.border,
                    ),
                    labelStyle: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? Colors.white
                          : _StudioPalette.textSecondary,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _apiKeyCtrl,
            obscureText: _obscureApiKey,
            style: const TextStyle(
              color: _StudioPalette.textPrimary,
              fontSize: 13,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: _StudioPalette.input,
              labelText: 'API Key (stored locally, never hardcoded)',
              labelStyle: const TextStyle(
                color: _StudioPalette.textSecondary,
                fontSize: 12,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _StudioPalette.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _StudioPalette.border),
              ),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: Icon(
                      _obscureApiKey ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                      color: _StudioPalette.textSecondary,
                    ),
                    onPressed: () =>
                        setState(() => _obscureApiKey = !_obscureApiKey),
                  ),
                  IconButton(
                    tooltip: 'Save Key',
                    icon: const Icon(
                      Icons.save_outlined,
                      size: 18,
                      color: _StudioPalette.iceBlue,
                    ),
                    onPressed: () => _saveProviderSettings(showToast: true),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPromptCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _StudioPalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _StudioPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_templateTitle != null && _templateTitle!.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: _StudioPalette.violet.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _StudioPalette.violet.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.layers_rounded,
                      size: 15, color: _StudioPalette.iceBlue),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Template: $_templateTitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _StudioPalette.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    constraints: const BoxConstraints(),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close,
                        size: 16, color: _StudioPalette.textSecondary),
                    onPressed: () => setState(() {
                      _templateTitle = null;
                      _templateHtml = null;
                    }),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _promptCtrl,
            maxLines: 4,
            minLines: 2,
            style: const TextStyle(
              color: _StudioPalette.textPrimary,
              fontSize: 13.5,
            ),
            decoration: InputDecoration(
              filled: true,
              fillColor: _StudioPalette.input,
              hintText:
                  'Describe your motion video (e.g., Kinetic product launch title, pricing reveal, or remake instructions)...',
              hintStyle: const TextStyle(
                color: _StudioPalette.textMuted,
                fontSize: 12.5,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _StudioPalette.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: _StudioPalette.border),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: const Text('16:9 HD'),
                selected: !_isPortrait,
                onSelected: (_) => setState(() => _isPortrait = false),
                selectedColor: _StudioPalette.violet,
                backgroundColor: _StudioPalette.card,
                labelStyle: TextStyle(
                  color: !_isPortrait ? Colors.white : _StudioPalette.textSecondary,
                  fontSize: 12,
                ),
              ),
              ChoiceChip(
                label: const Text('9:16 Vertical'),
                selected: _isPortrait,
                onSelected: (_) => setState(() => _isPortrait = true),
                selectedColor: _StudioPalette.violet,
                backgroundColor: _StudioPalette.card,
                labelStyle: TextStyle(
                  color: _isPortrait ? Colors.white : _StudioPalette.textSecondary,
                  fontSize: 12,
                ),
              ),
              FilterChip(
                label: Text(
                  _selectedSfx.isEmpty
                      ? 'Auto-Mix Real SFX'
                      : 'Mix ${_selectedSfx.length} SFX Cues',
                ),
                selected: _autoMixSfx,
                onSelected: (v) => setState(() => _autoMixSfx = v),
                selectedColor: _StudioPalette.iceBlue.withValues(alpha: 0.22),
                backgroundColor: _StudioPalette.card,
                checkmarkColor: _StudioPalette.iceBlue,
                labelStyle: TextStyle(
                  color: _autoMixSfx
                      ? _StudioPalette.iceBlue
                      : _StudioPalette.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: _StudioPalette.violet,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _isBusy ? null : _runGenerateAndRender,
                  icon: const Icon(Icons.movie_creation_outlined, size: 18),
                  label: const Text(
                    'Generate & Render MP4',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (_generatedHtml != null && _generatedHtml!.isNotEmpty) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _StudioPalette.iceBlue,
                    side: const BorderSide(color: _StudioPalette.iceBlue),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _isBusy ? null : _renderCurrentHtmlOnly,
                  child: const Text('Render'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard() {
    final isErr = _errorMessage != null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isErr
            ? _StudioPalette.coral.withValues(alpha: 0.14)
            : _StudioPalette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isErr ? _StudioPalette.coral : _StudioPalette.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_isBusy)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: _StudioPalette.iceBlue,
              ),
            )
          else
            Icon(
              isErr ? Icons.error_outline : Icons.check_circle_outline,
              size: 18,
              color: isErr ? _StudioPalette.coral : _StudioPalette.iceBlue,
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isErr ? _errorMessage! : _statusMessage,
              style: TextStyle(
                color: isErr
                    ? _StudioPalette.coral
                    : _StudioPalette.textPrimary,
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _StudioPalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _StudioPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.play_circle_outline,
                        size: 16, color: _StudioPalette.iceBlue),
                    SizedBox(width: 6),
                    Text(
                      'Live Preview',
                      style: TextStyle(
                        color: _StudioPalette.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    if (_htmlPreviewUrl != null)
                      ChoiceChip(
                        label: const Text('HTML Stage'),
                        selected: !_showMp4Tab,
                        onSelected: (_) {
                          setState(() => _showMp4Tab = false);
                          _loadWebViewUrl(_htmlPreviewUrl!);
                        },
                        selectedColor: _StudioPalette.violet,
                        backgroundColor: _StudioPalette.card,
                        labelStyle:
                            const TextStyle(fontSize: 11, color: Colors.white),
                      ),
                    if (_mp4PreviewUrl != null)
                      ChoiceChip(
                        label: const Text('MP4 Video'),
                        selected: _showMp4Tab,
                        onSelected: (_) {
                          setState(() => _showMp4Tab = true);
                          _loadWebViewUrl(_mp4PreviewUrl!);
                        },
                        selectedColor: _StudioPalette.iceBlue,
                        backgroundColor: _StudioPalette.card,
                        labelStyle: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _showMp4Tab ? _StudioPalette.bg : Colors.white,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: AspectRatio(
              aspectRatio: _isPortrait ? 9 / 14 : 16 / 9,
              child: _webViewController != null && _webViewError == null
                  ? WebViewWidget(controller: _webViewController!)
                  : Container(
                      color: _StudioPalette.bg,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        _webViewError ?? 'Preview ready',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: _StudioPalette.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVerifierAndExportCard() {
    final artifact = _renderedArtifact;
    final passed = artifact?.verifiedCurrentRender == true && _defects.isEmpty;
    final keyframeUrl = artifact?.keyframeStripUrl;
    final sfxCount = (artifact?.metadata['sfxMixedCount'] as num?)?.toInt();
    final authHeaders = _workerConfig.authToken.trim().isNotEmpty
        ? {'Authorization': 'Bearer ${_workerConfig.authToken.trim()}'}
        : null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _StudioPalette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _StudioPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: (passed ? _StudioPalette.iceBlue : _StudioPalette.coral)
                      .withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: passed ? _StudioPalette.iceBlue : _StudioPalette.coral,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      passed ? Icons.verified_rounded : Icons.warning_amber_rounded,
                      size: 14,
                      color: passed ? _StudioPalette.iceBlue : _StudioPalette.coral,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      passed ? 'V4 Verifier: Passed' : 'V4 Verifier: Defects',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: passed ? _StudioPalette.iceBlue : _StudioPalette.coral,
                      ),
                    ),
                  ],
                ),
              ),
              if (sfxCount != null && sfxCount > 0)
                Chip(
                  backgroundColor: _StudioPalette.violet.withValues(alpha: 0.2),
                  side: BorderSide.none,
                  label: Text(
                    '$sfxCount SFX Mixed (48kHz AAC)',
                    style: const TextStyle(
                      fontSize: 11,
                      color: _StudioPalette.textPrimary,
                    ),
                  ),
                ),
            ],
          ),
          if (_defects.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final defect in _defects)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '• [${defect.code}] ${defect.summary}',
                  style: const TextStyle(
                    color: _StudioPalette.coral,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
          if (keyframeUrl != null && keyframeUrl.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              '4-Frame Keyframe Contact Sheet',
              style: TextStyle(
                color: _StudioPalette.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.network(
                keyframeUrl,
                headers: authHeaders,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  height: 76,
                  color: _StudioPalette.card,
                  alignment: Alignment.center,
                  child: const Text(
                    'Keyframe contact sheet unavailable',
                    style: TextStyle(
                      color: _StudioPalette.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (artifact != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _StudioPalette.iceBlue,
                      foregroundColor: _StudioPalette.bg,
                    ),
                    onPressed: _shareMp4,
                    icon: const Icon(Icons.ios_share_rounded, size: 17),
                    label: const Text('Share MP4',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _StudioPalette.textPrimary,
                      side: const BorderSide(color: _StudioPalette.border),
                    ),
                    onPressed: _saveMp4ToMovies,
                    icon: const Icon(Icons.save_alt_rounded, size: 17),
                    label: const Text('Save to Movies'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
