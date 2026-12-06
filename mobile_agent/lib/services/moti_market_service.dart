import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'html_render_provider.dart';
import 'moti_template_service.dart';

/// Lightweight HTTP response model so [MotiMarketService] stays testable.
@immutable
class MotiHttpResponse {
  const MotiHttpResponse({
    required this.statusCode,
    required this.body,
  });

  final int statusCode;
  final String body;
}

typedef MotiHttpFetcher = Future<MotiHttpResponse> Function(
  Uri uri, {
  String method,
  Map<String, String>? headers,
  String? body,
  Duration timeout,
});

/// Extends [HtmlRenderRequest] with optional SFX cues / auto-SFX flags
/// forwarded to Mac's `moti_hyperframes_worker.py` without modifying
/// `html_render_provider.dart`.
class MotiStudioRenderRequest extends HtmlRenderRequest {
  const MotiStudioRenderRequest({
    required super.sourceUrl,
    required super.viewportWidth,
    required super.viewportHeight,
    super.deviceScaleFactor = 1.0,
    super.format = HtmlRenderFormat.mp4,
    super.timeout = const Duration(minutes: 5),
    super.suggestedName,
    super.inlineHtml,
    super.sourcePath,
    super.projectFiles,
    super.contentDigest,
    super.fps,
    super.quality,
    super.composition,
    super.verify = true,
    this.sfxEvents,
    this.autoSfx = false,
  });

  final List<Map<String, dynamic>>? sfxEvents;
  final bool autoSfx;

  @override
  Map<String, Object?> toPlatformArguments() {
    final args = super.toPlatformArguments();
    if (autoSfx) args['autoSfx'] = true;
    if (sfxEvents != null && sfxEvents!.isNotEmpty) {
      args['sfxEvents'] = sfxEvents;
    }
    return args;
  }
}

Map<String, int> _parseIntMap(Object? raw) {
  if (raw is! Map) return const {};
  return {
    for (final entry in raw.entries)
      entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
  };
}

List<String> _parseStringList(Object? raw) {
  if (raw is! List) return const [];
  return raw
      .map((item) => item?.toString().trim() ?? '')
      .where((item) => item.isNotEmpty)
      .toList(growable: false);
}

/// Summary statistics for HTML templates or SFX library responses.
@immutable
class MotiMarketSummary {
  const MotiMarketSummary({
    this.total = 0,
    this.commercialSafe = 0,
    this.referenceOnly = 0,
    this.repoCount = 0,
    this.byRepo = const {},
    this.byCategory = const {},
    this.byEngine = const {},
    this.byFormat = const {},
    this.byLicense = const {},
  });

  final int total;
  final int commercialSafe;
  final int referenceOnly;
  final int repoCount;
  final Map<String, int> byRepo;
  final Map<String, int> byCategory;
  final Map<String, int> byEngine;
  final Map<String, int> byFormat;
  final Map<String, int> byLicense;

  factory MotiMarketSummary.fromJson(Map<String, dynamic> json) {
    return MotiMarketSummary(
      total: (json['total'] as num?)?.toInt() ?? 0,
      commercialSafe: (json['commercialSafe'] as num?)?.toInt() ?? 0,
      referenceOnly: (json['referenceOnly'] as num?)?.toInt() ?? 0,
      repoCount: (json['repoCount'] as num?)?.toInt() ?? 0,
      byRepo: _parseIntMap(json['byRepo']),
      byCategory: _parseIntMap(json['byCategory']),
      byEngine: _parseIntMap(json['byEngine']),
      byFormat: _parseIntMap(json['byFormat']),
      byLicense: _parseIntMap(json['byLicense']),
    );
  }
}

/// One HTML motion template from WeMediaBot or Moti's offline starter bundle.
@immutable
class MotiHtmlTemplateItem {
  const MotiHtmlTemplateItem({
    required this.id,
    required this.title,
    this.repoId = '',
    this.repoName = '',
    this.repoUrl = '',
    this.license = 'Apache-2.0',
    this.commercialSafe = true,
    this.category = 'full-template',
    this.styleGroup = '',
    this.engineContract = 'hyperframes',
    this.aspect = '16:9',
    this.tags = const [],
    this.description = '',
    this.agentPrompt = '',
    this.previewUrl = '',
    this.thumbUrl = '',
    this.htmlSnippet,
    this.fullHtml,
    this.isOfflineStarter = false,
    this.starterAssetId,
  });

  final String id;
  final String title;
  final String repoId;
  final String repoName;
  final String repoUrl;
  final String license;
  final bool commercialSafe;
  final String category;
  final String styleGroup;
  final String engineContract;
  final String aspect;
  final List<String> tags;
  final String description;
  final String agentPrompt;
  final String previewUrl;
  final String thumbUrl;
  final String? htmlSnippet;
  final String? fullHtml;
  final bool isOfflineStarter;
  final String? starterAssetId;

  String get effectiveHtml =>
      (fullHtml != null && fullHtml!.trim().isNotEmpty)
          ? fullHtml!
          : (htmlSnippet ?? '');

  MotiHtmlTemplateItem copyWith({
    String? htmlSnippet,
    String? fullHtml,
  }) =>
      MotiHtmlTemplateItem(
        id: id,
        title: title,
        repoId: repoId,
        repoName: repoName,
        repoUrl: repoUrl,
        license: license,
        commercialSafe: commercialSafe,
        category: category,
        styleGroup: styleGroup,
        engineContract: engineContract,
        aspect: aspect,
        tags: tags,
        description: description,
        agentPrompt: agentPrompt,
        previewUrl: previewUrl,
        thumbUrl: thumbUrl,
        htmlSnippet: htmlSnippet ?? this.htmlSnippet,
        fullHtml: fullHtml ?? this.fullHtml,
        isOfflineStarter: isOfflineStarter,
        starterAssetId: starterAssetId,
      );

  factory MotiHtmlTemplateItem.fromJson(Map<String, dynamic> json) {
    return MotiHtmlTemplateItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? 'Untitled Motion',
      repoId: json['repoId']?.toString() ?? '',
      repoName: json['repoName']?.toString() ?? '',
      repoUrl: json['repoUrl']?.toString() ?? '',
      license: json['license']?.toString() ?? 'UNKNOWN',
      commercialSafe: json['commercialSafe'] == true,
      category: json['category']?.toString() ?? 'block',
      styleGroup: json['styleGroup']?.toString() ?? '',
      engineContract: json['engineContract']?.toString() ?? 'hyperframes',
      aspect: json['aspect']?.toString() ?? '16:9',
      tags: _parseStringList(json['tags']),
      description: json['description']?.toString() ?? '',
      agentPrompt: json['agentPrompt']?.toString() ?? '',
      previewUrl: json['previewUrl']?.toString() ?? '',
      thumbUrl: json['thumbUrl']?.toString() ?? '',
      htmlSnippet: json['htmlSnippet']?.toString(),
      fullHtml: json['fullHtml']?.toString(),
    );
  }
}

/// Structured SFX cue payload bridging WeMediaBot SFX Studio to ffmpeg/worker.
@immutable
class MotiSfxCue {
  const MotiSfxCue({
    this.time = 0.0,
    this.sample = '',
    this.file = '',
    this.level = 0.55,
    this.duckGroup = 'ui',
  });

  final double time;
  final String sample;
  final String file;
  final double level;
  final String duckGroup;

  factory MotiSfxCue.fromJson(Map<String, dynamic> json) {
    return MotiSfxCue(
      time: (json['time'] as num?)?.toDouble() ?? 0.0,
      sample: json['sample']?.toString() ?? '',
      file: json['file']?.toString() ?? '',
      level: ((json['level'] as num?)?.toDouble() ?? 0.55).clamp(0.05, 1.0),
      duckGroup: json['duckGroup']?.toString() ?? 'ui',
    );
  }

  Map<String, dynamic> toJson({double? timeOverride}) => {
        'time': timeOverride ?? time,
        'sample': sample,
        'file': file,
        'level': level,
        'duckGroup': duckGroup,
      };

  Map<String, dynamic> toWorkerSfxEvent({double? timeOverride}) => {
        'time': timeOverride ?? time,
        'sample': sample.isNotEmpty ? sample : file,
        'level': level.clamp(0.05, 1.0),
      };
}

/// One sound effect item from WeMediaBot SFX Studio or offline presets.
@immutable
class MotiSfxItem {
  const MotiSfxItem({
    required this.id,
    required this.title,
    this.repoId = '',
    this.repoName = '',
    this.repoUrl = '',
    this.license = 'CC0-1.0',
    this.commercialSafe = true,
    this.category = 'click',
    this.pack = '',
    this.format = 'mp3',
    this.sizeBytes = 0,
    this.tags = const [],
    this.cueJson = const MotiSfxCue(),
    this.agentPrompt = '',
    this.audioUrl = '',
    this.isOfflinePreset = false,
  });

  final String id;
  final String title;
  final String repoId;
  final String repoName;
  final String repoUrl;
  final String license;
  final bool commercialSafe;
  final String category;
  final String pack;
  final String format;
  final int sizeBytes;
  final List<String> tags;
  final MotiSfxCue cueJson;
  final String agentPrompt;
  final String audioUrl;
  final bool isOfflinePreset;

  factory MotiSfxItem.fromJson(Map<String, dynamic> json) {
    final rawCue = json['cueJson'];
    return MotiSfxItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? 'Untitled SFX',
      repoId: json['repoId']?.toString() ?? '',
      repoName: json['repoName']?.toString() ?? '',
      repoUrl: json['repoUrl']?.toString() ?? '',
      license: json['license']?.toString() ?? 'UNKNOWN',
      commercialSafe: json['commercialSafe'] == true,
      category: json['category']?.toString() ?? 'ui-misc',
      pack: json['pack']?.toString() ?? '',
      format: json['format']?.toString() ?? 'mp3',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      tags: _parseStringList(json['tags']),
      cueJson: rawCue is Map
          ? MotiSfxCue.fromJson(Map<String, dynamic>.from(rawCue))
          : MotiSfxCue(sample: json['id']?.toString() ?? ''),
      agentPrompt: json['agentPrompt']?.toString() ?? '',
      audioUrl: json['audioUrl']?.toString() ?? '',
    );
  }
}

/// Sync status returned by `/api/studio/html-templates/sync-status`.
@immutable
class MotiSyncStatus {
  const MotiSyncStatus({
    this.ok = false,
    this.running = false,
    this.scheduleInstalled = false,
    this.scheduleLabel = '',
    this.lastSyncAt,
    this.updatedRepoCount = 0,
    this.totalRepos = 0,
    this.offlineFallback = false,
    this.error,
  });

  final bool ok;
  final bool running;
  final bool scheduleInstalled;
  final String scheduleLabel;
  final String? lastSyncAt;
  final int updatedRepoCount;
  final int totalRepos;
  final bool offlineFallback;
  final String? error;

  factory MotiSyncStatus.fromJson(Map<String, dynamic> json) {
    final latest = json['latest'] is Map
        ? Map<String, dynamic>.from(json['latest'] as Map)
        : const <String, dynamic>{};
    return MotiSyncStatus(
      ok: json['ok'] == true,
      running: json['running'] == true,
      scheduleInstalled: json['scheduleInstalled'] == true,
      scheduleLabel: json['scheduleLabel']?.toString() ?? '',
      lastSyncAt: latest['lastSyncAt']?.toString(),
      updatedRepoCount: (latest['updatedRepoCount'] as num?)?.toInt() ?? 0,
      totalRepos: (latest['totalRepos'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Paginated response wrapper for HTML templates and SFX catalogs.
@immutable
class MotiMarketPage<T> {
  const MotiMarketPage({
    required this.items,
    required this.summary,
    required this.total,
    required this.page,
    required this.limit,
    this.available = true,
    this.offlineFallback = false,
    this.error,
  });

  final List<T> items;
  final MotiMarketSummary summary;
  final int total;
  final int page;
  final int limit;
  final bool available;
  final bool offlineFallback;
  final String? error;

  bool get hasMore => page * limit < total;
}

/// Client for WeMediaBot's live HTML Motion (1,274) + SFX (1,993) Asset Market
/// with offline fallback to bundled [MotiTemplateService] starters.
class MotiMarketService {
  MotiMarketService({
    String? baseUrl,
    MotiHttpFetcher? httpFetcher,
    MotiTemplateService? templateService,
  })  : _baseUrl = _normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
        _httpFetcher = httpFetcher ?? _defaultHttpFetch,
        _templateService = templateService ?? MotiTemplateService();

  static const String defaultBaseUrl = 'http://127.0.0.1:3847';
  static const String baseUrlPrefKey = 'moti_market.base_url';

  final MotiHttpFetcher _httpFetcher;
  final MotiTemplateService _templateService;
  String _baseUrl;

  String get baseUrl => _baseUrl;

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultBaseUrl;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return defaultBaseUrl;
    }
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  Future<String> loadBaseUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(baseUrlPrefKey);
      if (stored != null && stored.trim().isNotEmpty) {
        _baseUrl = _normalizeBaseUrl(stored);
      }
    } catch (_) {
      // Keep current base URL if preferences are unavailable.
    }
    return _baseUrl;
  }

  Future<void> saveBaseUrl(String url) async {
    _baseUrl = _normalizeBaseUrl(url);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(baseUrlPrefKey, _baseUrl);
  }

  String resolveUrl(String relativePath) {
    final trimmed = relativePath.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('/')) return '$_baseUrl$trimmed';
    return '$_baseUrl/$trimmed';
  }

  Uri _buildUri(String path, [Map<String, String>? queryParams]) {
    final base = Uri.parse(_baseUrl);
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final filtered = <String, String>{
      if (queryParams != null)
        for (final e in queryParams.entries)
          if (e.value.isNotEmpty) e.key: e.value,
    };
    return base.replace(
      path: normalizedPath,
      queryParameters: filtered.isEmpty ? null : filtered,
    );
  }

  Future<MotiMarketPage<MotiHtmlTemplateItem>> fetchHtmlTemplates({
    String query = '',
    String repo = '',
    String category = '',
    String engine = '',
    bool commercialOnly = true,
    int page = 1,
    int limit = 24,
  }) async {
    final uri = _buildUri('/api/studio/html-templates', {
      'q': query.trim(),
      'repo': repo.trim(),
      'category': category.trim(),
      'engine': engine.trim(),
      'commercial': commercialOnly ? '1' : '0',
      'page': '$page',
      'limit': '$limit',
    });
    try {
      final res = await _httpFetcher(uri, timeout: const Duration(seconds: 6));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return _offlineHtmlFallback(
          query: query,
          category: category,
          page: page,
          limit: limit,
          error: 'Market HTTP ${res.statusCode}',
        );
      }
      final data = jsonDecode(res.body);
      if (data is! Map<String, dynamic> || data['ok'] != true) {
        return _offlineHtmlFallback(
          query: query,
          category: category,
          page: page,
          limit: limit,
          error: 'Unexpected Market catalog response',
        );
      }
      final rawItems = data['items'] is List ? data['items'] as List : const [];
      final items = rawItems
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => MotiHtmlTemplateItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
      final summary = data['summary'] is Map
          ? MotiMarketSummary.fromJson(Map<String, dynamic>.from(data['summary'] as Map))
          : MotiMarketSummary(total: items.length);
      return MotiMarketPage<MotiHtmlTemplateItem>(
        items: items,
        summary: summary,
        total: (data['total'] as num?)?.toInt() ?? items.length,
        page: (data['page'] as num?)?.toInt() ?? page,
        limit: (data['pageSize'] as num?)?.toInt() ?? limit,
        available: data['available'] != false,
      );
    } catch (error) {
      return _offlineHtmlFallback(
        query: query,
        category: category,
        page: page,
        limit: limit,
        error: error.toString(),
      );
    }
  }

  Future<MotiHtmlTemplateItem> fetchHtmlTemplateDetail(String id) async {
    if (id.startsWith('offline:')) {
      final starterId = id.substring('offline:'.length);
      final starter = _templateService.starterById(starterId);
      final html = await _templateService.loadAsset(starter.assetPath);
      return _starterToItem(starter, fullHtml: html);
    }
    final uri = _buildUri('/api/studio/html-templates/${Uri.encodeComponent(id)}');
    final res = await _httpFetcher(uri, timeout: const Duration(seconds: 8));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw HttpException('Template detail HTTP ${res.statusCode}', uri: uri);
    }
    final data = jsonDecode(res.body);
    if (data is! Map<String, dynamic> || data['item'] is! Map) {
      throw const FormatException('Template detail response missing item.');
    }
    var item = MotiHtmlTemplateItem.fromJson(
      Map<String, dynamic>.from(data['item'] as Map),
    );
    final previewHtml = await fetchTemplatePreviewHtml(item.id);
    if (previewHtml != null && previewHtml.trim().isNotEmpty) {
      item = item.copyWith(fullHtml: previewHtml);
    }
    return item;
  }

  Future<String?> fetchTemplatePreviewHtml(String id) async {
    if (id.isEmpty || id.startsWith('offline:')) return null;
    try {
      final uri = _buildUri(
        '/api/studio/html-templates/${Uri.encodeComponent(id)}/preview/',
      );
      final res = await _httpFetcher(uri, timeout: const Duration(seconds: 8));
      if (res.statusCode >= 200 && res.statusCode < 300 && res.body.isNotEmpty) {
        return res.body;
      }
    } catch (_) {
      // Fallback cleanly to htmlSnippet when preview HTML cannot be fetched.
    }
    return null;
  }

  Future<MotiMarketPage<MotiSfxItem>> fetchSfxLibrary({
    String query = '',
    String repo = '',
    String category = '',
    bool commercialOnly = true,
    int page = 1,
    int limit = 24,
  }) async {
    final uri = _buildUri('/api/studio/sfx-library', {
      'q': query.trim(),
      'repo': repo.trim(),
      'category': category.trim(),
      'commercial': commercialOnly ? '1' : '0',
      'page': '$page',
      'limit': '$limit',
    });
    try {
      final res = await _httpFetcher(uri, timeout: const Duration(seconds: 6));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return _offlineSfxFallback(
          query: query,
          category: category,
          page: page,
          limit: limit,
          error: 'SFX Market HTTP ${res.statusCode}',
        );
      }
      final data = jsonDecode(res.body);
      if (data is! Map<String, dynamic> || data['ok'] != true) {
        return _offlineSfxFallback(
          query: query,
          category: category,
          page: page,
          limit: limit,
          error: 'Unexpected SFX catalog response',
        );
      }
      final rawItems = data['items'] is List ? data['items'] as List : const [];
      final items = rawItems
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => MotiSfxItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
      final summary = data['summary'] is Map
          ? MotiMarketSummary.fromJson(Map<String, dynamic>.from(data['summary'] as Map))
          : MotiMarketSummary(total: items.length);
      return MotiMarketPage<MotiSfxItem>(
        items: items,
        summary: summary,
        total: (data['total'] as num?)?.toInt() ?? items.length,
        page: (data['page'] as num?)?.toInt() ?? page,
        limit: (data['pageSize'] as num?)?.toInt() ?? limit,
        available: data['available'] != false,
      );
    } catch (error) {
      return _offlineSfxFallback(
        query: query,
        category: category,
        page: page,
        limit: limit,
        error: error.toString(),
      );
    }
  }

  Future<MotiSyncStatus> fetchSyncStatus() async {
    final uri = _buildUri('/api/studio/html-templates/sync-status');
    try {
      final res = await _httpFetcher(uri, timeout: const Duration(seconds: 5));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return MotiSyncStatus(
          scheduleLabel: 'Offline',
          offlineFallback: true,
          error: 'HTTP ${res.statusCode}',
        );
      }
      final data = jsonDecode(res.body);
      if (data is! Map<String, dynamic>) {
        return const MotiSyncStatus(
          scheduleLabel: 'Offline',
          offlineFallback: true,
          error: 'Invalid sync-status JSON',
        );
      }
      return MotiSyncStatus.fromJson(data);
    } catch (error) {
      return MotiSyncStatus(
        scheduleLabel: 'Offline',
        offlineFallback: true,
        error: error.toString(),
      );
    }
  }

  Future<MotiSyncStatus> triggerSync() async {
    final uri = _buildUri('/api/studio/html-templates/sync');
    try {
      final res = await _httpFetcher(
        uri,
        method: 'POST',
        headers: const {'Content-Type': 'application/json'},
        body: '{}',
        timeout: const Duration(seconds: 20),
      );
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return MotiSyncStatus(
          scheduleLabel: 'Sync failed',
          offlineFallback: true,
          error: 'HTTP ${res.statusCode}',
        );
      }
      final data = jsonDecode(res.body);
      if (data is Map<String, dynamic> && data['latest'] is Map) {
        return MotiSyncStatus.fromJson(data);
      }
      return await fetchSyncStatus();
    } catch (error) {
      return MotiSyncStatus(
        scheduleLabel: 'Offline',
        offlineFallback: true,
        error: error.toString(),
      );
    }
  }

  /// Writes `index.html`, `hyperframes.json`, and `sfx-cues.json` into
  /// [workspaceDir] and returns the path to the written `index.html`.
  Future<String> cloneTemplateToWorkspace(
    MotiHtmlTemplateItem detail,
    Directory workspaceDir, {
    List<MotiSfxItem> selectedSfx = const [],
  }) async {
    var html = detail.effectiveHtml;
    if (html.trim().isEmpty &&
        detail.isOfflineStarter &&
        detail.starterAssetId != null) {
      final starter = _templateService.starterById(detail.starterAssetId!);
      html = await _templateService.loadAsset(starter.assetPath);
    } else if (detail.fullHtml == null && !detail.isOfflineStarter) {
      final fetched = await fetchTemplatePreviewHtml(detail.id);
      if (fetched != null && fetched.trim().isNotEmpty) {
        html = fetched;
      }
    }
    if (html.trim().isEmpty) {
      html = await _templateService
          .loadAsset(MotiTemplateService.starters.first.assetPath);
    }

    await workspaceDir.create(recursive: true);
    final indexFile = File(p.join(workspaceDir.path, 'index.html'));
    final configFile = File(p.join(workspaceDir.path, 'hyperframes.json'));
    final sfxFile = File(p.join(workspaceDir.path, 'sfx-cues.json'));

    await indexFile.writeAsString(html, flush: true);
    await configFile.writeAsString(MotiTemplateService.hyperframesJson,
        flush: true);

    final cuesPayload = <String, dynamic>{
      'templateId': detail.id,
      'templateTitle': detail.title,
      'repoName': detail.repoName,
      'license': detail.license,
      'sfxEvents': [
        for (var i = 0; i < selectedSfx.length; i++)
          {
            ...selectedSfx[i].cueJson.toJson(
                  timeOverride: selectedSfx[i].cueJson.time > 0
                      ? selectedSfx[i].cueJson.time
                      : double.parse((0.2 + i * 1.4).toStringAsFixed(2)),
                ),
            'id': selectedSfx[i].id,
            'title': selectedSfx[i].title,
            'license': selectedSfx[i].license,
            'audioUrl': selectedSfx[i].audioUrl,
          },
      ],
    };
    await sfxFile.writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(cuesPayload)}\n',
      flush: true,
    );
    return indexFile.path;
  }

  MotiHtmlTemplateItem _starterToItem(
    MotiStarterTemplate starter, {
    String? fullHtml,
  }) {
    return MotiHtmlTemplateItem(
      id: 'offline:${starter.id}',
      title: starter.title,
      repoId: 'moti__offline-starters',
      repoName: 'Moti Offline Starters',
      license: 'Apache-2.0',
      commercialSafe: true,
      category: 'full-template',
      styleGroup: 'offline-starter',
      engineContract: 'hyperframes',
      aspect: starter.aspectRatio,
      tags: ['offline', 'starter', 'hyperframes', starter.aspectRatio],
      description: starter.description,
      agentPrompt: _templateService.firstDraftSystemPromptHint(
        starterId: starter.id,
      ),
      fullHtml: fullHtml,
      isOfflineStarter: true,
      starterAssetId: starter.id,
    );
  }

  MotiMarketPage<MotiHtmlTemplateItem> _offlineHtmlFallback({
    required String query,
    required String category,
    required int page,
    required int limit,
    String? error,
  }) {
    final q = query.trim().toLowerCase();
    final cat = category.trim().toLowerCase();
    final all = _templateService.listStarters().map(_starterToItem).where((it) {
      final matchesCat = cat.isEmpty || it.category.toLowerCase() == cat;
      final matchesQ = q.isEmpty ||
          it.title.toLowerCase().contains(q) ||
          it.description.toLowerCase().contains(q) ||
          it.tags.any((t) => t.toLowerCase().contains(q));
      return matchesCat && matchesQ;
    }).toList(growable: false);

    return MotiMarketPage<MotiHtmlTemplateItem>(
      items: all,
      summary: MotiMarketSummary(
        total: all.length,
        commercialSafe: all.length,
        repoCount: 1,
        byCategory: {'full-template': all.length},
        byEngine: {'hyperframes': all.length},
      ),
      total: all.length,
      page: page,
      limit: limit,
      available: false,
      offlineFallback: true,
      error: error,
    );
  }

  static const List<MotiSfxItem> _offlineSfxPresets = [
    MotiSfxItem(
      id: 'offline-sfx:click',
      title: 'Crisp UI Click',
      repoName: 'Moti Built-in SFX',
      license: 'CC0-1.0',
      category: 'click',
      pack: 'core-ui',
      format: 'mp3',
      tags: ['click', 'ui', 'button'],
      cueJson: MotiSfxCue(time: 0.2, sample: 'click', level: 0.55),
      isOfflinePreset: true,
    ),
    MotiSfxItem(
      id: 'offline-sfx:pop',
      title: 'Soft Card Pop',
      repoName: 'Moti Built-in SFX',
      license: 'CC0-1.0',
      category: 'pop',
      pack: 'core-ui',
      format: 'mp3',
      tags: ['pop', 'reveal', 'card'],
      cueJson: MotiSfxCue(time: 1.4, sample: 'pop', level: 0.55),
      isOfflinePreset: true,
    ),
    MotiSfxItem(
      id: 'offline-sfx:whoosh',
      title: 'Clean Scene Whoosh',
      repoName: 'Moti Built-in SFX',
      license: 'CC0-1.0',
      category: 'whoosh',
      pack: 'transitions',
      format: 'mp3',
      tags: ['whoosh', 'transition', 'motion'],
      cueJson: MotiSfxCue(time: 2.8, sample: 'whoosh', level: 0.50),
      isOfflinePreset: true,
    ),
    MotiSfxItem(
      id: 'offline-sfx:impact',
      title: 'Punchy Title Impact',
      repoName: 'Moti Built-in SFX',
      license: 'CC0-1.0',
      category: 'impact',
      pack: 'transitions',
      format: 'mp3',
      tags: ['impact', 'headline', 'drop'],
      cueJson: MotiSfxCue(time: 3.6, sample: 'impact', level: 0.60),
      isOfflinePreset: true,
    ),
    MotiSfxItem(
      id: 'offline-sfx:ping',
      title: 'Subtle Accent Ping',
      repoName: 'Moti Built-in SFX',
      license: 'CC0-1.0',
      category: 'notification',
      pack: 'core-ui',
      format: 'mp3',
      tags: ['ping', 'notification', 'highlight'],
      cueJson: MotiSfxCue(time: 4.5, sample: 'ping', level: 0.45),
      isOfflinePreset: true,
    ),
  ];

  MotiMarketPage<MotiSfxItem> _offlineSfxFallback({
    required String query,
    required String category,
    required int page,
    required int limit,
    String? error,
  }) {
    final q = query.trim().toLowerCase();
    final cat = category.trim().toLowerCase();
    final filtered = _offlineSfxPresets.where((it) {
      final matchesCat = cat.isEmpty || it.category.toLowerCase() == cat;
      final matchesQ = q.isEmpty ||
          it.title.toLowerCase().contains(q) ||
          it.category.toLowerCase().contains(q) ||
          it.tags.any((t) => t.toLowerCase().contains(q));
      return matchesCat && matchesQ;
    }).toList(growable: false);
    return MotiMarketPage<MotiSfxItem>(
      items: filtered,
      summary: MotiMarketSummary(
        total: filtered.length,
        commercialSafe: filtered.length,
        repoCount: 1,
      ),
      total: filtered.length,
      page: page,
      limit: limit,
      available: false,
      offlineFallback: true,
      error: error,
    );
  }

  static Future<MotiHttpResponse> _defaultHttpFetch(
    Uri uri, {
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      headers?.forEach(request.headers.set);
      if (body != null) {
        final encoded = utf8.encode(body);
        request.contentLength = encoded.length;
        request.add(encoded);
      }
      final response = await request.close().timeout(timeout);
      final responseBody =
          await utf8.decoder.bind(response).join().timeout(timeout);
      return MotiHttpResponse(
        statusCode: response.statusCode,
        body: responseBody,
      );
    } finally {
      client.close(force: true);
    }
  }
}
