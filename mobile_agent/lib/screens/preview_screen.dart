// lib/screens/preview_screen.dart
// Preview Screen — Full-screen preview with toolbar controls.
//
// Provides a dedicated screen for WebView preview with:
// - Device selector with categorized presets
// - Rotate, zoom, refresh controls
// - Editable URL bar
// - Split view toggle (editor + preview side by side)
// - Full-screen mode toggle
// - Loading states and error handling

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/theme.dart';
import '../services/html_render_provider.dart';
import '../services/moti_render_worker_config.dart';
import '../services/preview_service.dart';
import '../widgets/webview_preview.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Preview Screen
// ═══════════════════════════════════════════════════════════════════════════

/// Full-screen preview screen with comprehensive toolbar controls.
///
/// Layout:
/// ```
/// ┌────────────────────────────────────────┐
/// │ [Device] [Rotate] [Refresh] [Split]   │  ← App Bar
/// ┌────────────────────────────────────────┐
/// │     ┌──────────────────────┐          │
/// │     │   WebView            │          │  ← Preview Area
/// │     │   (device frame)     │          │
/// └────────────────────────────────────────┘
/// ```
///
/// Usage:
/// ```dart
/// Navigator.push(context, MaterialPageRoute(
///   builder: (_) => PreviewScreen(
///     projectPath: '/path/to/html/project',
///     initialUrl: 'http://127.0.0.1:8080',
///     reloadStream: previewService.onFileChange,
///   ),
/// ));
/// ```
class PreviewScreen extends StatefulWidget {
  /// Project path being previewed.
  final String projectPath;

  /// Initial URL to load.
  final String? initialUrl;

  /// Stream for auto-reload.
  final Stream<void>? reloadStream;

  /// Initial device preset name.
  final String? initialDeviceName;

  /// Start in split view.
  final bool startInSplitView;

  /// Child widget for split view (e.g., editor panel).
  final Widget? splitViewChild;

  /// Renderer used by the export actions and preview evidence lane.
  final HtmlRenderProvider renderProvider;

  /// HyperFrames/Helper renderer. MP4 rendering needs Node.js, Chromium and
  /// FFmpeg outside the APK; callers can override its endpoint when needed.
  final HtmlRenderProvider? videoRenderProvider;

  /// HTML-to-PPTX worker. The default mode preserves the rendered slide as a
  /// full-slide image for pixel fidelity.
  final HtmlRenderProvider? pptxRenderProvider;

  const PreviewScreen({
    super.key,
    required this.projectPath,
    this.initialUrl,
    this.reloadStream,
    this.initialDeviceName,
    this.startInSplitView = false,
    this.splitViewChild,
    this.renderProvider = const PlatformHtmlRenderProvider(),
    this.videoRenderProvider,
    this.pptxRenderProvider,
  });

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

// ── State ──────────────────────────────────────────────────────────────────

class _PreviewScreenState extends State<PreviewScreen> {
  late PreviewService _previewService;
  String? _previewUrl;
  bool _isServerStarting = false;
  String? _serverError;
  bool _isSplitView = false;
  double _splitRatio = 0.5;

  late String _selectedDeviceName;
  DeviceViewport get _selectedDevice =>
      PreviewService.devicePresets[_selectedDeviceName]!;

  bool _isFullScreen = false;
  bool _isExporting = false;
  late HtmlRenderProvider _videoRenderProvider;
  late final HtmlRenderProvider _pptxRenderProvider;

  final MotiRenderWorkerConfigStore _workerConfigStore =
      const MotiRenderWorkerConfigStore();
  MotiRenderWorkerConfig _workerConfig = const MotiRenderWorkerConfig();

  /// Broadcast view of the reload signal shared by the WebView and the
  /// stale-render watcher (a single-subscription stream cannot feed both).
  Stream<void>? _reloadBroadcast;
  StreamSubscription<void>? _reloadSubscription;
  String? _lastRenderedDigest;
  HtmlRenderArtifact? _lastRenderedArtifact;
  String? _currentDigest;

  bool get _renderIsStale =>
      _lastRenderedDigest != null &&
      _currentDigest != null &&
      _currentDigest != _lastRenderedDigest;

  @override
  void initState() {
    super.initState();
    _previewService = PreviewService();
    _selectedDeviceName = widget.initialDeviceName ?? 'iPhone 14';
    _isSplitView = widget.startInSplitView;
    _videoRenderProvider =
        widget.videoRenderProvider ?? _workerConfig.toProvider();
    _pptxRenderProvider =
        widget.pptxRenderProvider ?? HtmlPptxRenderProvider();
    _reloadBroadcast = (widget.reloadStream ?? _previewService.onFileChange)
        .asBroadcastStream();
    _reloadSubscription =
        _reloadBroadcast!.listen((_) => unawaited(_refreshProjectDigest()));
    unawaited(_loadWorkerConfig());

    if (widget.initialUrl != null) {
      _previewUrl = widget.initialUrl;
    } else {
      _startServer();
    }
  }

  Future<void> _startServer() async {
    setState(() {
      _isServerStarting = true;
      _serverError = null;
    });
    try {
      final url = await _previewService.startPreview(widget.projectPath);
      setState(() {
        _previewUrl = url;
        _isServerStarting = false;
      });
    } catch (e) {
      setState(() {
        _serverError = e.toString();
        _isServerStarting = false;
      });
    }
  }

  void _toggleSplitView() {
    setState(() => _isSplitView = !_isSplitView);
    HapticFeedback.lightImpact();
  }

  void _toggleFullScreen() {
    setState(() => _isFullScreen = !_isFullScreen);
    if (_isFullScreen) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _onDeviceSelected(String? name) {
    if (name == null) return;
    setState(() => _selectedDeviceName = name);
    HapticFeedback.lightImpact();
  }

  void _onSplitDragUpdate(DragUpdateDetails d, double totalW) {
    setState(() =>
        _splitRatio = (_splitRatio + d.delta.dx / totalW).clamp(0.2, 0.8));
  }

  @override
  void dispose() {
    _reloadSubscription?.cancel();
    _previewService.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  // ═══════════════════════════════════════════════════════════════════
  // Build
  // ═══════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    if (_isFullScreen) {
      return Scaffold(
        backgroundColor: AppTheme.background,
        body: SafeArea(
            child: Stack(children: [
          _buildPreviewContent(),
          Positioned(
              top: 12,
              right: 12,
              child: _floatingBtn(
                  Icons.fullscreen_exit, 'Exit Fullscreen', _toggleFullScreen)),
        ])),
      );
    }
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: _buildAppBar(),
      body: SafeArea(
        child: Column(children: [
          if (_renderIsStale) _buildStaleBanner(),
          Expanded(child: _buildBody()),
        ]),
      ),
    );
  }

  // ── App Bar ──────────────────────────────────────────────────────

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: AppTheme.backgroundElevated,
      foregroundColor: AppTheme.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
      leading: IconButton(
          icon: const Icon(Icons.arrow_back, size: 20),
          onPressed: () => Navigator.of(context).pop(),
          tooltip: 'Back'),
      title: Row(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.preview, size: 18, color: AppTheme.primary),
        const SizedBox(width: 8),
        const Text('Preview',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        if (_previewUrl != null) ...[
          const SizedBox(width: 12),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: AppTheme.success.withOpacity(0.15),
              borderRadius: BorderRadius.circular(4)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 6,
                    height: 6,
                decoration: const BoxDecoration(
                  color: AppTheme.success, shape: BoxShape.circle)),
              const SizedBox(width: 6),
                Text('Live',
                    style: TextStyle(
                        fontSize: 10,
                fontWeight: FontWeight.w600,
                color: AppTheme.success.withOpacity(0.9),
                fontFamily: AppTheme.fontCode)),
            ])),
        ],
      ]),
      actions: [
        _buildDeviceMenu(),
        const SizedBox(width: 4),
        _ABtn(
          icon: Icons.image_outlined,
          tip: _isExporting ? 'Exporting PNG' : 'Export PNG',
          onPressed: _isExporting ? null : () => _export(HtmlRenderFormat.png),
        ),
        _ABtn(
          icon: Icons.picture_as_pdf_outlined,
          tip: _isExporting ? 'Exporting PDF' : 'Export PDF',
          onPressed: _isExporting ? null : () => _export(HtmlRenderFormat.pdf),
        ),
        _ABtn(
          icon: Icons.movie_creation_outlined,
          tip: _isExporting ? 'Exporting MP4' : 'Export MP4',
          onPressed: _isExporting ? null : _exportVideo,
        ),
        _ABtn(
          icon: Icons.slideshow_outlined,
          tip: _isExporting ? 'Exporting PPTX' : 'Export PPTX',
          onPressed: _isExporting ? null : _exportPptx,
        ),
        _ABtn(
          icon: Icons.dns_outlined,
          tip: 'Render Worker settings',
          onPressed: _openWorkerConfigDialog,
        ),
        _ABtn(
            icon: _isSplitView ? Icons.view_agenda : Icons.vertical_split,
          tip: _isSplitView ? 'Close Split' : 'Split View',
            onPressed: _toggleSplitView,
            active: _isSplitView),
        _ABtn(
            icon: Icons.fullscreen,
            tip: 'Fullscreen',
          onPressed: _toggleFullScreen),
        const SizedBox(width: 8),
      ],
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1, color: AppTheme.divider)),
    );
  }

  Future<void> _export(HtmlRenderFormat format) async {
    await _exportWithProvider(format, widget.renderProvider);
  }

  Future<void> _exportVideo() async {
    await _exportWithProvider(HtmlRenderFormat.mp4, _videoRenderProvider);
  }

  Future<void> _exportPptx() async {
    await _exportWithProvider(HtmlRenderFormat.pptx, _pptxRenderProvider);
  }

  Future<void> _exportWithProvider(
    HtmlRenderFormat format,
    HtmlRenderProvider provider,
  ) async {
    final url = _previewUrl;
    if (url == null || _isExporting) return;
    setState(() => _isExporting = true);
    final remote =
        format == HtmlRenderFormat.mp4 || format == HtmlRenderFormat.pptx;
    try {
      final viewport = _selectedDevice;
      Map<String, String>? projectFiles;
      String? digest;
      if (remote) {
        // The Mac worker cannot reach the phone-local preview server, so
        // ship the actual project sources plus their canonical digest.
        projectFiles =
            await collectHtmlProjectFiles(Directory(widget.projectPath));
        digest = computeFilesContentDigest(projectFiles);
        _currentDigest = digest;
      }
      final artifact = await provider.render(
        HtmlRenderRequest(
          sourceUrl: url,
          viewportWidth: viewport.width.toInt(),
          viewportHeight: viewport.height.toInt(),
          deviceScaleFactor: viewport.devicePixelRatio,
          format: format,
          suggestedName: 'mobilecode-preview',
          timeout: remote
              ? const Duration(minutes: 5)
              : const Duration(seconds: 15),
          inlineHtml: projectFiles?['index.html'],
          projectFiles: projectFiles,
          contentDigest: digest,
          fps: remote ? _workerConfig.fps : null,
          quality: remote ? _workerConfig.quality : null,
        ),
      );
      final documents = await getApplicationDocumentsDirectory();
      final stored = await const HtmlArtifactStore().materialize(
        artifact,
        directory: Directory(p.join(documents.path, 'exports', 'html')),
        fileName:
            'mobilecode-preview-${DateTime.now().millisecondsSinceEpoch}.${format.extension}',
      );
      if (remote && mounted) {
        setState(() {
          _lastRenderedArtifact = stored;
          _lastRenderedDigest = stored.contentDigest ?? digest;
        });
      }
      await Share.shareXFiles(
        [XFile(stored.path, mimeType: stored.mimeType)],
        subject: 'MobileCode HTML ${format.id} preview',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${format.id.toUpperCase()} exported - ${stored.bytes} bytes')),
        );
      }
    } on HtmlRenderException catch (error) {
      if (mounted) _showRenderError(format, error);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${format.id.toUpperCase()} export failed: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _loadWorkerConfig() async {
    try {
      final config = await _workerConfigStore.load();
      if (!mounted) return;
      setState(() => _applyWorkerConfig(config));
    } catch (error) {
      debugPrint('[PreviewScreen] Render Worker config load failed: $error');
    }
  }

  void _applyWorkerConfig(MotiRenderWorkerConfig config) {
    _workerConfig = config;
    // An injected provider (tests, custom hosts) always wins.
    if (widget.videoRenderProvider == null) {
      _videoRenderProvider = config.toProvider();
    }
  }

  Future<void> _refreshProjectDigest() async {
    if (_lastRenderedDigest == null) return;
    try {
      final digest =
          await computeProjectContentDigest(Directory(widget.projectPath));
      if (!mounted) return;
      setState(() => _currentDigest = digest);
    } catch (error) {
      debugPrint('[PreviewScreen] Digest refresh failed: $error');
    }
  }

  Future<void> _openWorkerConfigDialog() async {
    final result = await showDialog<MotiRenderWorkerConfig>(
      context: context,
      builder: (_) => _RenderWorkerConfigDialog(initial: _workerConfig),
    );
    if (result == null || !mounted) return;
    await _workerConfigStore.save(result);
    if (!mounted) return;
    setState(() => _applyWorkerConfig(result));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Render Worker settings saved')),
    );
  }

  Widget _buildStaleBanner() {
    final artifact = _lastRenderedArtifact;
    return Material(
      color: AppTheme.warning.withOpacity(0.16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(children: [
          const Icon(Icons.warning_amber_rounded,
              size: 18, color: AppTheme.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'HTML changed — previous MP4/render is stale, re-render needed'
              '${artifact == null ? '' : ' (${artifact.format.id.toUpperCase()})'}',
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.warning),
            ),
          ),
          TextButton(
            onPressed: _isExporting
                ? null
                : artifact?.format == HtmlRenderFormat.pptx
                    ? _exportPptx
                    : _exportVideo,
            child: const Text('Re-render'),
          ),
        ]),
      ),
    );
  }

  void _showRenderError(HtmlRenderFormat format, HtmlRenderException error) {
    final label = format.id.toUpperCase();
    final String text;
    Color color = AppTheme.error;
    if (error.errorKind == HtmlRenderErrorKind.authFailed) {
      text = '$label export: the Render Worker rejected the access token. '
          'Update it in Render Worker settings.';
    } else if (error.isUnknownInfrastructure) {
      color = AppTheme.warning;
      text = '$label export could not reach the Render Worker. Your HTML was '
          'not judged — check that the Mac worker and SSH tunnel '
          '(127.0.0.1:8790) are running, then retry.';
    } else {
      final defects = error.defects.isEmpty
          ? error.message
          : error.defects.take(3).map((d) => '• ${d.summary}').join('\n');
      text = '$label export found problems in the HTML:\n$defects';
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: color.withOpacity(0.92),
        duration: const Duration(seconds: 8),
        content: Text(text, style: const TextStyle(color: Colors.white)),
        action: error.isUnknownInfrastructure
            ? SnackBarAction(
                label: 'Settings',
                textColor: Colors.white,
                onPressed: _openWorkerConfigDialog,
              )
            : null,
      ),
    );
  }

  Widget _buildDeviceMenu() {
    return PopupMenuButton<String>(
      tooltip: 'Select Device',
      color: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppTheme.border)),
      offset: const Offset(0, 40),
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(_devIcon(_selectedDevice), size: 16, color: AppTheme.primary),
          const SizedBox(width: 6),
            Text(_selectedDeviceName,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppTheme.textPrimary)),
          const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down,
                size: 18, color: AppTheme.textSecondary),
        ])),
      itemBuilder: (ctx) => _deviceMenuItems(),
      onSelected: _onDeviceSelected,
    );
  }

  List<PopupMenuEntry<String>> _deviceMenuItems() {
    final entries = <PopupMenuEntry<String>>[];
    void addCat(String label) => entries.add(const PopupMenuDivider(height: 8));
    void addDevices(bool Function(DeviceViewport) filter) =>
      entries.addAll(PreviewService.devicePresets.entries
        .where((e) => filter(e.value))
        .map((e) => _devItem(e.key, e.value)));

    entries.add(const PopupMenuItem<String>(
        enabled: false,
        height: 32,
        child: Text('PHONES',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppTheme.textTertiary,
                letterSpacing: 1))));
    addDevices((v) => v.isPhone);
    addCat('TABLETS');
    entries.add(const PopupMenuItem<String>(
        enabled: false,
        height: 32,
        child: Text('TABLETS',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppTheme.textTertiary,
                letterSpacing: 1))));
    addDevices((v) => v.isTablet);
    addCat('DESKTOP');
    entries.add(const PopupMenuItem<String>(
        enabled: false,
        height: 32,
        child: Text('DESKTOP',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppTheme.textTertiary,
                letterSpacing: 1))));
    addDevices((v) => v.isDesktop);
    return entries;
  }

  PopupMenuItem<String> _devItem(String name, DeviceViewport vp) {
    final sel = name == _selectedDeviceName;
    return PopupMenuItem<String>(
        value: name,
        height: 40,
      child: Row(children: [
          Icon(_devIcon(vp),
              size: 16, color: sel ? AppTheme.primary : AppTheme.textSecondary),
        const SizedBox(width: 10),
          Expanded(
              child: Text(name,
                  style: TextStyle(
                      fontSize: 13,
          fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
          color: sel ? AppTheme.primary : AppTheme.textPrimary))),
        Text('${vp.width.toInt()}x${vp.height.toInt()}',
              style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.textTertiary,
            fontFamily: AppTheme.fontCode)),
          if (sel) ...[
            const SizedBox(width: 8),
            const Icon(Icons.check, size: 16, color: AppTheme.primary)
          ],
      ]));
  }

  // ── Body ─────────────────────────────────────────────────────────

  Widget _buildBody() {
    if (_isServerStarting) return _buildLoading();
    if (_serverError != null) return _buildError();
    if (_previewUrl == null) return _buildNoPreview();
    if (_isSplitView && widget.splitViewChild != null) return _buildSplit();
    return _buildPreviewContent();
  }

  Widget _buildPreviewContent() => WebViewPreview(
    key: ValueKey(_previewUrl),
    previewUrl: _previewUrl!,
    reloadStream: _reloadBroadcast,
    initialDevice: _selectedDevice,
  );

  Widget _buildSplit() => LayoutBuilder(
        builder: (ctx, c) => Row(
          children: [
            SizedBox(
              width: c.maxWidth * _splitRatio,
              child: widget.splitViewChild,
            ),
      GestureDetector(
        onHorizontalDragUpdate: (d) => _onSplitDragUpdate(d, c.maxWidth),
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeColumn,
                child: Container(
                  width: 8,
            color: AppTheme.divider.withOpacity(0.3),
                  child: Center(
                    child: Container(
                      width: 2,
                      height: 32,
              decoration: BoxDecoration(
                color: AppTheme.textTertiary.withOpacity(0.5),
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
                ),
              ),
            ),
      Expanded(child: _buildPreviewContent()),
          ],
        ),
  );

  // ── Loading State ────────────────────────────────────────────────

  Widget _buildLoading() => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(AppTheme.primary),
          backgroundColor: AppTheme.primary.withOpacity(0.1))),
      const SizedBox(height: 24),
      Text('Starting Preview Server...',
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(color: AppTheme.textPrimary)),
      const SizedBox(height: 8),
      Text('Serving: ${widget.projectPath}',
            style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textTertiary,
          fontFamily: AppTheme.fontCode)),
      const SizedBox(height: 24),
      _LoadingDots(),
    ]));

  // ── Error State ──────────────────────────────────────────────────

  Widget _buildError() => Center(
      child: Container(
    constraints: const BoxConstraints(maxWidth: 400),
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                    color: AppTheme.error.withOpacity(0.1),
          shape: BoxShape.circle),
                child: Icon(Icons.error_outline,
                    size: 48, color: AppTheme.error.withOpacity(0.7))),
      const SizedBox(height: 20),
      Text('Server Error',
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(color: AppTheme.error)),
      const SizedBox(height: 8),
            Text(_serverError!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 13, color: AppTheme.textSecondary)),
      const SizedBox(height: 24),
            ElevatedButton.icon(
                onPressed: _startServer,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry')),
      const SizedBox(height: 8),
            TextButton(
                onPressed: () => Navigator.of(context).pop(),
        child: const Text('Go Back')),
    ])));

  // ── No Preview State ─────────────────────────────────────────────

  Widget _buildNoPreview() => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.preview_outlined,
            size: 64, color: AppTheme.textTertiary.withOpacity(0.4)),
      const SizedBox(height: 16),
      Text('No Preview Available',
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(color: AppTheme.textSecondary)),
      const SizedBox(height: 8),
      Text('Open an HTML project to start previewing',
            style: TextStyle(
                fontSize: 13, color: AppTheme.textTertiary.withOpacity(0.7))),
      const SizedBox(height: 24),
        ElevatedButton.icon(
            onPressed: _startServer,
        icon: const Icon(Icons.play_arrow, size: 16),
        label: const Text('Start Preview')),
    ]));

  // ── Helpers ──────────────────────────────────────────────────────

  Widget _floatingBtn(IconData icon, String tip, VoidCallback fn) => Material(
      color: Colors.transparent,
      child: InkWell(
          onTap: fn,
          borderRadius: BorderRadius.circular(8),
          child: Container(
              padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppTheme.surface.withOpacity(0.8),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.border)),
          child: Icon(icon, size: 20, color: AppTheme.textPrimary))));

  IconData _devIcon(DeviceViewport vp) {
    if (vp.isPhone) return Icons.smartphone;
    if (vp.isTablet) return Icons.tablet_mac;
    return Icons.desktop_windows;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// App Bar Icon Button
// ═══════════════════════════════════════════════════════════════════════════

class _ABtn extends StatelessWidget {
  final IconData icon;
  final String tip;
  final VoidCallback? onPressed;
  final bool active;
  const _ABtn(
      {required this.icon,
      required this.tip,
      required this.onPressed,
      this.active = false});

  @override
  Widget build(BuildContext context) => Tooltip(
      message: tip,
      child: Material(
          color: Colors.transparent,
          child: InkWell(
              onTap: onPressed,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                  width: 40,
                  height: 40,
          margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: active
                      ? BoxDecoration(
            color: AppTheme.primary.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8))
                      : null,
          alignment: Alignment.center,
                  child: Icon(icon,
                      size: 20,
                      color: active
                          ? AppTheme.primary
                          : AppTheme.textSecondary)))));
}

// ═══════════════════════════════════════════════════════════════════════════
// Animated Loading Dots
// ═══════════════════════════════════════════════════════════════════════════

class _LoadingDots extends StatefulWidget {
  @override
  State<_LoadingDots> createState() => _LoadingDotsState();
}

class _LoadingDotsState extends State<_LoadingDots>
    with TickerProviderStateMixin {
  late final List<AnimationController> _ctrls;
  late final List<Animation<double>> _anims;

  @override
  void initState() {
    super.initState();
    _ctrls = List.generate(
        3,
        (i) => AnimationController(
      vsync: this, duration: const Duration(milliseconds: 400))
      ..addStatusListener((s) {
        if (s == AnimationStatus.completed) {
          Future.delayed(Duration(milliseconds: i * 150), () {
            if (mounted) _ctrls[i].reverse();
          });
        } else if (s == AnimationStatus.dismissed) {
          Future.delayed(Duration(milliseconds: i * 150), () {
            if (mounted) _ctrls[i].forward();
          });
        }
      }));
    _anims = _ctrls
        .map((c) => Tween<double>(begin: 0.3, end: 1.0).animate(c))
        .toList();
    for (var i = 0; i < _ctrls.length; i++) {
      Future.delayed(Duration(milliseconds: i * 150), () {
        if (mounted) _ctrls[i].forward();
      });
    }
  }

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
        children: List.generate(
            3,
            (i) => AnimatedBuilder(
      animation: _anims[i],
      builder: (ctx, ch) => Container(
                      width: 8,
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: AppTheme.primary.withOpacity(_anims[i].value),
          shape: BoxShape.circle),
    ))),
  );
}

// ═══════════════════════════════════════════════════════════════════════════
// Render Worker Settings Dialog
// ═══════════════════════════════════════════════════════════════════════════

class _RenderWorkerConfigDialog extends StatefulWidget {
  const _RenderWorkerConfigDialog({required this.initial});

  final MotiRenderWorkerConfig initial;

  @override
  State<_RenderWorkerConfigDialog> createState() =>
      _RenderWorkerConfigDialogState();
}

class _RenderWorkerConfigDialogState extends State<_RenderWorkerConfigDialog> {
  late final TextEditingController _endpoint =
      TextEditingController(text: widget.initial.endpointUrl);
  late final TextEditingController _token =
      TextEditingController(text: widget.initial.authToken);
  late String _quality = widget.initial.quality;
  late int _fps = widget.initial.fps;
  late bool _useSshTunnel = widget.initial.useSshTunnel;
  bool _obscureToken = true;
  bool _testing = false;
  String? _testResult;
  bool _testOk = false;

  MotiRenderWorkerConfig get _draft => MotiRenderWorkerConfig(
        endpointUrl: _endpoint.text.trim(),
        authToken: _token.text.trim(),
        useSshTunnel: _useSshTunnel,
        fps: _fps,
        quality: _quality,
      );

  @override
  void dispose() {
    _endpoint.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _testConnection() async {
    final draft = _draft;
    if (!draft.hasValidEndpoint) {
      setState(() {
        _testOk = false;
        _testResult = 'Enter a full http:// or https:// worker address.';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testResult = null;
    });
    final health = await draft.toProvider().checkHealth();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testOk = health.ok;
      _testResult = health.ok
          ? 'Connected · ${health.availableRenderSlots}/'
              '${health.renderConcurrency} render slots free'
          : (health.error ?? 'Worker is not ready.');
    });
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 6),
        child: Text(text,
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.textSecondary)),
      );

  Widget _choices<T>(List<T> values, T selected, ValueChanged<T> onSelected,
          String Function(T) label) =>
      Wrap(
        spacing: 8,
        children: [
          for (final value in values)
            ChoiceChip(
              label: Text(label(value)),
              selected: value == selected,
              onSelected: (_) => setState(() => onSelected(value)),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Render Worker'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'MP4 and PPTX exports are rendered on your Mac. Keep the '
                'worker running and connect this phone to it.',
                style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
              ),
              _label('Worker address'),
              TextField(
                controller: _endpoint,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  hintText: MotiRenderWorkerConfig.defaultEndpointUrl,
                ),
              ),
              _label('Access token (optional)'),
              TextField(
                controller: _token,
                obscureText: _obscureToken,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: 'Bearer token',
                  suffixIcon: IconButton(
                    tooltip: _obscureToken ? 'Show token' : 'Hide token',
                    icon: Icon(_obscureToken
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () =>
                        setState(() => _obscureToken = !_obscureToken),
                  ),
                ),
              ),
              _label('Quality'),
              _choices<String>(MotiRenderWorkerConfig.qualityOptions, _quality,
                  (v) => _quality = v, (v) => v[0].toUpperCase() + v.substring(1)),
              _label('Frame rate'),
              _choices<int>(MotiRenderWorkerConfig.fpsOptions, _fps,
                  (v) => _fps = v, (v) => '$v fps'),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _useSshTunnel,
                onChanged: (v) => setState(() => _useSshTunnel = v),
                title: const Text('Connect through SSH tunnel',
                    style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  'Forward the Mac worker to 127.0.0.1:8790 on this phone '
                  '(e.g. adb reverse tcp:8790 tcp:8790 or ssh -R). Loopback '
                  'is allowed by Android network security.',
                  style: TextStyle(fontSize: 12),
                ),
              ),
              const SizedBox(height: 8),
              Row(children: [
                OutlinedButton.icon(
                  onPressed: _testing ? null : _testConnection,
                  icon: _testing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi_tethering, size: 16),
                  label: const Text('Test Connection'),
                ),
              ]),
              if (_testResult != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _testResult!,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: _testOk ? AppTheme.success : AppTheme.warning),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            _endpoint.text = MotiRenderWorkerConfig.defaultEndpointUrl;
            _token.clear();
            _quality = 'looks';
            _fps = 30;
            _useSshTunnel = true;
            _testResult = null;
          }),
          child: const Text('Reset'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final draft = _draft;
            if (!draft.hasValidEndpoint) {
              setState(() {
                _testOk = false;
                _testResult = 'Enter a full http:// or https:// worker address.';
              });
              return;
            }
            Navigator.of(context).pop(draft);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
