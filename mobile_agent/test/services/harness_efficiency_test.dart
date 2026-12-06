import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_agent/core/evidence/action_evidence_store.dart';
import 'package:mobile_agent/core/evidence/action_runner.dart';
import 'package:mobile_agent/core/evidence/evidence_model.dart';
import 'package:mobile_agent/services/harness_efficiency.dart';
import 'package:mobile_agent/services/tool_call_adapter.dart';

void main() {
  group('compactToolResultPayload & verifier isolation', () {
    test('always strips forbidden verifier internals while keeping store intact',
        () {
      final store = ActionEvidenceStore();
      final evidence = ActionEvidence(
        evidenceId: 'ev-render-1',
        actionName: MobileCodeAction.renderMotion,
        startedAt: DateTime(2026, 12, 6, 9),
        endedAt: DateTime(2026, 12, 6, 9, 0, 2),
        success: true,
        artifactPaths: const ['/ws/.mobilecode_motion_renders/render_1.mp4'],
        urls: const ['file:///ws/index.html'],
        logs: const ['Rendered index.html as mp4.'],
        metadata: {
          'contentDigest': 'abc123digest',
          'verifiedCurrentRender': true,
          'artifactPath': '.mobilecode_motion_renders/render_1.mp4',
          'sha256': 'verbose-raw-sha256',
          'bitmapSha256': 'verbose-bitmap-sha256',
          'rawScore': 0.91,
          'dinoScore': 0.87,
          'verifierWeights': {'motion': 0.5, 'layout': 0.5},
          'pixelDiff': 0.04,
          'reward': 1.25,
          'img_diff': [0.1, 0.2],
          'defects': [
            {
              'code': 'minor_static_tail',
              'summary': 'Static tail',
              'rawScore': 0.2,
              'img_diff': 0.9,
            }
          ],
          'nested': {
            'dino_score': 0.42,
            'pixel_diff': 0.12,
            'verifier_weights': [1, 2],
            'keptField': 'ok',
          },
        },
      );
      store.add(evidence);

      final compacted = compactToolResultPayload(
        ActionRunnerResult(
          evidence: evidence,
          text: 'Rendered OK',
          path: '/ws/.mobilecode_motion_renders/render_1.mp4',
          url: 'file:///ws/index.html',
        ),
      );

      final serialized = jsonEncode(compacted);
      expect(serialized, isNot(contains('rawScore')));
      expect(serialized, isNot(contains('dinoScore')));
      expect(serialized, isNot(contains('dino_score')));
      expect(serialized, isNot(contains('verifierWeights')));
      expect(serialized, isNot(contains('verifier_weights')));
      expect(serialized, isNot(contains('pixelDiff')));
      expect(serialized, isNot(contains('pixel_diff')));
      expect(serialized, isNot(contains('reward')));
      expect(serialized, isNot(contains('img_diff')));

      // Redundant raw hashes omitted on success while essential render fields remain.
      expect(compacted['success'], true);
      expect(compacted['evidenceId'], 'ev-render-1');
      expect(compacted['actionName'], 'renderMotion');
      expect(compacted['contentDigest'], 'abc123digest');
      expect(compacted['verifiedCurrentRender'], true);
      expect(compacted['defects'], isA<List<dynamic>>());
      expect((compacted['metadata'] as Map).containsKey('sha256'), false);
      expect((compacted['metadata'] as Map).containsKey('bitmapSha256'), false);
      expect((compacted['metadata'] as Map)['nested']['keptField'], 'ok');

      // Audit archive in ActionEvidenceStore must remain 100% untouched.
      final stored = store.getById('ev-render-1')!;
      expect(stored.metadata['rawScore'], 0.91);
      expect(stored.metadata['dinoScore'], 0.87);
      expect(stored.metadata['sha256'], 'verbose-raw-sha256');
    });

    test('trims huge entries lists and replaces inline base64 images on success',
        () {
      final hugeEntries = List.generate(
        40,
        (i) => {'path': 'file_$i.html', 'type': 'file', 'sizeBytes': i * 10},
      );
      final evidence = ActionEvidence(
        evidenceId: 'ev-list-1',
        actionName: MobileCodeAction.listFiles,
        startedAt: DateTime(2026, 12, 6, 9),
        endedAt: DateTime(2026, 12, 6, 9, 0, 1),
        success: true,
        artifactPaths: const ['/ws/snap.png'],
        logs: const [
          'Preview data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAUA'
        ],
        metadata: {
          'entries': hugeEntries,
          'artifactPath': '.mobilecode_preview/snap.png',
          'inlinePreview':
              'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAYAAACNbybl',
          'artifactBase64': 'AAAA',
        },
      );

      final compacted = compactToolResultPayload(
        ActionRunnerResult(
          evidence: evidence,
          text:
              'Image: data:image/jpeg;base64,/9j/4AAQSkZJRgABAQAAAQABAAD/2wBD',
          path: '/ws/snap.png',
        ),
        maxCompactListItems: 5,
      );

      final metadata = compacted['metadata'] as Map<String, dynamic>;
      expect((metadata['entries'] as List).length, 5);
      expect(metadata['entriesTotalCount'], 40);
      expect(metadata['entriesTruncated'], true);
      expect(
        metadata['inlinePreview'],
        '[externalized_image: .mobilecode_preview/snap.png]',
      );
      expect(
        metadata['artifactBase64'],
        '[externalized_image: .mobilecode_preview/snap.png]',
      );
      expect(
        compacted['text'],
        'Image: [externalized_image: .mobilecode_preview/snap.png]',
      );
      expect(
        (compacted['logs'] as List).first,
        'Preview [externalized_image: .mobilecode_preview/snap.png]',
      );
    });

    test(
        'preserves full diagnostics on failure while still stripping verifier scores',
        () {
      final evidence = ActionEvidence.failed(
        evidenceId: 'ev-fail-1',
        actionName: MobileCodeAction.renderMotion,
        startedAt: DateTime(2026, 12, 6, 9),
        failureKind: ActionFailureKind.processFailed,
        recoveryActions: const ['Fix blackout frames and retry render_motion.'],
        logs: const ['V4 verifier detected blackout window at 2.0-3.5s.'],
        metadata: {
          'status': 'failed',
          'errorKind': 'content_error',
          'contentDigest': 'digest-fail-1',
          'sha256': 'keep-on-failure',
          'defects': [
            {
              'code': 'blackout_window',
              'timeRangeSec': [2.0, 3.5],
              'summary': 'Frames black for 1.5s',
            }
          ],
          'rawScore': 0.12,
          'dinoScore': 0.08,
          'reward': -1.0,
        },
      );

      final compacted = compactToolResultPayload(
        ActionRunnerResult(evidence: evidence),
      );

      expect(compacted['success'], false);
      expect(compacted['failureKind'], ActionFailureKind.processFailed);
      expect(compacted['errorKind'], 'content_error');
      expect(compacted['logs'], contains(contains('blackout window')));
      expect(compacted['recoveryActions'],
          contains('Fix blackout frames and retry render_motion.'));
      expect(compacted['defects'], isA<List<dynamic>>());
      final metadata = compacted['metadata'] as Map<String, dynamic>;
      expect(metadata['sha256'], 'keep-on-failure');
      expect(metadata['contentDigest'], 'digest-fail-1');
      expect(jsonEncode(compacted), isNot(contains('rawScore')));
      expect(jsonEncode(compacted), isNot(contains('dinoScore')));
      expect(jsonEncode(compacted), isNot(contains('reward')));
    });
  });

  group('externalizeOldTraceImages', () {
    test(
        'externalizes inline base64 images in older tool messages while keeping recent ones intact',
        () {
      const b64 = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB';
      final messages = <Map<String, dynamic>>[
        {'role': 'user', 'content': 'build motion poster'},
        {'role': 'assistant', 'content': 'step 1'},
        {
          'role': 'tool',
          'tool_call_id': 'call_1',
          'content': jsonEncode({
            'success': true,
            'artifactPath': 'renders/r1.png',
            'preview': b64,
          }),
        },
        {'role': 'assistant', 'content': 'step 2'},
        {
          'role': 'tool',
          'tool_call_id': 'call_2',
          'content': [
            {'type': 'text', 'text': 'frame 2'},
            {
              'type': 'image_url',
              'image_url': {'url': b64},
            },
            {
              'type': 'image_url',
              'image_url': {'url': 'https://example.com/keep.png'},
            },
          ],
        },
        {'role': 'assistant', 'content': 'step 3'},
        {
          'role': 'tool',
          'tool_call_id': 'call_3',
          'content': jsonEncode({'preview': b64}),
        },
        {'role': 'assistant', 'content': 'step 4'},
        {
          'role': 'tool',
          'tool_call_id': 'call_4',
          'content': [
            {
              'type': 'image_url',
              'image_url': {'url': b64},
            },
          ],
        },
      ];

      final projected = externalizeOldTraceImages(
        messages,
      );

      // Prefix order and length strictly preserved.
      expect(projected.length, messages.length);
      for (var i = 0; i < messages.length; i++) {
        expect(projected[i]['role'], messages[i]['role']);
        expect(projected[i]['tool_call_id'], messages[i]['tool_call_id']);
      }

      // Older tool messages (call_1 & call_2) externalized.
      expect(
        projected[2]['content'].toString(),
        contains('[externalized_image: renders/r1.png]'),
      );
      expect(projected[2]['content'].toString(), isNot(contains('base64,')));

      final call2Blocks = projected[4]['content'] as List;
      expect(call2Blocks[1], {
        'type': 'text',
        'text': '[externalized_image: call_2_img_1]',
      });
      // Non-base64 https image_url stays untouched.
      expect((call2Blocks[2] as Map)['type'], 'image_url');

      // Recent 2 tool messages (call_3 & call_4) preserved intact.
      expect(projected[6]['content'].toString(), contains(b64));
      final call4Blocks = projected[8]['content'] as List;
      expect((call4Blocks.single as Map)['type'], 'image_url');

      // Original input messages are never mutated.
      expect(messages[2]['content'].toString(), contains(b64));
    });
  });

  group('compactTruncatedArguments', () {
    test('leaves valid concise JSON arguments untouched', () {
      const raw =
          '{"path":"index.html","content":"<!doctype html><h1>Hi</h1>","overwrite":true}';
      final result = compactTruncatedArguments(raw, finishReason: 'tool_calls');

      expect(result.wasCompacted, false);
      expect(result.compactedArguments, raw);
      expect(result.reason, isNull);
      expect(result.recoveryHint, isNull);
    });

    test('detects single-character repetition runs (>= 32 chars)', () {
      final raw =
          '{"path":"index.html","content":"<div>ok</div>${'a' * 48}"}';
      final result = compactTruncatedArguments(raw);

      expect(result.wasCompacted, true);
      expect(result.reason, 'single_char_repetition');
      expect(result.compactedArguments, isNot(contains('a' * 32)));
      expect(result.compactedArguments, contains('index.html'));
      expect(result.recoveryHint, contains('apply_patch'));
      expect(jsonDecode(result.compactedArguments), isA<Map<String, dynamic>>());
    });

    test('detects identical-line repetition (>= 8 repeats, raw and JSON-escaped)',
        () {
      final escapedLines =
          List.filled(10, '<div class="bar"></div>').join(r'\n');
      final rawEscaped =
          '{"path":"motion.html","content":"<html>\\n$escapedLines"}';
      final escapedResult = compactTruncatedArguments(rawEscaped);

      expect(escapedResult.wasCompacted, true);
      expect(escapedResult.reason, 'repeated_lines');
      expect(escapedResult.compactedArguments.length, lessThan(rawEscaped.length));
      expect(escapedResult.recoveryHint, contains('apply_patch'));

      final rawNewlines = List.filled(9, 'repeat line content').join('\n');
      final newlineResult = compactTruncatedArguments(rawNewlines);
      expect(newlineResult.wasCompacted, true);
      expect(newlineResult.reason, 'repeated_lines');
    });

    test('detects truncated/unclosed JSON when finishReason is length or parse fails',
        () {
      const unclosed =
          '{"path":"index.html","content":"<!doctype html><body>halfway';
      final parsedFail = compactTruncatedArguments(unclosed);
      expect(parsedFail.wasCompacted, true);
      expect(parsedFail.reason, 'truncated_json');
      expect(parsedFail.recoveryHint, contains('apply_patch'));
      expect(jsonDecode(parsedFail.compactedArguments)['path'], 'index.html');

      final lengthCutoff =
          compactTruncatedArguments(unclosed, finishReason: 'length');
      expect(lengthCutoff.wasCompacted, true);
      expect(lengthCutoff.reason, 'length_truncated');
      expect(lengthCutoff.recoveryHint, contains('write_file'));
    });
  });

  group('adapter wiring for render_motion & truncated argument compaction', () {
    test('maps render_motion tool call to MobileCodeAction.renderMotion', () {
      final adapter = OpenAiCompatibleToolCallAdapter(
        profile: ToolCallProviderProfile.detect(
          'https://api.deepseek.com',
          'deepseek-v4-pro',
        ),
      );
      final schema = adapter.toActionSchema(const ProviderToolCall(
        id: 'call_rm',
        name: 'render_motion',
        arguments: {
          'path': 'poster/index.html',
          'html': '',
          'format': 'mp4',
          'viewport_width': 1920,
          'viewport_height': 1080,
          'fps': 30,
          'quality': 'looks',
          'composition': 'main',
          'verify': true,
        },
      ))!;

      expect(schema.actionName, MobileCodeAction.renderMotion);
      expect(schema.params['path'], 'poster/index.html');
      expect(schema.params['format'], 'mp4');
      expect(schema.params['viewportWidth'], 1920);
      expect(schema.params['viewportHeight'], 1080);
      expect(schema.params['fps'], 30);
      expect(schema.params['quality'], 'looks');
      expect(schema.params['composition'], 'main');
      expect(schema.params['verify'], true);
    });

    test(
        'parseChatCompletion and stream assembler compact degenerate tool arguments and emit truncationHint',
        () {
      final adapter = OpenAiCompatibleToolCallAdapter(
        profile: ToolCallProviderProfile.detect(
          'https://api.deepseek.com',
          'deepseek-v4-pro',
        ),
      );
      final degenerateArgs =
          '{"path":"index.html","content":"<div>hi</div>${'x' * 80}';

      final parsed = adapter.parseChatCompletion({
        'choices': [
          {
            'finish_reason': 'length',
            'message': {
              'role': 'assistant',
              'content': '',
              'tool_calls': [
                {
                  'id': 'call_trunc',
                  'type': 'function',
                  'function': {
                    'name': 'write_file',
                    'arguments': degenerateArgs,
                  },
                },
              ],
            },
          },
        ],
      });

      final call = parsed.toolCalls.single;
      expect(call.truncationHint, isNotNull);
      expect(call.truncationHint, contains('apply_patch'));
      expect(call.compactedArguments, isNotNull);
      expect(call.compactedArguments, isNot(contains('x' * 32)));

      final historyMsg = adapter.assistantToolCallMessage(parsed);
      final historyToolArgs =
          ((historyMsg['tool_calls'] as List).single as Map)['function']
              ['arguments'] as String;
      expect(historyToolArgs, isNot(contains('x' * 32)));
      expect(jsonDecode(historyToolArgs), isA<Map<String, dynamic>>());

      // Verify stream assembler propagates finish_reason and compacts too.
      final assembler = OpenAiToolCallStreamAssembler()
        ..addChunk({
          'choices': [
            {
              'delta': {
                'tool_calls': [
                  {
                    'index': 0,
                    'id': 'call_stream_trunc',
                    'function': {
                      'name': 'write_file',
                      'arguments': '{"path":"a.html","content":"hello',
                    },
                  },
                ],
              },
              'finish_reason': 'length',
            },
          ],
        });
      final streamedCalls = assembler.finish();
      expect(assembler.finishReason, 'length');
      expect(streamedCalls.single.truncationHint, isNotNull);
      expect(streamedCalls.single.compactedArguments, isNotNull);
    });
  });

  group('prompt hint helpers', () {
    test('builds actionable readonly streak and submission reserve hints', () {
      final readonlyHint = buildReadonlyStreakHint(3);
      expect(readonlyHint, contains('3 consecutive read-only'));
      expect(readonlyHint, contains('write_file'));
      expect(readonlyHint, contains('render_motion'));

      final reserveHint = buildSubmissionReserveHint(
        round: 5,
        maxRounds: 6,
        renderStale: true,
      );
      expect(reserveHint, contains('round 5 of 6'));
      expect(reserveHint, contains('render_motion'));
      expect(reserveHint, contains('report_result'));
    });
  });
}
