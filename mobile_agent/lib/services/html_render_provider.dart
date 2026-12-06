import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Wire protocol spoken with the Mac Moti Render Worker.
const String motiHtmlRenderProtocolVersion = 'moti.html-render.v1';

/// Verifier internals that must never reach the Solver/phone side.
const Set<String> forbiddenVerifierScoreKeys = {
  'rawScore',
  'dinoScore',
  'verifierWeights',
  'pixelDiff',
};

const String _workerRecoveryHint =
    'Verify the Mac Moti Render Worker is running and SSH tunnel '
    '(127.0.0.1:8790) is active.';

/// Separates "the worker/tunnel is unreachable" from "the HTML is broken".
enum HtmlRenderErrorKind { infrastructureError, contentError, authFailed, unknown }

/// One verifier/renderer defect reported for the submitted HTML content.
class HtmlRenderDefect {
  const HtmlRenderDefect({
    required this.code,
    required this.summary,
    this.timeRangeSec,
  });

  final String code;
  final String summary;
  final List<double>? timeRangeSec;

  Map<String, dynamic> toJson() => {
        'code': code,
        'summary': summary,
        'timeRangeSec': timeRangeSec,
      };

  factory HtmlRenderDefect.fromJson(Map<String, dynamic> json) {
    final range = json['timeRangeSec'];
    return HtmlRenderDefect(
      code: json['code']?.toString() ?? 'unknown',
      summary: (json['summary'] ?? json['message'] ?? '').toString(),
      timeRangeSec: range is List
          ? range.whereType<num>().map((value) => value.toDouble()).toList()
          : null,
    );
  }
}

/// Typed renderer failure. [isUnknownInfrastructure] means the HTML must not
/// be blamed: the worker, tunnel or network is the likely cause.
class HtmlRenderException implements Exception {
  const HtmlRenderException(
    this.message, {
    required this.errorKind,
    this.statusCode,
    this.defects = const [],
    this.recoveryActions = const [],
    this.contentDigest,
  });

  final String message;
  final HtmlRenderErrorKind errorKind;
  final int? statusCode;
  final List<HtmlRenderDefect> defects;
  final List<String> recoveryActions;
  final String? contentDigest;

  bool get isUnknownInfrastructure =>
      errorKind == HtmlRenderErrorKind.infrastructureError ||
      errorKind == HtmlRenderErrorKind.unknown;

  @override
  String toString() {
    final status = statusCode == null ? '' : ' HTTP $statusCode';
    final defectText = defects.isEmpty
        ? ''
        : ' defects: ${defects.map((d) => '${d.code}: ${d.summary}').join('; ')}';
    return 'HtmlRenderException(${errorKind.name}$status): $message$defectText';
  }
}

/// Parsed `GET /v1/health` response of the Moti Render Worker.
class HtmlWorkerHealth {
  const HtmlWorkerHealth({
    required this.ok,
    required this.service,
    this.renderConcurrency = 1,
    this.activeRenders = 0,
    this.availableRenderSlots = 1,
    this.capabilities = const [],
    this.error,
  });

  final bool ok;
  final String service;
  final int renderConcurrency;
  final int activeRenders;
  final int availableRenderSlots;
  final List<String> capabilities;
  final String? error;

  factory HtmlWorkerHealth.fromJson(Map<String, dynamic> json) {
    int readInt(String key, int fallback) =>
        (json[key] as num?)?.toInt() ?? fallback;
    final caps = json['capabilities'];
    return HtmlWorkerHealth(
      ok: json['ok'] == true,
      service: json['service']?.toString() ?? 'unknown',
      renderConcurrency: readInt('renderConcurrency', 1),
      activeRenders: readInt('activeRenders', 0),
      availableRenderSlots: readInt('availableRenderSlots', 1),
      capabilities:
          caps is List ? caps.map((c) => c.toString()).toList() : const [],
      error: json['error']?.toString(),
    );
  }
}

// ── Canonical content digest (must match moti_hyperframes_worker.py) ──────

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}

int _compareUtf8(String a, String b) {
  // Python sorts str by code point, which equals UTF-8 byte order.
  final left = utf8.encode(a);
  final right = utf8.encode(b);
  final length = left.length < right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final diff = left[i] - right[i];
    if (diff != 0) return diff;
  }
  return left.length - right.length;
}

/// SHA-256 over sorted `key\nbyteLength\n<bytes>\n` records.
String computeFilesContentDigest(Map<String, String> files) {
  final sink = _DigestSink();
  final input = crypto.sha256.startChunkedConversion(sink);
  final keys = files.keys.toList()..sort(_compareUtf8);
  for (final key in keys) {
    final bytes = utf8.encode(files[key]!);
    input.add(utf8.encode('$key\n${bytes.length}\n'));
    input.add(bytes);
    input.add(const [10]);
  }
  input.close();
  return sink.value!.toString();
}

const Set<String> _projectFileExtensions = {
  '.html', '.htm', '.css', '.js', '.mjs', '.json', '.svg', '.vtt', '.txt', //
};
const Set<String> _skippedProjectDirs = {
  '.git', 'node_modules', 'exports', 'build', 'tmp', //
};

bool _isSkippedSegment(String segment) =>
    _skippedProjectDirs.contains(segment) ||
    segment.startsWith('.mobilecode_');

/// Collects renderable text sources as POSIX relative path -> UTF-8 content.
Future<Map<String, String>> collectHtmlProjectFiles(
  Directory projectDir, {
  int maxTotalBytes = 4 * 1024 * 1024,
  int maxFiles = 64,
}) async {
  final root = projectDir.absolute.path;
  final candidates = <String, File>{};
  await for (final entity
      in projectDir.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final relative = p.relative(entity.absolute.path, from: root);
    final segments = p.split(relative);
    if (segments.any((s) => s == '..')) continue;
    if (segments.take(segments.length - 1).any(_isSkippedSegment)) continue;
    final extension = p.extension(relative).toLowerCase();
    if (!_projectFileExtensions.contains(extension)) continue;
    candidates[p.posix.joinAll(segments)] = entity;
  }

  if (candidates.length > maxFiles) {
    throw HtmlRenderException(
      'Project has ${candidates.length} renderable files; limit is $maxFiles.',
      errorKind: HtmlRenderErrorKind.contentError,
      defects: const [
        HtmlRenderDefect(
          code: 'project_too_many_files',
          summary: 'Too many HTML/CSS/JS files to send to the render worker.',
        ),
      ],
    );
  }
  final keys = candidates.keys.toList()..sort(_compareUtf8);
  final files = <String, String>{};
  var totalBytes = 0;
  for (final key in keys) {
    final bytes = await candidates[key]!.readAsBytes();
    totalBytes += bytes.length;
    if (totalBytes > maxTotalBytes) {
      throw HtmlRenderException(
        'Project sources exceed $maxTotalBytes bytes.',
        errorKind: HtmlRenderErrorKind.contentError,
        defects: const [
          HtmlRenderDefect(
            code: 'project_too_large',
            summary: 'Project sources are too large to send to the worker.',
          ),
        ],
      );
    }
    files[key] = utf8.decode(bytes, allowMalformed: true);
  }
  return files;
}

/// Canonical digest of the renderable sources inside [projectDir].
Future<String> computeProjectContentDigest(Directory projectDir) async =>
    computeFilesContentDigest(await collectHtmlProjectFiles(projectDir));

/// Recursively removes verifier internals from worker metadata.
Object? stripForbiddenVerifierKeys(Object? value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        if (!forbiddenVerifierScoreKeys.contains(entry.key.toString()))
          entry.key.toString(): stripForbiddenVerifierKeys(entry.value),
    };
  }
  if (value is List) return value.map(stripForbiddenVerifierKeys).toList();
  return value;
}

/// Output formats understood by the HTML renderer contract.
enum HtmlRenderFormat {
  png,
  pdf,
  mp4,
  pptx,
}

extension HtmlRenderFormatX on HtmlRenderFormat {
  String get id => name;

  String get mimeType => switch (this) {
        HtmlRenderFormat.png => 'image/png',
        HtmlRenderFormat.pdf => 'application/pdf',
        HtmlRenderFormat.mp4 => 'video/mp4',
        HtmlRenderFormat.pptx =>
          'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      };

  String get extension => switch (this) {
        HtmlRenderFormat.png => 'png',
        HtmlRenderFormat.pdf => 'pdf',
        HtmlRenderFormat.mp4 => 'mp4',
        HtmlRenderFormat.pptx => 'pptx',
      };
}

enum HtmlPptxMode {
  visual,
  editableText,
}

/// A deterministic request to render one HTML preview artifact.
class HtmlRenderRequest {
  const HtmlRenderRequest({
    required this.sourceUrl,
    required this.viewportWidth,
    required this.viewportHeight,
    this.deviceScaleFactor = 1.0,
    this.format = HtmlRenderFormat.png,
    this.timeout = const Duration(seconds: 15),
    this.suggestedName,
    this.inlineHtml,
    this.sourcePath,
    this.slideCount,
    this.slideAspectRatio = '16:9',
    this.pptxMode = HtmlPptxMode.visual,
    this.projectFiles,
    this.contentDigest,
    this.fps,
    this.quality,
    this.composition,
    this.verify = true,
  });

  final String sourceUrl;
  final int viewportWidth;
  final int viewportHeight;
  final double deviceScaleFactor;
  final HtmlRenderFormat format;
  final Duration timeout;
  final String? suggestedName;
  final String? inlineHtml;
  final String? sourcePath;
  final int? slideCount;
  final String slideAspectRatio;
  final HtmlPptxMode pptxMode;

  /// POSIX relative path -> UTF-8 content, sent to remote workers so they
  /// never need to reach a phone-local preview URL.
  final Map<String, String>? projectFiles;
  final String? contentDigest;
  final int? fps;
  final String? quality;
  final String? composition;
  final bool verify;

  Map<String, Object?> toPlatformArguments() => {
        'url': sourceUrl,
        'width': viewportWidth,
        'height': viewportHeight,
        'deviceScaleFactor': deviceScaleFactor,
        'format': format.id,
        'timeoutMs': timeout.inMilliseconds,
        'suggestedName': suggestedName,
        if (inlineHtml != null) 'inlineHtml': inlineHtml,
        if (sourcePath != null) 'sourcePath': sourcePath,
        if (slideCount != null) 'slideCount': slideCount,
        'slideAspectRatio': slideAspectRatio,
        'pptxMode': pptxMode.name,
        if (projectFiles != null) 'projectFiles': projectFiles,
        if (contentDigest != null) 'contentDigest': contentDigest,
        if (fps != null) 'fps': fps,
        if (quality != null) 'quality': quality,
        if (composition != null) 'composition': composition,
        'verify': verify,
      };
}

/// A materialized renderer output. The path may initially point at a native
/// temporary file and can then be copied into the workspace artifact store.
class HtmlRenderArtifact {
  HtmlRenderArtifact({
    required this.path,
    required this.format,
    required this.mimeType,
    required this.bytes,
    required this.sha256,
    required this.width,
    required this.height,
    required this.backend,
    DateTime? createdAt,
    this.metadata = const {},
  }) : createdAt = createdAt ?? DateTime.now();

  final String path;
  final HtmlRenderFormat format;
  final String mimeType;
  final int bytes;
  final String sha256;
  final int width;
  final int height;
  final String backend;
  final DateTime createdAt;
  final Map<String, dynamic> metadata;

  String? get contentDigest => metadata['contentDigest']?.toString();
  bool get verifiedCurrentRender => metadata['verifiedCurrentRender'] == true;
  String? get keyframeStripUrl => metadata['keyframeStripUrl']?.toString();

  /// True when this artifact was rendered from different sources.
  bool isStaleForDigest(String currentDigest) =>
      contentDigest != null &&
      contentDigest!.isNotEmpty &&
      contentDigest != currentDigest;

  HtmlRenderArtifact copyWith({
    String? path,
    int? bytes,
    String? sha256,
    Map<String, dynamic>? metadata,
  }) {
    return HtmlRenderArtifact(
      path: path ?? this.path,
      format: format,
      mimeType: mimeType,
      bytes: bytes ?? this.bytes,
      sha256: sha256 ?? this.sha256,
      width: width,
      height: height,
      backend: backend,
      createdAt: createdAt,
      metadata: metadata ?? this.metadata,
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'format': format.id,
        'mimeType': mimeType,
        'bytes': bytes,
        'sha256': sha256,
        'width': width,
        'height': height,
        'backend': backend,
        'createdAt': createdAt.toIso8601String(),
        if (metadata.isNotEmpty) 'metadata': metadata,
      };

  static Future<HtmlRenderArtifact> fromPlatform(
    Map<String, dynamic> raw,
    HtmlRenderRequest request,
  ) async {
    final path = raw['path']?.toString() ?? '';
    if (path.isEmpty) {
      throw const FormatException('HTML renderer returned no artifact path.');
    }
    final file = File(path);
    if (!await file.exists()) {
      throw StateError('HTML renderer artifact does not exist: $path');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      throw StateError('HTML renderer returned an empty artifact: $path');
    }
    return HtmlRenderArtifact(
      path: path,
      format: request.format,
      mimeType: raw['mimeType']?.toString() ?? request.format.mimeType,
      bytes: bytes.length,
      sha256: crypto.sha256.convert(bytes).toString(),
      width: (raw['width'] as num?)?.toInt() ?? request.viewportWidth,
      height: (raw['height'] as num?)?.toInt() ?? request.viewportHeight,
      backend: raw['backend']?.toString() ?? 'platform_webview',
      metadata: raw['metadata'] is Map
          ? Map<String, dynamic>.from(raw['metadata'] as Map)
          : const {},
    );
  }

  static Future<HtmlRenderArtifact> fromWorkerPayload(
    Map<String, dynamic> raw,
    HtmlRenderRequest request,
  ) async {
    final encoded = raw['artifactBase64']?.toString();
    if (encoded != null && encoded.isNotEmpty) {
      return fromBytes(
        base64Decode(encoded),
        request,
        backend: raw['backend']?.toString() ?? 'html_render_worker',
        metadata: raw['metadata'] is Map
            ? Map<String, dynamic>.from(raw['metadata'] as Map)
            : const {},
      );
    }
    return fromPlatform(raw, request);
  }

  static Future<HtmlRenderArtifact> fromBytes(
    List<int> rawBytes,
    HtmlRenderRequest request, {
    required String backend,
    Map<String, dynamic> metadata = const {},
  }) async {
    final bytes = Uint8List.fromList(rawBytes);
    if (bytes.isEmpty) {
      throw StateError('HTML renderer returned an empty artifact.');
    }
    final directory = Directory(
      p.join(Directory.systemTemp.path, 'mobilecode-html-render'),
    );
    await directory.create(recursive: true);
    final file = File(
      p.join(
        directory.path,
        'worker_${DateTime.now().microsecondsSinceEpoch}.${request.format.extension}',
      ),
    );
    await file.writeAsBytes(bytes, flush: true);
    return HtmlRenderArtifact(
      path: file.path,
      format: request.format,
      mimeType: request.format.mimeType,
      bytes: bytes.length,
      sha256: crypto.sha256.convert(bytes).toString(),
      width: request.viewportWidth,
      height: request.viewportHeight,
      backend: backend,
      metadata: metadata,
    );
  }
}

/// A platform renderer. Providers are intentionally replaceable so the same
/// evidence contract can later use a Helper, HyperFrames, or a remote worker.
abstract interface class HtmlRenderProvider {
  Future<HtmlRenderArtifact> render(HtmlRenderRequest request);
}

/// Android/iOS native WebView renderer for local PNG/PDF output.
class PlatformHtmlRenderProvider implements HtmlRenderProvider {
  const PlatformHtmlRenderProvider({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(_channelName);

  static const _channelName = 'mobilecode/html_renderer';
  final MethodChannel _channel;

  @override
  Future<HtmlRenderArtifact> render(HtmlRenderRequest request) async {
    if (request.format != HtmlRenderFormat.png &&
        request.format != HtmlRenderFormat.pdf) {
      throw UnsupportedError(
        'PlatformHtmlRenderProvider renders PNG/PDF only; use a worker for '
        '${request.format.id}.',
      );
    }
    if (request.sourceUrl.trim().isEmpty) {
      throw ArgumentError.value(request.sourceUrl, 'sourceUrl');
    }
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      request.format == HtmlRenderFormat.pdf ? 'renderPdf' : 'renderPng',
      request.toPlatformArguments(),
    );
    if (raw == null) {
      throw StateError('Native HTML renderer returned no result.');
    }
    return HtmlRenderArtifact.fromPlatform(
      Map<String, dynamic>.from(raw),
      request,
    );
  }
}

/// Generic HTTP adapter for a Helper/remote HTML artifact worker.
class HtmlWorkerRenderProvider implements HtmlRenderProvider {
  HtmlWorkerRenderProvider({
    required this.endpoint,
    required this.engine,
    required this.outputFormat,
    this.authToken,
    this.timeout = const Duration(minutes: 5),
    this.defaultFps,
    this.defaultQuality,
  });

  static final HttpClient _client = HttpClient();
  final Uri endpoint;
  final String engine;
  final HtmlRenderFormat outputFormat;
  final String? authToken;
  final Duration timeout;

  /// Applied when a request does not carry its own `fps` / `quality`.
  final int? defaultFps;
  final String? defaultQuality;

  bool get _hasAuth => authToken != null && authToken!.isNotEmpty;

  /// `GET <scheme>://<host>:<port>/v1/health`. Never throws: connection
  /// problems are reported as `ok == false` with an [HtmlWorkerHealth.error].
  Future<HtmlWorkerHealth> checkHealth({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final healthUri = Uri(
      scheme: endpoint.scheme,
      host: endpoint.host,
      port: endpoint.port,
      path: '/v1/health',
    );
    try {
      final request = await _client.getUrl(healthUri).timeout(timeout);
      if (_hasAuth) {
        request.headers
            .set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
      }
      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      final decoded = _tryDecodeObject(body);
      if (response.statusCode == 401) {
        return HtmlWorkerHealth(
          ok: false,
          service: decoded?['service']?.toString() ?? 'unknown',
          error: 'Worker rejected the Bearer token (HTTP 401).',
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return HtmlWorkerHealth(
          ok: false,
          service: decoded?['service']?.toString() ?? 'unknown',
          error: 'Worker health returned HTTP ${response.statusCode}.',
        );
      }
      if (decoded == null) {
        return const HtmlWorkerHealth(
          ok: false,
          service: 'unknown',
          error: 'Worker health returned a non-JSON response.',
        );
      }
      return HtmlWorkerHealth.fromJson(decoded);
    } catch (error) {
      return HtmlWorkerHealth(
        ok: false,
        service: 'unreachable',
        error: '$error. $_workerRecoveryHint',
      );
    }
  }

  Map<String, Object?> _requestArguments(HtmlRenderRequest request) {
    final args = request.toPlatformArguments();
    if (defaultFps != null) args['fps'] ??= defaultFps;
    if (defaultQuality != null) args['quality'] ??= defaultQuality;
    return args;
  }

  @override
  Future<HtmlRenderArtifact> render(HtmlRenderRequest request) async {
    if (request.format != outputFormat) {
      throw UnsupportedError(
        '$engine worker renders ${outputFormat.id}; received ${request.format.id}.',
      );
    }
    try {
      return await _render(request);
    } on HtmlRenderException {
      rethrow;
    } on SocketException catch (error) {
      throw _infrastructure('Render worker unreachable: ${error.message}',
          contentDigest: request.contentDigest);
    } on TimeoutException {
      throw _infrastructure(
          'Render worker timed out after ${timeout.inSeconds}s.',
          contentDigest: request.contentDigest);
    } on HandshakeException catch (error) {
      throw _infrastructure('TLS handshake with worker failed: $error',
          contentDigest: request.contentDigest);
    } on HttpException catch (error) {
      throw _infrastructure('Render worker connection failed: ${error.message}',
          contentDigest: request.contentDigest);
    }
  }

  Future<HtmlRenderArtifact> _render(HtmlRenderRequest request) async {
    final httpRequest = await _client.postUrl(endpoint).timeout(timeout);
    httpRequest.headers.contentType = ContentType.json;
    if (_hasAuth) {
      httpRequest.headers
          .set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
    }
    final bodyBytes = utf8.encode(
      jsonEncode({
        'protocolVersion': motiHtmlRenderProtocolVersion,
        'engine': engine,
        'request': _requestArguments(request),
      }),
    );
    httpRequest.contentLength = bodyBytes.length;
    httpRequest.add(bodyBytes);
    final response = await httpRequest.close().timeout(timeout);
    final body = await utf8.decoder.bind(response).join().timeout(timeout);
    final payload = _tryDecodeObject(body);
    final status = response.statusCode;
    final failed = status < 200 ||
        status >= 300 ||
        payload == null ||
        payload['success'] == false ||
        payload['errorKind'] != null ||
        payload['status'] == 'unknown';
    if (failed) {
      throw _classifyFailure(status, payload, body, request.contentDigest);
    }
    final metadata = _buildMetadata(payload, request);
    final artifactUrl = payload['artifactUrl']?.toString();
    if (artifactUrl != null && artifactUrl.isNotEmpty) {
      final downloadUrl = Uri.tryParse(artifactUrl);
      if (downloadUrl == null) {
        throw const FormatException(
            'HTML render worker returned an invalid artifact URL.');
      }
      final resolved = endpoint.resolveUri(downloadUrl);
      final downloadRequest = await _client.getUrl(resolved).timeout(timeout);
      if (_hasAuth) {
        downloadRequest.headers
            .set(HttpHeaders.authorizationHeader, 'Bearer $authToken');
      }
      final downloadResponse = await downloadRequest.close().timeout(timeout);
      if (downloadResponse.statusCode < 200 ||
          downloadResponse.statusCode >= 300) {
        throw _infrastructure(
          'HTML render artifact download returned HTTP '
          '${downloadResponse.statusCode}.',
          statusCode: downloadResponse.statusCode,
          contentDigest: request.contentDigest,
        );
      }
      final bytes = await _readBytes(downloadResponse);
      return HtmlRenderArtifact.fromBytes(
        bytes,
        request,
        backend: payload['backend']?.toString() ?? '${engine}_worker',
        metadata: metadata,
      );
    }
    return HtmlRenderArtifact.fromWorkerPayload(
      {...payload, 'metadata': metadata},
      request,
    );
  }

  HtmlRenderException _infrastructure(
    String message, {
    int? statusCode,
    String? contentDigest,
  }) =>
      HtmlRenderException(
        message,
        errorKind: HtmlRenderErrorKind.infrastructureError,
        statusCode: statusCode,
        recoveryActions: const [_workerRecoveryHint],
        contentDigest: contentDigest,
      );

  HtmlRenderException _classifyFailure(
    int status,
    Map<String, dynamic>? payload,
    String body,
    String? requestDigest,
  ) {
    final errorKind = payload?['errorKind']?.toString();
    final payloadStatus = payload?['status']?.toString();
    final message = (payload?['error'] ??
            payload?['message'] ??
            (body.length > 400 ? '${body.substring(0, 400)}...' : body))
        .toString();
    final defects = _parseDefects(payload);
    final recovery = payload?['recoveryActions'] is List
        ? (payload!['recoveryActions'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    final digest = payload?['contentDigest']?.toString() ?? requestDigest;
    final HtmlRenderErrorKind kind;
    if (status == 401 || errorKind == 'auth_failed') {
      kind = HtmlRenderErrorKind.authFailed;
    } else if (errorKind == 'infrastructure_error' ||
        payloadStatus == 'unknown' ||
        status == 502 ||
        status == 503 ||
        status == 504 ||
        status == 404) {
      kind = HtmlRenderErrorKind.infrastructureError;
    } else if (errorKind == 'content_error' || status == 400 || status == 422) {
      kind = HtmlRenderErrorKind.contentError;
    } else {
      kind = HtmlRenderErrorKind.unknown;
    }
    return HtmlRenderException(
      'HTML render worker failed (HTTP $status): $message',
      errorKind: kind,
      statusCode: status,
      defects: defects,
      recoveryActions: recovery.isNotEmpty
          ? recovery
          : switch (kind) {
              HtmlRenderErrorKind.infrastructureError ||
              HtmlRenderErrorKind.unknown =>
                const [_workerRecoveryHint],
              HtmlRenderErrorKind.authFailed => const [
                  'Update the Render Worker Bearer token in Preview settings.'
                ],
              HtmlRenderErrorKind.contentError => const [
                  'Fix the reported HTML defects and render again.'
                ],
            },
      contentDigest: digest,
    );
  }

  List<HtmlRenderDefect> _parseDefects(Map<String, dynamic>? payload) {
    Object? raw = payload?['defects'];
    final verification = payload?['verification'];
    if ((raw is! List || raw.isEmpty) && verification is Map) {
      raw = verification['defects'];
    }
    if (raw is! List) return const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map((d) => HtmlRenderDefect.fromJson(Map<String, dynamic>.from(d)))
        .toList();
  }

  Map<String, dynamic> _buildMetadata(
    Map<String, dynamic> payload,
    HtmlRenderRequest request,
  ) {
    final metadata = <String, dynamic>{
      if (payload['metadata'] is Map)
        ...Map<String, dynamic>.from(payload['metadata'] as Map),
    };
    final verification = payload['verification'] ?? metadata['verification'];
    final verificationMap = verification is Map ? verification : null;
    final digest = payload['contentDigest'] ??
        metadata['contentDigest'] ??
        verificationMap?['contentDigest'];
    if (digest != null) metadata['contentDigest'] = digest.toString();
    final keyframes = payload['keyframeStripUrl'] ??
        metadata['keyframeStripUrl'] ??
        verificationMap?['keyframeStripUrl'];
    if (keyframes != null && keyframes.toString().isNotEmpty) {
      final parsed = Uri.tryParse(keyframes.toString());
      metadata['keyframeStripUrl'] = parsed == null
          ? keyframes.toString()
          : endpoint.resolveUri(parsed).toString();
    }
    if (verificationMap != null) metadata['verification'] = verificationMap;
    if (payload['protocolVersion'] != null) {
      metadata['protocolVersion'] = payload['protocolVersion'];
    }
    final claimed = payload['verifiedCurrentRender'] ??
        metadata['verifiedCurrentRender'] ??
        (verificationMap?['passed'] == true);
    final digestMatches = request.contentDigest == null ||
        metadata['contentDigest'] == request.contentDigest;
    metadata['verifiedCurrentRender'] = claimed == true && digestMatches;
    return Map<String, dynamic>.from(
        stripForbiddenVerifierKeys(metadata) as Map);
  }

  Map<String, dynamic>? _tryDecodeObject(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  Future<List<int>> _readBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }
}

/// HyperFrames adapter for external MP4 rendering.
class HyperFramesHtmlRenderProvider extends HtmlWorkerRenderProvider {
  HyperFramesHtmlRenderProvider({
    Uri? endpoint,
    String? authToken,
    Duration timeout = const Duration(minutes: 5),
    int? defaultFps,
    String? defaultQuality,
  }) : super(
          endpoint:
              endpoint ?? Uri.parse('http://127.0.0.1:8790/v1/render/html'),
          engine: 'hyperframes',
          outputFormat: HtmlRenderFormat.mp4,
          authToken: authToken,
          timeout: timeout,
          defaultFps: defaultFps,
          defaultQuality: defaultQuality,
        );
}

/// HTML-to-PPTX adapter. The default worker uses screenshot-backed slides for
/// pixel fidelity; editable text is an explicit second mode in the contract.
class HtmlPptxRenderProvider extends HtmlWorkerRenderProvider {
  HtmlPptxRenderProvider({
    Uri? endpoint,
    String? authToken,
    Duration timeout = const Duration(minutes: 5),
  }) : super(
          endpoint:
              endpoint ?? Uri.parse('http://127.0.0.1:8790/v1/render/pptx'),
          engine: 'html_pptx',
          outputFormat: HtmlRenderFormat.pptx,
          authToken: authToken,
          timeout: timeout,
        );
}

/// Copies renderer outputs into an app-owned artifact directory.
class HtmlArtifactStore {
  const HtmlArtifactStore();

  Future<HtmlRenderArtifact> materialize(
    HtmlRenderArtifact artifact, {
    required Directory directory,
    String? fileName,
  }) async {
    await directory.create(recursive: true);
    final safeName = _safeFileName(
      fileName ??
          'html-render-${DateTime.now().millisecondsSinceEpoch}.${artifact.format.extension}',
      artifact.format.extension,
    );
    final destination = File(p.join(directory.path, safeName));
    await File(artifact.path).copy(destination.path);
    final bytes = await destination.readAsBytes();
    return artifact.copyWith(
      path: destination.path,
      bytes: bytes.length,
      sha256: crypto.sha256.convert(bytes).toString(),
    );
  }

  String _safeFileName(String value, String extension) {
    final basename =
        p.basename(value).replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (basename.toLowerCase().endsWith('.$extension')) return basename;
    return '$basename.$extension';
  }
}
