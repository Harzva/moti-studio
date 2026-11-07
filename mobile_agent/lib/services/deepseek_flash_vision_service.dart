import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'model_provider_preset_service.dart';

/// Controls whether image bytes may leave the device.
enum DeepSeekVisionMediaPolicy {
  localOnly,
  cloudExplicit,
}

/// Selects who owns the provider credential and transport boundary.
enum DeepSeekVisionTransport {
  /// MobileCode talks to a user-configured DeepSeek-compatible endpoint.
  direct,

  /// MobileCode sends an inference-only envelope to the managed host relay.
  managedRelay,
}

/// A short-lived, single-request approval minted by MobileCode UI/control code.
class DeepSeekVisionApproval {
  DeepSeekVisionApproval({
    required this.scopeId,
    required this.approvedAt,
  });

  final String scopeId;
  final DateTime approvedAt;
  bool _consumed = false;

  bool isValidFor(
    String expectedScopeId, {
    DateTime? now,
    Duration maxAge = const Duration(minutes: 10),
  }) {
    final checkedAt = now ?? DateTime.now();
    return _isSafeCorrelationId(scopeId) &&
        scopeId == expectedScopeId &&
        !approvedAt.isAfter(checkedAt) &&
        checkedAt.difference(approvedAt) <= maxAge;
  }

  bool _claimFor(String expectedScopeId) {
    if (_consumed || !isValidFor(expectedScopeId)) return false;
    _consumed = true;
    return true;
  }
}

class DeepSeekVisionObject {
  const DeepSeekVisionObject({
    required this.label,
    this.attributes = const [],
    this.confidence = 0,
  });

  final String label;
  final List<String> attributes;
  final double confidence;

  Map<String, Object> toDecisionContext() => {
        'label': label,
        'attributes': attributes,
        'confidence': confidence,
      };
}

/// Structured observation retained in memory for MobileCode reasoning.
///
/// This is not evidence. Callers must use [evidenceMetadata] for audit records.
class DeepSeekVisionObservation {
  const DeepSeekVisionObservation({
    required this.summary,
    required this.objects,
    required this.visibleText,
    required this.warnings,
    required this.confidence,
    required this.responseDigest,
  });

  final String summary;
  final List<DeepSeekVisionObject> objects;
  final List<String> visibleText;
  final List<String> warnings;
  final double confidence;
  final String responseDigest;

  /// Model-visible handoff for a later Pro decision step. Never persist this
  /// value in ActionEvidence because it can contain image-derived text.
  Map<String, Object> toDecisionContext() => {
        'schema': 'mobilecode.vision_observation.v1',
        'summary': summary,
        'objects': objects
            .map((object) => object.toDecisionContext())
            .toList(growable: false),
        'visibleText': visibleText,
        'warnings': warnings,
        'confidence': confidence,
      };

  /// Safe metadata only: no prompt, response text, media, URL, key, or path.
  Map<String, Object> get evidenceMetadata => {
        'schema': 'mobilecode.vision_observation.v1',
        'provider': 'deepseek-official',
        'model': ModelProviderPresetService.deepSeekFlashVisionModel,
        'objectCount': objects.length,
        'visibleTextCount': visibleText.length,
        'warningCount': warnings.length,
        'responseDigest': responseDigest,
        'redactionApplied': true,
        'redactionState': 'prompt_response_media_credentials_paths_omitted',
      };
}

class DeepSeekVisionInferenceResult {
  const DeepSeekVisionInferenceResult({
    required this.observation,
    required this.inputBytes,
    required this.mimeType,
    required this.transport,
  });

  final DeepSeekVisionObservation observation;
  final int inputBytes;
  final String mimeType;
  final DeepSeekVisionTransport transport;

  Map<String, Object> get evidenceMetadata => {
        ...observation.evidenceMetadata,
        'inputBytes': inputBytes,
        'mimeType': mimeType,
        'transport': switch (transport) {
          DeepSeekVisionTransport.direct => 'direct',
          DeepSeekVisionTransport.managedRelay => 'managed_relay',
        },
        'relayCapabilityVerified':
            transport == DeepSeekVisionTransport.managedRelay,
        'approvalScope': 'single_request',
        'toolSurface': 'none',
      };
}

class DeepSeekVisionException implements Exception {
  const DeepSeekVisionException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'DeepSeekVisionException($code): $message';
}

/// MobileCode's inference-only boundary for the DSH DeepSeek Vision route.
///
/// It mirrors the DSH `deepseek-official` image wire contract but deliberately
/// exposes no DSH session, tool, shell, Phone Use, or execution capability.
class DeepSeekFlashVisionService {
  DeepSeekFlashVisionService.direct({
    required this.baseUri,
    required String apiKey,
    HttpClient Function()? clientFactory,
  })  : _authorizationToken = apiKey,
        transport = DeepSeekVisionTransport.direct,
        relayProvider = '',
        _clientFactory = clientFactory ?? HttpClient.new;

  DeepSeekFlashVisionService.managedRelay({
    required Uri relayUri,
    String relayToken = '',
    this.relayProvider = 'deepSeekAuto',
    HttpClient Function()? clientFactory,
  })  : baseUri = relayUri,
        _authorizationToken = relayToken,
        transport = DeepSeekVisionTransport.managedRelay,
        _clientFactory = clientFactory ?? HttpClient.new;

  static const int maxImageBytes = 20 * 1024 * 1024;
  static const int maxResponseBytes = 1024 * 1024;
  static const Duration defaultTimeout = Duration(seconds: 120);
  static const Set<String> supportedMimeTypes = {
    'image/png',
    'image/jpeg',
    'image/webp',
    'image/gif',
  };

  final Uri baseUri;
  final String _authorizationToken;
  final DeepSeekVisionTransport transport;
  final String relayProvider;
  final HttpClient Function() _clientFactory;

  Future<DeepSeekVisionInferenceResult> observeImage({
    required Uint8List imageBytes,
    required String mimeType,
    required String taskText,
    required String scopeId,
    required DeepSeekVisionApproval approval,
    required DeepSeekVisionMediaPolicy mediaPolicy,
    Duration timeout = defaultTimeout,
  }) async {
    _validateStaticRequest(
      imageBytes: imageBytes,
      mimeType: mimeType,
      taskText: taskText,
      scopeId: scopeId,
      mediaPolicy: mediaPolicy,
    );
    if (transport == DeepSeekVisionTransport.managedRelay) {
      await _requireManagedRelayVisionCapability();
    }
    if (!approval._claimFor(scopeId)) {
      throw const DeepSeekVisionException(
        'cloud_media_approval_required',
        'A current single-request cloud media approval is required.',
      );
    }

    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client
          .postUrl(_requestUri())
          .timeout(const Duration(seconds: 12));
      request.headers.contentType = ContentType.json;
      if (_authorizationToken.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${_authorizationToken.trim()}',
        );
      }
      if (transport == DeepSeekVisionTransport.managedRelay) {
        request.headers.set('x-mobilecode-provider', relayProvider);
      }
      final body = _requestBody(
        imageBytes: imageBytes,
        mimeType: mimeType,
        taskText: taskText,
      );
      request.write(jsonEncode(
        transport == DeepSeekVisionTransport.managedRelay
            ? {
                'provider': relayProvider,
                'flavor': 'openai',
                'body': body,
              }
            : body,
      ));

      final response = await request.close().timeout(timeout);
      final responseBytes = await _readBounded(response, timeout: timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DeepSeekVisionException(
          'vision_http_${response.statusCode}',
          'Vision provider rejected the request.',
        );
      }
      final rawBody = utf8.decode(responseBytes, allowMalformed: false);
      final content = _extractAssistantContent(rawBody);
      final observation = _parseObservation(content);
      return DeepSeekVisionInferenceResult(
        observation: observation,
        inputBytes: imageBytes.length,
        mimeType: mimeType,
        transport: transport,
      );
    } on TimeoutException {
      throw const DeepSeekVisionException(
        'vision_timeout',
        'Vision inference timed out.',
      );
    } on SocketException {
      throw const DeepSeekVisionException(
        'vision_network',
        'Vision provider is unreachable.',
      );
    } on FormatException {
      throw const DeepSeekVisionException(
        'vision_invalid_response',
        'Vision provider returned malformed structured output.',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Checks managed Relay policy without transmitting prompt or media.
  Future<bool> checkManagedRelayVisionCapability({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (transport != DeepSeekVisionTransport.managedRelay) {
      throw const DeepSeekVisionException(
        'vision_relay_transport_required',
        'Relay capability checks require managed relay transport.',
      );
    }
    if (!_isSafeRelayProvider(relayProvider) || !_isSecureOrLoopback(baseUri)) {
      throw const DeepSeekVisionException(
        'invalid_vision_relay',
        'Managed vision relay configuration is invalid.',
      );
    }
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      final request = await client
          .postUrl(_managedRelayCapabilitiesUri(baseUri))
          .timeout(const Duration(seconds: 12));
      request.headers.contentType = ContentType.json;
      if (_authorizationToken.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${_authorizationToken.trim()}',
        );
      }
      request.headers.set('x-mobilecode-provider', relayProvider);
      request.write('{}');
      final response = await request.close().timeout(timeout);
      final responseBytes = await _readBounded(response, timeout: timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DeepSeekVisionException(
          'vision_relay_capability_http_${response.statusCode}',
          'Managed relay capability check failed.',
        );
      }
      final decoded = jsonDecode(
        utf8.decode(responseBytes, allowMalformed: false),
      );
      if (decoded is! Map<String, dynamic> ||
          decoded['schema'] != 'mobilecode.relay.capabilities.v1') {
        throw const FormatException();
      }
      final providers = decoded['providers'];
      if (providers is! Map) return false;
      final deepSeek = providers['deepSeek'];
      if (deepSeek is! Map || deepSeek['vision'] != true) return false;
      final models = deepSeek['visionModels'];
      return models is List &&
          models.contains(ModelProviderPresetService.deepSeekFlashVisionModel);
    } on TimeoutException {
      throw const DeepSeekVisionException(
        'vision_relay_capability_timeout',
        'Managed relay capability check timed out.',
      );
    } on SocketException {
      throw const DeepSeekVisionException(
        'vision_relay_capability_network',
        'Managed relay capability endpoint is unreachable.',
      );
    } on FormatException {
      throw const DeepSeekVisionException(
        'vision_relay_capability_invalid',
        'Managed relay returned an invalid capability document.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _requireManagedRelayVisionCapability() async {
    if (!await checkManagedRelayVisionCapability()) {
      throw const DeepSeekVisionException(
        'vision_relay_not_enabled',
        'Managed relay has not enabled the verified vision model.',
      );
    }
  }

  void _validateStaticRequest({
    required Uint8List imageBytes,
    required String mimeType,
    required String taskText,
    required String scopeId,
    required DeepSeekVisionMediaPolicy mediaPolicy,
  }) {
    if (mediaPolicy == DeepSeekVisionMediaPolicy.localOnly) {
      throw const DeepSeekVisionException(
        'local_only_media',
        'Local-only media cannot be sent to DeepSeek Vision.',
      );
    }
    if (transport == DeepSeekVisionTransport.direct &&
        _authorizationToken.trim().isEmpty) {
      throw const DeepSeekVisionException(
        'vision_provider_not_configured',
        'DeepSeek Vision API credentials are not configured.',
      );
    }
    if (transport == DeepSeekVisionTransport.managedRelay &&
        !_isSafeRelayProvider(relayProvider)) {
      throw const DeepSeekVisionException(
        'invalid_relay_provider',
        'Managed relay provider is invalid.',
      );
    }
    if (!_isSecureOrLoopback(baseUri)) {
      throw const DeepSeekVisionException(
        'insecure_vision_endpoint',
        'Vision endpoint must use HTTPS or loopback HTTP.',
      );
    }
    if (!supportedMimeTypes.contains(mimeType)) {
      throw const DeepSeekVisionException(
        'unsupported_media_type',
        'DeepSeek Vision accepts PNG, JPEG, WebP, or GIF images only.',
      );
    }
    if (imageBytes.isEmpty || imageBytes.length > maxImageBytes) {
      throw const DeepSeekVisionException(
        'invalid_media_size',
        'Image is empty or exceeds the 20 MiB request limit.',
      );
    }
    if (!_matchesImageSignature(imageBytes, mimeType)) {
      throw const DeepSeekVisionException(
        'media_signature_mismatch',
        'Image bytes do not match the declared media type.',
      );
    }
    if (taskText.contains('\u0000') || taskText.length > 4000) {
      throw const DeepSeekVisionException(
        'invalid_vision_task',
        'Vision task text is invalid or too long.',
      );
    }
    if (!_isSafeCorrelationId(scopeId)) {
      throw const DeepSeekVisionException(
        'cloud_media_approval_required',
        'A current single-request cloud media approval is required.',
      );
    }
  }

  Uri _requestUri() => transport == DeepSeekVisionTransport.managedRelay
      ? _managedRelayUri(baseUri)
      : _chatCompletionsUri(baseUri);

  Map<String, Object> _requestBody({
    required Uint8List imageBytes,
    required String mimeType,
    required String taskText,
  }) {
    final instruction = taskText.trim().isEmpty
        ? 'Describe the image as structured visual facts.'
        : taskText.trim();
    return {
      'model': ModelProviderPresetService.deepSeekFlashVisionModel,
      'messages': [
        {
          'role': 'system',
          'content': _structuredVisionSystemPrompt,
        },
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': instruction},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:$mimeType;base64,${base64Encode(imageBytes)}',
              },
            },
          ],
        },
      ],
      'thinking': {'type': 'disabled'},
      'max_tokens': 1024,
      'temperature': 0,
      'stream': false,
    };
  }

  Future<List<int>> _readBounded(
    HttpClientResponse response, {
    required Duration timeout,
  }) async {
    final bytes = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw const DeepSeekVisionException(
          'vision_response_too_large',
          'Vision provider response exceeded the safe size limit.',
        );
      }
      bytes.addAll(chunk);
    }
    return bytes;
  }

  DeepSeekVisionObservation _parseObservation(String content) {
    final object = _decodeJsonObject(content);
    final summary = _safeText(object['summary'], maxLength: 600);
    if (summary.isEmpty) {
      throw const DeepSeekVisionException(
        'vision_invalid_response',
        'Vision response did not include a summary.',
      );
    }
    final objects = _mapList(object['objects'])
        .take(32)
        .map((item) => DeepSeekVisionObject(
              label: _safeText(item['label'], maxLength: 120),
              attributes: _stringList(
                item['attributes'],
                maxItems: 12,
                maxLength: 120,
              ),
              confidence: _confidence(item['confidence']),
            ))
        .where((item) => item.label.isNotEmpty)
        .toList(growable: false);
    final visibleText = _stringList(
      object['visibleText'] ?? object['visible_text'],
      maxItems: 24,
      maxLength: 240,
    );
    final warnings = _stringList(
      object['warnings'],
      maxItems: 12,
      maxLength: 240,
    );
    return DeepSeekVisionObservation(
      summary: summary,
      objects: objects,
      visibleText: visibleText,
      warnings: warnings,
      confidence: _confidence(object['confidence']),
      responseDigest: sha256.convert(utf8.encode(content)).toString(),
    );
  }
}

const _structuredVisionSystemPrompt = '''
You are an inference-only visual observer. Never propose or execute clicks,
login, payment, approval, shell, filesystem, or Phone Use actions. Return only
one JSON object with this schema:
{"summary":"...","objects":[{"label":"...","attributes":["..."],"confidence":0.0}],"visibleText":["..."],"warnings":["..."],"confidence":0.0}
Use empty arrays when unknown. Do not wrap JSON in Markdown.
''';

Uri _chatCompletionsUri(Uri baseUri) {
  final normalized = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
  if (normalized.endsWith('/chat/completions')) return Uri.parse(normalized);
  return Uri.parse('$normalized/chat/completions');
}

Uri _managedRelayUri(Uri baseUri) {
  final normalized = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
  if (normalized.endsWith('/v1/provider')) return Uri.parse(normalized);
  return Uri.parse('$normalized/v1/provider');
}

Uri _managedRelayCapabilitiesUri(Uri baseUri) {
  var normalized = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
  if (normalized.endsWith('/v1/provider')) {
    normalized = normalized.substring(
      0,
      normalized.length - '/v1/provider'.length,
    );
  }
  return Uri.parse('$normalized/v1/capabilities');
}

bool _isSecureOrLoopback(Uri uri) {
  if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme != 'http') return false;
  final host = uri.host.toLowerCase();
  return host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

bool _matchesImageSignature(Uint8List bytes, String mimeType) {
  bool prefix(List<int> expected) {
    if (bytes.length < expected.length) return false;
    for (var index = 0; index < expected.length; index += 1) {
      if (bytes[index] != expected[index]) return false;
    }
    return true;
  }

  return switch (mimeType) {
    'image/png' =>
      prefix(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    'image/jpeg' => prefix(const [0xff, 0xd8, 0xff]),
    'image/gif' => prefix(const [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) ||
        prefix(const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
    'image/webp' => bytes.length >= 12 &&
        prefix(const [0x52, 0x49, 0x46, 0x46]) &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50,
    _ => false,
  };
}

bool _isSafeCorrelationId(String value) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$').hasMatch(value);

bool _isSafeRelayProvider(String value) =>
    RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,63}$').hasMatch(value);

String _extractAssistantContent(String rawBody) {
  final decoded = jsonDecode(rawBody);
  if (decoded is! Map<String, dynamic>) throw const FormatException();
  final choices = decoded['choices'];
  if (choices is! List || choices.isEmpty) throw const FormatException();
  final first = choices.first;
  if (first is! Map<String, dynamic>) throw const FormatException();
  final message = first['message'];
  if (message is! Map<String, dynamic>) throw const FormatException();
  final content = message['content'];
  if (content is String && content.trim().isNotEmpty) return content.trim();
  if (content is List) {
    final text = content
        .whereType<Map<String, dynamic>>()
        .map((part) => part['text'])
        .whereType<String>()
        .where((part) => part.trim().isNotEmpty)
        .join('\n');
    if (text.isNotEmpty) return text;
  }
  throw const FormatException();
}

Map<String, dynamic> _decodeJsonObject(String content) {
  var candidate = content.trim();
  if (candidate.startsWith('```')) {
    candidate = candidate
        .replaceFirst(RegExp(r'^```(?:json)?\s*'), '')
        .replaceFirst(RegExp(r'\s*```$'), '')
        .trim();
  }
  final start = candidate.indexOf('{');
  final end = candidate.lastIndexOf('}');
  if (start < 0 || end <= start) throw const FormatException();
  final decoded = jsonDecode(candidate.substring(start, end + 1));
  if (decoded is! Map<String, dynamic>) throw const FormatException();
  return decoded;
}

Iterable<Map<String, dynamic>> _mapList(Object? value) sync* {
  if (value is! List) return;
  for (final item in value) {
    if (item is Map<String, dynamic>) {
      yield item;
    } else if (item is Map) {
      yield item.map((key, value) => MapEntry(key.toString(), value));
    }
  }
}

List<String> _stringList(
  Object? value, {
  required int maxItems,
  required int maxLength,
}) {
  if (value is! List) return const [];
  return value
      .map((item) => _safeText(item, maxLength: maxLength))
      .where((item) => item.isNotEmpty)
      .take(maxItems)
      .toList(growable: false);
}

String _safeText(Object? value, {required int maxLength}) {
  if (value is! String) return '';
  final compact = value
      .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (compact.length <= maxLength) return compact;
  return compact.substring(0, maxLength);
}

double _confidence(Object? value) {
  if (value is! num || !value.isFinite) return 0;
  return value.toDouble().clamp(0, 1);
}
