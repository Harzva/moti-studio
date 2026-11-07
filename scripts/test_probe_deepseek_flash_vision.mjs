import assert from 'node:assert/strict';
import test from 'node:test';

import {
  defaultVisionModel,
  probeDeepSeekFlashVision,
} from './probe_deepseek_flash_vision.mjs';

test('probe validates structured vision without returning raw content', async () => {
  let captured;
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    fetchImpl: async (url, options) => {
      captured = { url: url.toString(), options };
      return new Response(
        JSON.stringify({
          model: defaultVisionModel,
          choices: [
            {
              message: {
                content: JSON.stringify({
                  summary: 'SENSITIVE SYNTHETIC RESPONSE',
                  objects: [{ label: 'pixel' }],
                  visibleText: ['SENSITIVE TEXT'],
                  warnings: [],
                  confidence: 1,
                }),
              },
            },
          ],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      );
    },
  });

  assert.equal(result.exitCode, 0);
  assert.equal(result.report.status, 'passed');
  assert.equal(result.report.structuredJson, true);
  assert.equal(result.report.contentDigest.length, 64);
  assert.equal(result.report.objectCount, 1);
  const report = JSON.stringify(result.report);
  assert.doesNotMatch(report, /SENSITIVE/);
  assert.doesNotMatch(report, /probe-test-placeholder/);
  assert.doesNotMatch(report, /data:image/);
  assert.equal(captured.url, 'https://api.deepseek.com/chat/completions');
  assert.equal(
    captured.options.headers.authorization,
    'Bearer probe-test-placeholder',
  );
  const request = JSON.parse(captured.options.body);
  assert.equal(request.model, defaultVisionModel);
  assert.equal(request.stream, false);
  assert.equal('tools' in request, false);
});

test('probe reports provider rejection without error message body', async () => {
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    fetchImpl: async () =>
      new Response(
        JSON.stringify({
          error: {
            code: 'invalid_request_error',
            message: 'SENSITIVE PROVIDER DETAIL',
          },
        }),
        { status: 402, headers: { 'content-type': 'application/json' } },
      ),
  });

  assert.equal(result.exitCode, 3);
  assert.equal(result.report.status, 'provider_rejected');
  assert.equal(result.report.httpStatus, 402);
  assert.equal(result.report.errorCode, 'invalid_request_error');
  assert.doesNotMatch(JSON.stringify(result.report), /SENSITIVE/);
});

test('probe fails closed on malformed successful response', async () => {
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    fetchImpl: async () =>
      new Response(JSON.stringify({ choices: [] }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      }),
  });

  assert.equal(result.exitCode, 4);
  assert.equal(result.report.status, 'invalid_structured_response');
  assert.equal(result.report.contentDigest, null);
});

test('dry run needs no credential and performs no network I/O', async () => {
  let fetchCalls = 0;
  const result = await probeDeepSeekFlashVision({
    dryRun: true,
    fetchImpl: async () => {
      fetchCalls += 1;
      throw new Error('unexpected network');
    },
  });

  assert.equal(result.exitCode, 0);
  assert.equal(result.report.status, 'dry_run');
  assert.equal(fetchCalls, 0);
});

test('probe rejects non-HTTPS non-loopback endpoint before network I/O', async () => {
  let fetchCalls = 0;
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    baseUrl: 'http://relay.invalid',
    fetchImpl: async () => {
      fetchCalls += 1;
      throw new Error('unexpected network');
    },
  });

  assert.equal(result.exitCode, 2);
  assert.equal(result.report.status, 'configuration_error');
  assert.equal(fetchCalls, 0);
});

test('probe omits an unsafe model value from its report', async () => {
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    model: '/private/path/that-must-not-be-reported',
  });

  assert.equal(result.exitCode, 2);
  assert.equal(result.report.status, 'configuration_error');
  assert.equal(result.report.modelRequested, 'invalid_model');
  assert.doesNotMatch(
    JSON.stringify(result.report),
    /\/private\/path\/that-must-not-be-reported/,
  );
});

test('probe fails closed before retaining an oversized response', async () => {
  const result = await probeDeepSeekFlashVision({
    apiKey: 'probe-test-placeholder',
    fetchImpl: async () => new Response('x'.repeat(1024 * 1024 + 1)),
  });

  assert.equal(result.exitCode, 4);
  assert.equal(result.report.status, 'invalid_structured_response');
  assert.equal(result.report.responseOversized, true);
  assert.equal(result.report.contentDigest, null);
});
