import 'dart:convert';

import '../core/evidence/action_runner.dart';

/// Normalized keys belonging exclusively to internal Verifier scoring.
///
/// Solver/Verifier information isolation requires stripping these fields
/// recursively from every tool payload sent back to the model while keeping
/// full audit records intact inside [ActionEvidenceStore].
const Set<String> _forbiddenVerifierNormalizedKeys = {
  'rawscore',
  'dinoscore',
  'verifierweights',
  'pixeldiff',
  'reward',
  'imgdiff',
};

const Set<String> _redundantSuccessHashKeys = {
  'sha256',
  'bitmapsha256',
  'artifactsha256',
  'filesha256',
  'rawsha256',
};

const Set<String> _rawBase64BlobKeys = {
  'artifactbase64',
  'imagebase64',
  'pngbase64',
  'bitmapbase64',
};

final RegExp _inlineDataImageRegex = RegExp(
  r'data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=\r\n]+',
  caseSensitive: false,
);

/// Result of compacting truncated or degenerate repetitive tool arguments.
class TruncatedArgumentCompactionResult {
  const TruncatedArgumentCompactionResult({
    required this.compactedArguments,
    required this.wasCompacted,
    this.reason,
    this.recoveryHint,
    this.originalLength = 0,
  });

  final String compactedArguments;
  final bool wasCompacted;
  final String? reason;
  final String? recoveryHint;
  final int originalLength;

  Map<String, dynamic> toJson() => {
        'compactedArguments': compactedArguments,
        'wasCompacted': wasCompacted,
        if (reason != null) 'reason': reason,
        if (recoveryHint != null) 'recoveryHint': recoveryHint,
        'originalLength': originalLength,
      };
}

/// Recursively strips forbidden Verifier scoring internals from Maps and Lists
/// without mutating the input object graph.
dynamic stripVerifierInternals(Object? value) {
  if (value is Map) {
    final cleaned = <String, dynamic>{};
    value.forEach((key, entryValue) {
      final keyString = key.toString();
      if (_isForbiddenVerifierKey(keyString)) return;
      cleaned[keyString] = stripVerifierInternals(entryValue);
    });
    return cleaned;
  }
  if (value is List) {
    return value.map(stripVerifierInternals).toList();
  }
  return value;
}

/// Compacts a tool result payload before placing it into model history.
///
/// - Full [ActionEvidence] remains untouched inside [ActionEvidenceStore].
/// - ALWAYS strips forbidden Verifier internals (`rawScore`, `dinoScore`,
///   `verifierWeights`, `pixelDiff`, `reward`, `img_diff`) recursively.
/// - On success (`result.success == true`), omits redundant raw hashes,
///   trims huge list fields (`entries`, `results`, etc.) to summary count +
///   top items, and replaces inline `data:image/...;base64,...` blobs with
///   compact path/ref markers while preserving essential fields.
/// - On failure (`result.success == false`), preserves full diagnostic logs,
///   `failureKind`, `recoveryActions`, `errorKind`, `defects`, and `metadata`.
Map<String, dynamic> compactToolResultPayload(
  ActionRunnerResult result, {
  Map<String, dynamic>? basePayload,
  int maxCompactListItems = 12,
  int maxTextChars = 6000,
}) {
  final evidence = result.evidence;
  final raw = basePayload != null
      ? Map<String, dynamic>.from(basePayload)
      : <String, dynamic>{
          'success': result.success,
          'evidenceId': evidence.evidenceId,
          'actionName': evidence.actionName.name,
          'durationMs': evidence.durationMs,
          'artifactPaths': List<String>.from(evidence.artifactPaths),
          'urls': List<String>.from(evidence.urls),
          'logs': List<String>.from(evidence.logs),
          if (evidence.metadata.isNotEmpty)
            'metadata': Map<String, dynamic>.from(evidence.metadata),
          if (result.text != null) 'text': _compactText(result.text!, maxTextChars),
          if (result.path != null) 'path': result.path,
          if (result.url != null) 'url': result.url,
          if (evidence.failureKind != null) 'failureKind': evidence.failureKind,
          if (evidence.recoveryActions.isNotEmpty)
            'recoveryActions': List<String>.from(evidence.recoveryActions),
        };

  final sanitized =
      Map<String, dynamic>.from(stripVerifierInternals(raw) as Map);
  final rawMetadata = sanitized['metadata'];
  final metadata = rawMetadata is Map
      ? Map<String, dynamic>.from(rawMetadata)
      : <String, dynamic>{};

  // Promote key render/verification fields to top-level when present.
  if (!sanitized.containsKey('contentDigest') &&
      metadata['contentDigest'] != null) {
    sanitized['contentDigest'] = metadata['contentDigest'];
  }
  if (!sanitized.containsKey('verifiedCurrentRender') &&
      metadata['verifiedCurrentRender'] != null) {
    sanitized['verifiedCurrentRender'] = metadata['verifiedCurrentRender'];
  }
  if (!sanitized.containsKey('defects') && metadata['defects'] != null) {
    sanitized['defects'] = metadata['defects'];
  }
  if (!sanitized.containsKey('errorKind') && metadata['errorKind'] != null) {
    sanitized['errorKind'] = metadata['errorKind'];
  }

  if (!result.success) {
    if (metadata.isNotEmpty) {
      sanitized['metadata'] = metadata;
    }
    return sanitized;
  }

  final imageRef = _resolveImageRef(
    result: result,
    payload: sanitized,
    metadata: metadata,
  );
  final hasTopLevelText =
      sanitized['text'] is String && (sanitized['text'] as String).isNotEmpty;

  if (metadata.isNotEmpty) {
    final compactedMetadata = _compactSuccessMetadata(
      metadata,
      imageRef: imageRef,
      maxListItems: maxCompactListItems,
      hasTopLevelText: hasTopLevelText,
    );
    if (compactedMetadata.isNotEmpty) {
      sanitized['metadata'] = compactedMetadata;
    } else {
      sanitized.remove('metadata');
    }
  }

  // Strip inline base64 data URIs on top-level fields for successful results.
  if (sanitized['text'] is String) {
    sanitized['text'] = _replaceInlineDataImages(
      sanitized['text'] as String,
      imageRef,
    );
  }
  if (sanitized['logs'] is List) {
    sanitized['logs'] = (sanitized['logs'] as List)
        .map((item) => item is String
            ? _replaceInlineDataImages(item, imageRef)
            : item)
        .toList();
  }
  if (sanitized['urls'] is List) {
    sanitized['urls'] = (sanitized['urls'] as List)
        .map((item) => item is String
            ? _replaceInlineDataImages(item, imageRef)
            : item)
        .toList();
  }
  // Remove redundant top-level raw sha256 if caller injected one in basePayload.
  sanitized.removeWhere(
    (key, _) => _redundantSuccessHashKeys.contains(_normalizeKey(key)),
  );

  return sanitized;
}

/// Projects [messages] without mutating them so older inline base64 images
/// (`data:image/...;base64,...` strings or `image_url` base64 content blocks)
/// are replaced with `[externalized_image: <ref>]` while keeping the most
/// recent [keepRecentToolMessages] tool messages intact and preserving the
/// append-only prefix structure.
List<Map<String, dynamic>> externalizeOldTraceImages(
  List<Map<String, dynamic>> messages, {
  int keepRecentToolMessages = 2,
}) {
  if (messages.isEmpty) return const [];

  final toolIndices = <int>[];
  for (var i = 0; i < messages.length; i++) {
    if (messages[i]['role'] == 'tool') {
      toolIndices.add(i);
    }
  }

  final externalizeIndices = <int>{};
  final keepCount = keepRecentToolMessages < 0 ? 0 : keepRecentToolMessages;

  if (toolIndices.isNotEmpty) {
    final cutoffPos =
        toolIndices.length > keepCount ? toolIndices.length - keepCount : 0;
    for (var i = 0; i < cutoffPos; i++) {
      externalizeIndices.add(toolIndices[i]);
    }
    if (cutoffPos > 0) {
      final oldestKeptToolIdx =
          cutoffPos < toolIndices.length ? toolIndices[cutoffPos] : messages.length;
      for (var i = 1; i < oldestKeptToolIdx; i++) {
        if (messages[i]['role'] != 'tool' && _messageHasInlineImage(messages[i])) {
          externalizeIndices.add(i);
        }
      }
    }
  } else {
    final imageIndices = <int>[];
    for (var i = 0; i < messages.length; i++) {
      if (_messageHasInlineImage(messages[i])) {
        imageIndices.add(i);
      }
    }
    final cutoffPos =
        imageIndices.length > keepCount ? imageIndices.length - keepCount : 0;
    for (var i = 0; i < cutoffPos; i++) {
      externalizeIndices.add(imageIndices[i]);
    }
  }

  final projected = <Map<String, dynamic>>[];
  for (var i = 0; i < messages.length; i++) {
    final original = messages[i];
    if (!externalizeIndices.contains(i)) {
      projected.add(Map<String, dynamic>.from(original));
      continue;
    }
    projected.add(_externalizeMessageImages(original, i));
  }
  return projected;
}

/// Detects degenerate single-character repetition (`>= 32`), identical-line
/// repetition (`>= 8`), or truncated/unclosed JSON tool arguments and returns
/// a compacted representation plus a recovery hint advising `apply_patch` or
/// smaller writes.
TruncatedArgumentCompactionResult compactTruncatedArguments(
  String rawArguments, {
  String? finishReason,
  int singleCharRepeatThreshold = 32,
  int repeatedLineThreshold = 8,
  int maxCompactedPrefixChars = 400,
}) {
  if (rawArguments.isEmpty) {
    return const TruncatedArgumentCompactionResult(
      compactedArguments: '',
      wasCompacted: false,
    );
  }

  // 1. Detect single-character repetition runs (>= 32 identical chars).
  if (singleCharRepeatThreshold >= 2) {
    final repeatRegex =
        RegExp('([\\s\\S])\\1{${singleCharRepeatThreshold - 1},}');
    final repeatMatch = repeatRegex.firstMatch(rawArguments);
    if (repeatMatch != null) {
      final prefix = rawArguments.substring(0, repeatMatch.start);
      return _buildCompactionResult(
        rawArguments: rawArguments,
        prefix: prefix,
        reason: 'single_char_repetition',
        maxPrefixChars: maxCompactedPrefixChars,
      );
    }
  }

  // 2. Detect identical-line repetition (>= 8 consecutive identical lines)
  // across both raw newlines and JSON-escaped `\n` sequences.
  final repeatedLineCut = _findRepeatedLineCutOffset(
    rawArguments,
    threshold: repeatedLineThreshold,
  );
  if (repeatedLineCut != null) {
    final prefix = rawArguments.substring(0, repeatedLineCut);
    return _buildCompactionResult(
      rawArguments: rawArguments,
      prefix: prefix,
      reason: 'repeated_lines',
      maxPrefixChars: maxCompactedPrefixChars,
    );
  }

  // 3. Detect truncated / unclosed JSON when finishReason == 'length' or
  // JSON decoding fails.
  final trimmed = rawArguments.trim();
  var validJsonObject = false;
  try {
    final decoded = jsonDecode(trimmed);
    validJsonObject = decoded is Map;
  } catch (_) {
    validJsonObject = false;
  }

  final isLengthFinish =
      finishReason != null && finishReason.trim().toLowerCase() == 'length';
  if (!validJsonObject || isLengthFinish) {
    final reason = isLengthFinish ? 'length_truncated' : 'truncated_json';
    return _buildCompactionResult(
      rawArguments: rawArguments,
      prefix: trimmed,
      reason: reason,
      maxPrefixChars: maxCompactedPrefixChars,
    );
  }

  return TruncatedArgumentCompactionResult(
    compactedArguments: rawArguments,
    wasCompacted: false,
    originalLength: rawArguments.length,
  );
}

/// Gentle observation hint emitted when a write-capable preset executes too
/// many consecutive read-only tools without editing or rendering.
String buildReadonlyStreakHint(
  int streak, {
  bool renderMotionAvailable = true,
}) {
  final renderClause = renderMotionAvailable
      ? ' and verify it with render_motion'
      : '';
  return 'Read-only streak notice: $streak consecutive read-only tool calls without editing. '
      'Avoid analysis paralysis: write or patch a working draft (write_file or apply_patch)$renderClause.';
}

/// Submission-reserve observation hint emitted near the round limit so the
/// model reserves the final round to verify and call `report_result`.
String buildSubmissionReserveHint({
  required int round,
  required int maxRounds,
  bool renderStale = false,
}) {
  final remaining = maxRounds - round;
  final staleNote = renderStale
      ? ' Recent workspace edits have not been re-rendered yet — run render_motion if needed before finishing.'
      : '';
  return 'Submission reserve notice: completed round $round of $maxRounds ($remaining round remaining).$staleNote '
      'Verify your deliverable and call report_result on the next round.';
}

bool _isForbiddenVerifierKey(String key) =>
    _forbiddenVerifierNormalizedKeys.contains(_normalizeKey(key));

String _normalizeKey(String key) =>
    key.toLowerCase().replaceAll(RegExp(r'[_-]'), '');

String _resolveImageRef({
  required ActionRunnerResult result,
  required Map<String, dynamic> payload,
  required Map<String, dynamic> metadata,
}) {
  final candidates = <Object?>[
    metadata['artifactPath'],
    metadata['bitmapPath'],
    result.path,
    payload['path'],
    if (result.evidence.artifactPaths.isNotEmpty)
      result.evidence.artifactPaths.first,
    result.evidence.evidenceId,
  ];
  for (final candidate in candidates) {
    final text = candidate?.toString().trim() ?? '';
    if (text.isNotEmpty) return text;
  }
  return 'artifact';
}

Map<String, dynamic> _compactSuccessMetadata(
  Map<String, dynamic> metadata, {
  required String imageRef,
  required int maxListItems,
  required bool hasTopLevelText,
}) {
  final compacted = <String, dynamic>{};
  metadata.forEach((key, value) {
    final norm = _normalizeKey(key);
    if (_isForbiddenVerifierKey(key)) return;
    if (_redundantSuccessHashKeys.contains(norm)) return;
    if (_rawBase64BlobKeys.contains(norm)) {
      compacted[key] = '[externalized_image: $imageRef]';
      return;
    }
    if (key == 'contentPreview' &&
        hasTopLevelText &&
        value is String &&
        value.length > 320) {
      return;
    }
    if (value is List && value.length > maxListItems) {
      compacted[key] = value
          .take(maxListItems)
          .map((item) => _compactSuccessValue(
                item,
                imageRef: imageRef,
                maxListItems: maxListItems,
              ))
          .toList();
      compacted['${key}TotalCount'] = value.length;
      compacted['${key}Truncated'] = true;
      return;
    }
    compacted[key] = _compactSuccessValue(
      value,
      imageRef: imageRef,
      maxListItems: maxListItems,
    );
  });
  return compacted;
}

dynamic _compactSuccessValue(
  Object? value, {
  required String imageRef,
  required int maxListItems,
}) {
  if (value is String) {
    return _replaceInlineDataImages(value, imageRef);
  }
  if (value is Map) {
    final nested = <String, dynamic>{};
    value.forEach((k, v) {
      final keyString = k.toString();
      final norm = _normalizeKey(keyString);
      if (_isForbiddenVerifierKey(keyString)) return;
      if (_redundantSuccessHashKeys.contains(norm)) return;
      if (_rawBase64BlobKeys.contains(norm)) {
        nested[keyString] = '[externalized_image: $imageRef]';
        return;
      }
      if (v is List && v.length > maxListItems) {
        nested[keyString] = v
            .take(maxListItems)
            .map((item) => _compactSuccessValue(
                  item,
                  imageRef: imageRef,
                  maxListItems: maxListItems,
                ))
            .toList();
        nested['${keyString}TotalCount'] = v.length;
        nested['${keyString}Truncated'] = true;
        return;
      }
      nested[keyString] = _compactSuccessValue(
        v,
        imageRef: imageRef,
        maxListItems: maxListItems,
      );
    });
    return nested;
  }
  if (value is List) {
    return value
        .map((item) => _compactSuccessValue(
              item,
              imageRef: imageRef,
              maxListItems: maxListItems,
            ))
        .toList();
  }
  return value;
}

String _replaceInlineDataImages(String input, String ref) {
  if (!input.contains('data:image/') && !input.contains('DATA:IMAGE/')) {
    return input;
  }
  return input.replaceAll(_inlineDataImageRegex, '[externalized_image: $ref]');
}

bool _messageHasInlineImage(Map<String, dynamic> message) {
  final content = message['content'];
  if (content is String) {
    return _inlineDataImageRegex.hasMatch(content);
  }
  if (content is List) {
    for (final block in content) {
      if (_blockHasInlineImage(block)) return true;
    }
  }
  return false;
}

bool _blockHasInlineImage(Object? block) {
  if (block is String) return _inlineDataImageRegex.hasMatch(block);
  if (block is! Map) return false;
  if (block['type'] == 'image_url') {
    final imageUrl = block['image_url'];
    if (imageUrl is String) return _inlineDataImageRegex.hasMatch(imageUrl);
    if (imageUrl is Map) {
      final url = imageUrl['url']?.toString() ?? '';
      return _inlineDataImageRegex.hasMatch(url);
    }
  }
  final text = block['text'];
  if (text is String && _inlineDataImageRegex.hasMatch(text)) return true;
  return false;
}

Map<String, dynamic> _externalizeMessageImages(
  Map<String, dynamic> original,
  int index,
) {
  final copy = Map<String, dynamic>.from(original);
  final content = copy['content'];
  final fallbackRef = (copy['tool_call_id']?.toString().trim().isNotEmpty ?? false)
      ? copy['tool_call_id'].toString().trim()
      : 'message_$index';

  if (content is String) {
    if (!_inlineDataImageRegex.hasMatch(content)) return copy;
    final trimmed = content.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final decoded = jsonDecode(trimmed);
        final ref = _extractRefFromJson(decoded) ?? fallbackRef;
        final rewritten = _externalizeJsonValue(decoded, ref);
        copy['content'] = jsonEncode(rewritten);
        return copy;
      } catch (_) {
        // Fall through to plain-string replacement.
      }
    }
    copy['content'] = _replaceInlineDataImages(content, fallbackRef);
    return copy;
  }

  if (content is List) {
    var imgCounter = 0;
    final rewrittenBlocks = <Object?>[];
    for (final block in content) {
      if (block is Map && block['type'] == 'image_url') {
        final imageUrl = block['image_url'];
        final url = imageUrl is Map
            ? (imageUrl['url']?.toString() ?? '')
            : (imageUrl?.toString() ?? '');
        if (_inlineDataImageRegex.hasMatch(url)) {
          imgCounter++;
          final ref = block['ref']?.toString().trim().isNotEmpty == true
              ? block['ref'].toString().trim()
              : '${fallbackRef}_img_$imgCounter';
          rewrittenBlocks.add({
            'type': 'text',
            'text': '[externalized_image: $ref]',
          });
          continue;
        }
      }
      if (block is Map) {
        rewrittenBlocks.add(_externalizeJsonValue(block, fallbackRef));
      } else if (block is String) {
        rewrittenBlocks.add(_replaceInlineDataImages(block, fallbackRef));
      } else {
        rewrittenBlocks.add(block);
      }
    }
    copy['content'] = rewrittenBlocks;
  }
  return copy;
}

String? _extractRefFromJson(Object? decoded) {
  if (decoded is! Map) return null;
  final metadata = decoded['metadata'];
  final candidates = <Object?>[
    decoded['artifactPath'],
    decoded['path'],
    if (metadata is Map) metadata['artifactPath'],
    if (metadata is Map) metadata['bitmapPath'],
    if (decoded['artifactPaths'] is List &&
        (decoded['artifactPaths'] as List).isNotEmpty)
      (decoded['artifactPaths'] as List).first,
    decoded['evidenceId'],
  ];
  for (final candidate in candidates) {
    final text = candidate?.toString().trim() ?? '';
    if (text.isNotEmpty) return text;
  }
  return null;
}

dynamic _externalizeJsonValue(Object? value, String ref) {
  if (value is String) {
    return _replaceInlineDataImages(value, ref);
  }
  if (value is Map) {
    if (value['type'] == 'image_url') {
      final imageUrl = value['image_url'];
      final url = imageUrl is Map
          ? (imageUrl['url']?.toString() ?? '')
          : (imageUrl?.toString() ?? '');
      if (_inlineDataImageRegex.hasMatch(url)) {
        return {
          'type': 'text',
          'text': '[externalized_image: $ref]',
        };
      }
    }
    final out = <String, dynamic>{};
    value.forEach((k, v) {
      out[k.toString()] = _externalizeJsonValue(v, ref);
    });
    return out;
  }
  if (value is List) {
    return value.map((item) => _externalizeJsonValue(item, ref)).toList();
  }
  return value;
}

int? _findRepeatedLineCutOffset(
  String raw, {
  required int threshold,
}) {
  if (threshold < 2) return null;
  final rawCut = _findConsecutiveRepeatedSegmentOffset(
    raw,
    delimiter: '\n',
    threshold: threshold,
  );
  final escapedCut = _findConsecutiveRepeatedSegmentOffset(
    raw,
    delimiter: r'\n',
    threshold: threshold,
  );
  if (rawCut == null) return escapedCut;
  if (escapedCut == null) return rawCut;
  return rawCut < escapedCut ? rawCut : escapedCut;
}

int? _findConsecutiveRepeatedSegmentOffset(
  String raw, {
  required String delimiter,
  required int threshold,
}) {
  if (!raw.contains(delimiter)) return null;
  final segments = raw.split(delimiter);
  if (segments.length < threshold) return null;

  var offset = 0;
  var runLine = '';
  var runCount = 0;
  var runSecondStartOffset = 0;

  for (var i = 0; i < segments.length; i++) {
    final segment = segments[i];
    final normalized = segment.replaceAll('\r', '').trim();
    if (normalized.isNotEmpty && normalized == runLine) {
      runCount++;
      if (runCount == 2) {
        runSecondStartOffset = offset;
      }
      if (runCount >= threshold) {
        return runSecondStartOffset;
      }
    } else {
      runLine = normalized;
      runCount = normalized.isEmpty ? 0 : 1;
      runSecondStartOffset = offset;
    }
    offset += segment.length + delimiter.length;
  }
  return null;
}

TruncatedArgumentCompactionResult _buildCompactionResult({
  required String rawArguments,
  required String prefix,
  required String reason,
  required int maxPrefixChars,
}) {
  final extractedPath = _extractPathHint(rawArguments);
  final trimmedPrefix = prefix.trimRight();
  final boundedPrefix = trimmedPrefix.length <= maxPrefixChars
      ? trimmedPrefix
      : trimmedPrefix.substring(0, maxPrefixChars);
  final compacted = jsonEncode({
    if (extractedPath != null && extractedPath.isNotEmpty) 'path': extractedPath,
    '_compacted': true,
    '_reason': reason,
    '_originalLength': rawArguments.length,
    'preview': boundedPrefix,
  });
  final recoveryHint =
      'Tool arguments were compacted ($reason; original ${rawArguments.length} chars). '
      'Do not emit long repetitive tails or hit the token limit: use apply_patch for targeted edits or write a smaller file with write_file.';
  return TruncatedArgumentCompactionResult(
    compactedArguments: compacted,
    wasCompacted: true,
    reason: reason,
    recoveryHint: recoveryHint,
    originalLength: rawArguments.length,
  );
}

String? _extractPathHint(String rawArguments) {
  final match = RegExp(
    r'"(?:path|file_path|filepath|filename|fileName|name)"\s*:\s*"([^"\\]+)"',
  ).firstMatch(rawArguments);
  final value = match?.group(1)?.trim();
  return (value != null && value.isNotEmpty) ? value : null;
}

String _compactText(String value, int limit) {
  final trimmed = value.trim();
  if (trimmed.length <= limit) return trimmed;
  return '${trimmed.substring(0, limit - 1)}...';
}
