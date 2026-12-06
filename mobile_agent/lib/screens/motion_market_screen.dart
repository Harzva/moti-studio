import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/moti_market_service.dart';
import 'motion_video_studio_screen.dart';

class _MarketPalette {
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

/// Mobile Motion Market browsing WeMediaBot's 1,274 HTML Motion Templates and
/// 1,993 SFX items with graceful offline fallback and one-tap remake/cloning.
class MotionMarketScreen extends StatefulWidget {
  const MotionMarketScreen({
    super.key,
    this.workspacePath,
    this.initialTab = 0,
    this.marketService,
    this.onUseTemplate,
  });

  final String? workspacePath;
  final int initialTab;
  final MotiMarketService? marketService;
  final ValueChanged<MotiHtmlTemplateItem>? onUseTemplate;

  @override
  State<MotionMarketScreen> createState() => _MotionMarketScreenState();
}

class _MotionMarketScreenState extends State<MotionMarketScreen>
    with SingleTickerProviderStateMixin {
  static const List<String> _htmlCategories = [
    '',
    'block',
    'component',
    'full-template',
    'card',
    '3d-webgl',
  ];

  static const List<String> _sfxCategories = [
    '',
    'click',
    'whoosh',
    'pop',
    'impact',
    'notification',
    'typing',
    'ambient',
  ];

  late final MotiMarketService _service;
  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  bool _commercialOnly = true;
  String _htmlCategory = '';
  String _sfxCategory = '';

  bool _loadingHtml = true;
  bool _loadingSfx = true;
  bool _syncing = false;
  MotiSyncStatus? _syncStatus;

  List<MotiHtmlTemplateItem> _htmlItems = const [];
  MotiMarketSummary _htmlSummary = const MotiMarketSummary();
  int _htmlTotal = 0;
  int _htmlPage = 1;
  bool _htmlOffline = false;

  List<MotiSfxItem> _sfxItems = const [];
  MotiMarketSummary _sfxSummary = const MotiMarketSummary();
  int _sfxTotal = 0;
  int _sfxPage = 1;
  bool _sfxOffline = false;

  final Map<String, MotiSfxItem> _sfxCart = {};

  @override
  void initState() {
    super.initState();
    _service = widget.marketService ?? MotiMarketService();
    final safeTab = widget.initialTab.clamp(0, 1);
    _tabController = TabController(length: 2, vsync: this, initialIndex: safeTab)
      ..addListener(() {
        if (!_tabController.indexIsChanging && mounted) setState(() {});
      });
    unawaited(_initLoad());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _tabController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _initLoad() async {
    if (widget.marketService == null) {
      await _service.loadBaseUrl();
    }
    await Future.wait([
      _loadHtmlTemplates(reset: true),
      _loadSfxLibrary(reset: true),
      _loadSyncStatus(),
    ]);
  }

  Future<void> _loadHtmlTemplates({bool reset = false}) async {
    final nextPage = reset ? 1 : _htmlPage + 1;
    if (mounted) setState(() => _loadingHtml = true);
    final page = await _service.fetchHtmlTemplates(
      query: _searchCtrl.text.trim(),
      category: _htmlCategory,
      commercialOnly: _commercialOnly,
      page: nextPage,
      limit: 24,
    );
    if (!mounted) return;
    setState(() {
      _htmlItems = reset ? page.items : [..._htmlItems, ...page.items];
      _htmlSummary = page.summary;
      _htmlTotal = page.total;
      _htmlPage = page.page;
      _htmlOffline = page.offlineFallback;
      _loadingHtml = false;
    });
  }

  Future<void> _loadSfxLibrary({bool reset = false}) async {
    final nextPage = reset ? 1 : _sfxPage + 1;
    if (mounted) setState(() => _loadingSfx = true);
    final page = await _service.fetchSfxLibrary(
      query: _searchCtrl.text.trim(),
      category: _sfxCategory,
      commercialOnly: _commercialOnly,
      page: nextPage,
      limit: 24,
    );
    if (!mounted) return;
    setState(() {
      _sfxItems = reset ? page.items : [..._sfxItems, ...page.items];
      _sfxSummary = page.summary;
      _sfxTotal = page.total;
      _sfxPage = page.page;
      _sfxOffline = page.offlineFallback;
      _loadingSfx = false;
    });
  }

  Future<void> _loadSyncStatus() async {
    final status = await _service.fetchSyncStatus();
    if (!mounted) return;
    setState(() => _syncStatus = status);
  }

  Future<void> _triggerSync() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    final status = await _service.triggerSync();
    if (!mounted) return;
    setState(() {
      _syncStatus = status;
      _syncing = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          status.offlineFallback
              ? 'Market server offline (${_service.baseUrl})'
              : 'Synced ${status.totalRepos} repos (${status.updatedRepoCount} updated)',
        ),
      ),
    );
    unawaited(_loadHtmlTemplates(reset: true));
    unawaited(_loadSfxLibrary(reset: true));
  }

  void _onSearchChanged(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      if (_tabController.index == 0) {
        unawaited(_loadHtmlTemplates(reset: true));
      } else {
        unawaited(_loadSfxLibrary(reset: true));
      }
    });
  }

  Future<void> _openUrlConfigDialog() async {
    final ctrl = TextEditingController(text: _service.baseUrl);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _MarketPalette.surface,
        title: const Text('Motion Market URL',
            style: TextStyle(color: _MarketPalette.textPrimary)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              style: const TextStyle(color: _MarketPalette.textPrimary),
              decoration: const InputDecoration(
                labelText: 'WeMediaBot Base URL',
                hintText: 'http://127.0.0.1:3847',
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Android USB (adb reverse) / Simulator: http://127.0.0.1:3847\n'
              'iPhone LAN example: http://192.168.31.212:3847',
              style: TextStyle(
                fontSize: 11.5,
                color: _MarketPalette.textSecondary,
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
            style: FilledButton.styleFrom(backgroundColor: _MarketPalette.violet),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save & Reload'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated == null || !mounted) return;
    await _service.saveBaseUrl(updated);
    unawaited(_loadHtmlTemplates(reset: true));
    unawaited(_loadSfxLibrary(reset: true));
    unawaited(_loadSyncStatus());
  }

  Future<MotiHtmlTemplateItem> _resolveFullTemplate(
    MotiHtmlTemplateItem item,
  ) async {
    try {
      return await _service.fetchHtmlTemplateDetail(item.id);
    } catch (_) {
      return item;
    }
  }

  Future<void> _remakeInVideoStudio(MotiHtmlTemplateItem item) async {
    final detail = await _resolveFullTemplate(item);
    widget.onUseTemplate?.call(detail);
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => MotionVideoStudioScreen(
          workspacePath: widget.workspacePath,
          initialTemplateHtml: detail.effectiveHtml,
          initialTemplateTitle: detail.title,
          initialPrompt: 'Remake "${detail.title}" with fresh copy and crisp obsidian-violet styling.',
          initialSfxItems: _sfxCart.values.toList(growable: false),
        ),
      ),
    );
  }

  Future<void> _cloneTemplate(MotiHtmlTemplateItem item) async {
    try {
      final detail = await _resolveFullTemplate(item);
      Directory targetDir;
      final ws = widget.workspacePath?.trim();
      if (ws != null && ws.isNotEmpty) {
        targetDir = Directory(ws);
      } else {
        final docs = await getApplicationDocumentsDirectory();
        final safeId = item.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
        targetDir = Directory(p.join(docs.path, 'moti_templates', safeId));
      }
      final writtenPath = await _service.cloneTemplateToWorkspace(
        detail,
        targetDir,
        selectedSfx: _sfxCart.values.toList(growable: false),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cloned template to $writtenPath')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Clone failed: $error')),
      );
    }
  }

  Future<void> _openLiveWebViewSheet(String title, String url) async {
    WebViewController? ctrl;
    try {
      ctrl = WebViewController();
      await ctrl.setJavaScriptMode(JavaScriptMode.unrestricted);
      await ctrl.setBackgroundColor(_MarketPalette.bg);
      await ctrl.loadRequest(Uri.parse(url));
    } catch (_) {
      ctrl = null;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _MarketPalette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.72,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _MarketPalette.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Open externally',
                    icon: const Icon(Icons.open_in_new,
                        size: 18, color: _MarketPalette.iceBlue),
                    onPressed: () => unawaited(
                      launchUrl(Uri.parse(url),
                          mode: LaunchMode.externalApplication),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close,
                        color: _MarketPalette.textSecondary),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ctrl != null
                  ? WebViewWidget(controller: ctrl)
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          'Preview URL:\n$url',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: _MarketPalette.textSecondary),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSfxPreviewSheet(MotiSfxItem item) async {
    final audioUrl = _service.resolveUrl(item.audioUrl);
    WebViewController? ctrl;
    if (audioUrl.isNotEmpty) {
      final safeSrc = const HtmlEscape().convert(audioUrl);
      final playerHtml = '<!doctype html><html><body style="margin:0;background:#0F0F1F;'
          'display:flex;align-items:center;justify-content:center;height:100vh;">'
          '<audio controls autoplay src="$safeSrc" style="width:92%;"></audio>'
          '</body></html>';
      try {
        ctrl = WebViewController();
        await ctrl.setJavaScriptMode(JavaScriptMode.unrestricted);
        await ctrl.setBackgroundColor(_MarketPalette.bg);
        await ctrl.loadHtmlString(playerHtml);
      } catch (_) {
        ctrl = null;
      }
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _MarketPalette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              item.title,
              style: const TextStyle(
                color: _MarketPalette.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${item.category} • ${item.format.toUpperCase()} • ${item.license}',
              style: const TextStyle(
                color: _MarketPalette.textSecondary,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 12),
            if (ctrl != null)
              SizedBox(height: 68, child: WebViewWidget(controller: ctrl))
            else if (audioUrl.isNotEmpty)
              Text(audioUrl,
                  style: const TextStyle(
                      color: _MarketPalette.iceBlue, fontSize: 11.5))
            else
              const Text(
                'Built-in worker SFX alias (mixed automatically on Mac Worker).',
                style: TextStyle(color: _MarketPalette.textSecondary, fontSize: 12),
              ),
            const SizedBox(height: 10),
            Text(
              'cueJson: ${jsonEncode(item.cueJson.toJson())}',
              style: const TextStyle(
                color: _MarketPalette.textMuted,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openTemplateDetailSheet(MotiHtmlTemplateItem item) async {
    final previewUrl = _service.resolveUrl(item.previewUrl);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _MarketPalette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    item.title,
                    style: const TextStyle(
                      color: _MarketPalette.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close,
                      color: _MarketPalette.textSecondary),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _metaBadge(
                  item.commercialSafe ? item.license : '${item.license} (Ref)',
                  item.commercialSafe
                      ? _MarketPalette.iceBlue
                      : _MarketPalette.coral,
                ),
                _metaBadge(item.engineContract, _MarketPalette.violet),
                _metaBadge(item.category, _MarketPalette.gold),
                if (item.aspect.isNotEmpty)
                  _metaBadge(item.aspect, _MarketPalette.textSecondary),
              ],
            ),
            if (item.repoName.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                item.repoName,
                style: const TextStyle(
                  color: _MarketPalette.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
            if (item.description.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                item.description,
                style: const TextStyle(
                  color: _MarketPalette.textPrimary,
                  fontSize: 13,
                ),
              ),
            ],
            if (item.tags.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: item.tags
                    .take(8)
                    .map((tag) => Chip(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: _MarketPalette.card,
                          side: BorderSide.none,
                          label: Text('#$tag',
                              style: const TextStyle(
                                  fontSize: 11,
                                  color: _MarketPalette.textSecondary)),
                        ))
                    .toList(),
              ),
            ],
            if (previewUrl.isNotEmpty) ...[
              const SizedBox(height: 10),
              InkWell(
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_openLiveWebViewSheet(item.title, previewUrl));
                },
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _MarketPalette.card,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _MarketPalette.iceBlue.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.play_circle_fill_rounded,
                          color: _MarketPalette.iceBlue, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          previewUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _MarketPalette.iceBlue,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      const Text(
                        'Preview',
                        style: TextStyle(
                          color: _MarketPalette.iceBlue,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _MarketPalette.violet,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  unawaited(_remakeInVideoStudio(item));
                },
                icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                label: const Text('Remake in Video Studio',
                    style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _MarketPalette.iceBlue,
                  side: const BorderSide(color: _MarketPalette.iceBlue),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  unawaited(_cloneTemplate(item));
                },
                icon: const Icon(Icons.download_rounded, size: 17),
                label: const Text('Clone to Workspace'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaBadge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  String _formatCount(int n) {
    final s = n.toString();
    if (s.length <= 3) return s;
    return '${s.substring(0, s.length - 3)},${s.substring(s.length - 3)}';
  }

  @override
  Widget build(BuildContext context) {
    final htmlCount = _htmlSummary.total > 0 ? _htmlSummary.total : _htmlTotal;
    final sfxCount = _sfxSummary.total > 0 ? _sfxSummary.total : _sfxTotal;
    final htmlTabLabel = htmlCount > 0
        ? 'HTML Templates (${_formatCount(htmlCount)})'
        : 'HTML Templates';
    final sfxTabLabel =
        sfxCount > 0 ? 'SFX Studio (${_formatCount(sfxCount)})' : 'SFX Studio';
    final isOffline = _tabController.index == 0 ? _htmlOffline : _sfxOffline;

    return Scaffold(
      backgroundColor: _MarketPalette.bg,
      appBar: AppBar(
        backgroundColor: _MarketPalette.surface,
        foregroundColor: _MarketPalette.textPrimary,
        elevation: 0,
        title: const Text(
          'Motion Market',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            tooltip: 'Market Server URL',
            icon: const Icon(Icons.dns_outlined, size: 20),
            onPressed: _openUrlConfigDialog,
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: _MarketPalette.iceBlue,
                backgroundColor: _MarketPalette.card,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(
                    color: _MarketPalette.iceBlue.withValues(alpha: 0.45),
                  ),
                ),
              ),
              onPressed: _syncing ? null : _triggerSync,
              icon: _syncing
                  ? const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _MarketPalette.iceBlue,
                      ),
                    )
                  : const Icon(Icons.sync_rounded, size: 15),
              label: const Text('Check Updates',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: _MarketPalette.iceBlue,
          labelColor: _MarketPalette.iceBlue,
          unselectedLabelColor: _MarketPalette.textSecondary,
          labelStyle:
              const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
          tabs: [
            Tab(text: htmlTabLabel),
            Tab(text: sfxTabLabel),
          ],
        ),
      ),
      body: Column(
        children: [
          _buildSyncAndFilterBar(isOffline: isOffline),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildHtmlTab(),
                _buildSfxTab(),
              ],
            ),
          ),
          if (_sfxCart.isNotEmpty) _buildSfxCartBar(),
        ],
      ),
    );
  }

  Widget _buildSyncAndFilterBar({required bool isOffline}) {
    final isHtmlTab = _tabController.index == 0;
    final categories = isHtmlTab ? _htmlCategories : _sfxCategories;
    final selectedCat = isHtmlTab ? _htmlCategory : _sfxCategory;
    final status = _syncStatus;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: const BoxDecoration(
        color: _MarketPalette.surface,
        border: Border(bottom: BorderSide(color: _MarketPalette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) {
                    if (isHtmlTab) {
                      unawaited(_loadHtmlTemplates(reset: true));
                    } else {
                      unawaited(_loadSfxLibrary(reset: true));
                    }
                  },
                  style: const TextStyle(
                    color: _MarketPalette.textPrimary,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: _MarketPalette.input,
                    hintText: isHtmlTab
                        ? 'Search HTML templates, repos, tags...'
                        : 'Search SFX clicks, whooshes, packs...',
                    hintStyle: const TextStyle(
                      color: _MarketPalette.textMuted,
                      fontSize: 12.5,
                    ),
                    prefixIcon: const Icon(Icons.search_rounded,
                        size: 18, color: _MarketPalette.textSecondary),
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear,
                                size: 16, color: _MarketPalette.textSecondary),
                            onPressed: () {
                              _searchCtrl.clear();
                              if (isHtmlTab) {
                                unawaited(_loadHtmlTemplates(reset: true));
                              } else {
                                unawaited(_loadSfxLibrary(reset: true));
                              }
                            },
                          )
                        : null,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: _MarketPalette.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: _MarketPalette.border),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilterChip(
                visualDensity: VisualDensity.compact,
                selected: _commercialOnly,
                onSelected: (value) {
                  setState(() => _commercialOnly = value);
                  unawaited(_loadHtmlTemplates(reset: true));
                  unawaited(_loadSfxLibrary(reset: true));
                },
                selectedColor: _MarketPalette.iceBlue.withValues(alpha: 0.2),
                backgroundColor: _MarketPalette.card,
                checkmarkColor: _MarketPalette.iceBlue,
                label: const Text('Commercial-safe only'),
                labelStyle: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: _commercialOnly
                      ? _MarketPalette.iceBlue
                      : _MarketPalette.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isOffline
                      ? 'Offline starter fallback'
                      : (status != null && status.ok
                          ? 'GitHub Sync: ${status.totalRepos} repos'
                          : _service.baseUrl),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 11,
                    color: isOffline
                        ? _MarketPalette.gold
                        : _MarketPalette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: categories.map((cat) {
                final label = cat.isEmpty ? 'All' : cat;
                final selected = selectedCat == cat;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(label),
                    selected: selected,
                    onSelected: (_) {
                      setState(() {
                        if (isHtmlTab) {
                          _htmlCategory = cat;
                        } else {
                          _sfxCategory = cat;
                        }
                      });
                      if (isHtmlTab) {
                        unawaited(_loadHtmlTemplates(reset: true));
                      } else {
                        unawaited(_loadSfxLibrary(reset: true));
                      }
                    },
                    selectedColor: _MarketPalette.violet,
                    backgroundColor: _MarketPalette.card,
                    labelStyle: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? Colors.white
                          : _MarketPalette.textSecondary,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHtmlTab() {
    if (_loadingHtml && _htmlItems.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: _MarketPalette.iceBlue),
      );
    }
    if (_htmlItems.isEmpty) {
      return const Center(
        child: Text(
          'No matching HTML motion templates',
          style: TextStyle(color: _MarketPalette.textSecondary),
        ),
      );
    }
    final hasMore = _htmlItems.length < _htmlTotal && !_htmlOffline;
    return RefreshIndicator(
      color: _MarketPalette.iceBlue,
      onRefresh: () => _loadHtmlTemplates(reset: true),
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _htmlItems.length + (hasMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (ctx, index) {
          if (index == _htmlItems.length) {
            return OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: _MarketPalette.iceBlue,
                side: const BorderSide(color: _MarketPalette.border),
              ),
              onPressed: _loadingHtml ? null : () => _loadHtmlTemplates(),
              child: Text(_loadingHtml ? 'Loading...' : 'Load More Templates'),
            );
          }
          return _buildHtmlCard(_htmlItems[index]);
        },
      ),
    );
  }

  Widget _buildHtmlCard(MotiHtmlTemplateItem item) {
    final thumbUrl = _service.resolveUrl(item.thumbUrl);
    return InkWell(
      onTap: () => _openTemplateDetailSheet(item),
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: _MarketPalette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _MarketPalette.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: 82,
                height: 62,
                color: _MarketPalette.card,
                child: thumbUrl.isNotEmpty
                    ? Image.network(
                        thumbUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.auto_awesome_mosaic_rounded,
                          color: _MarketPalette.violet,
                        ),
                      )
                    : const Icon(
                        Icons.auto_awesome_mosaic_rounded,
                        color: _MarketPalette.violet,
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _MarketPalette.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.repoName.isNotEmpty ? item.repoName : item.category,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _MarketPalette.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      _metaBadge(
                        item.license,
                        item.commercialSafe
                            ? _MarketPalette.iceBlue
                            : _MarketPalette.coral,
                      ),
                      _metaBadge(item.engineContract, _MarketPalette.violet),
                      _metaBadge(item.category, _MarketPalette.gold),
                    ],
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              color: _MarketPalette.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSfxTab() {
    if (_loadingSfx && _sfxItems.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: _MarketPalette.iceBlue),
      );
    }
    if (_sfxItems.isEmpty) {
      return const Center(
        child: Text(
          'No matching SFX items',
          style: TextStyle(color: _MarketPalette.textSecondary),
        ),
      );
    }
    final hasMore = _sfxItems.length < _sfxTotal && !_sfxOffline;
    return RefreshIndicator(
      color: _MarketPalette.iceBlue,
      onRefresh: () => _loadSfxLibrary(reset: true),
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: _sfxItems.length + (hasMore ? 1 : 0),
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (ctx, index) {
          if (index == _sfxItems.length) {
            return OutlinedButton(
              style: OutlinedButton.styleFrom(
                foregroundColor: _MarketPalette.iceBlue,
                side: const BorderSide(color: _MarketPalette.border),
              ),
              onPressed: _loadingSfx ? null : () => _loadSfxLibrary(),
              child: Text(_loadingSfx ? 'Loading...' : 'Load More SFX'),
            );
          }
          return _buildSfxCard(_sfxItems[index]);
        },
      ),
    );
  }

  Widget _buildSfxCard(MotiSfxItem item) {
    final inCart = _sfxCart.containsKey(item.id);
    final sizeLabel = item.sizeBytes > 0
        ? '${(item.sizeBytes / 1024).toStringAsFixed(1)} KB'
        : 'Preset';
    return InkWell(
      onTap: () {
        setState(() {
          if (inCart) {
            _sfxCart.remove(item.id);
          } else {
            _sfxCart[item.id] = item;
          }
        });
      },
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: inCart
              ? _MarketPalette.violet.withValues(alpha: 0.16)
              : _MarketPalette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: inCart ? _MarketPalette.iceBlue : _MarketPalette.border,
          ),
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Preview Audio',
              onPressed: () => _openSfxPreviewSheet(item),
              icon: const Icon(
                Icons.graphic_eq_rounded,
                color: _MarketPalette.iceBlue,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _MarketPalette.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${item.repoName} • ${item.format.toUpperCase()} • $sizeLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _MarketPalette.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 5,
                    runSpacing: 4,
                    children: [
                      _metaBadge(item.category, _MarketPalette.gold),
                      _metaBadge(
                        item.license,
                        item.commercialSafe
                            ? _MarketPalette.iceBlue
                            : _MarketPalette.coral,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Icon(
              inCart ? Icons.check_circle_rounded : Icons.add_circle_outline,
              color:
                  inCart ? _MarketPalette.iceBlue : _MarketPalette.textSecondary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSfxCartBar() => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: const BoxDecoration(
          color: _MarketPalette.surface,
          border: Border(top: BorderSide(color: _MarketPalette.border)),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.queue_music_rounded,
                    size: 18, color: _MarketPalette.iceBlue),
                const SizedBox(width: 6),
                Text(
                  '${_sfxCart.length} SFX cue(s) attached',
                  style: const TextStyle(
                    color: _MarketPalette.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 34),
                  ),
                  onPressed: () => setState(_sfxCart.clear),
                  child: const Text('Clear',
                      style: TextStyle(color: _MarketPalette.textSecondary)),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: _MarketPalette.violet,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(0, 34),
                  ),
                  onPressed: () {
                    Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MotionVideoStudioScreen(
                          workspacePath: widget.workspacePath,
                          initialSfxItems:
                              _sfxCart.values.toList(growable: false),
                        ),
                      ),
                    );
                  },
                  child: const Text('Use in Studio'),
                ),
              ],
            ),
          ],
        ),
      );
}
