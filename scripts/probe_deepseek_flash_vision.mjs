#!/usr/bin/env node

import crypto from 'node:crypto';
import { pathToFileURL } from 'node:url';

export const defaultVisionModel = 'deepseek-v4-flash-vision-exp';
const maxResponseBytes = 1024 * 1024;
const syntheticPng =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

function safeEndpoint(baseUrl) {
  let parsed;
  try {
    parsed = new URL(String(baseUrl || '').trim());
  } catch {
    return null;
  }
  const loopback = ['localhost', '127.0.0.1', '::1'].includes(
    parsed.hostname.toLowerCase(),
  );
  if (parsed.protocol !== 'https:' && !(parsed.protocol === 'http:' && loopback)) {
    return null;
  }
  const normalizedPath = parsed.pathname.replace(/\/+$/, '');
  parsed.pathname = normalizedPath.endsWith('/chat/completions')
    ? normalizedPath
    : `${normalizedPath}/chat/completions`;
  parsed.search = '';
  parsed.hash = '';
  return parsed;
}

function safeCode(value) {
  const candidate = typeof value === 'string' ? value.trim() : '';
  return /^[A-Za-z0-9._:-]{1,80}$/.test(candidate) ? candidate : null;
}

function assistantContent(body) {
  const content = body?.choices?.[0]?.message?.content;
  if (typeof content === 'string') return content.trim();
  if (!Array.isArray(content)) return '';
  return content
    .map((part) => (part && typeof part.text === 'string' ? part.text : ''))
    .filter(Boolean)
    .join('\n')
    .trim();
}

async function boundedResponseText(response) {
  const declaredLength = Number(response.headers?.get?.('content-length'));
  if (Number.isFinite(declaredLength) && declaredLength > maxResponseBytes) {
    return { text: null, oversized: true };
  }
  if (!response.body?.getReader) {
    const text = await response.text();
    return Buffer.byteLength(text, 'utf8') > maxResponseBytes
      ? { text: null, oversized: true }
      : { text, oversized: false };
  }

  const reader = response.body.getReader();
  const chunks = [];
  let totalBytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      totalBytes += value.byteLength;
      if (totalBytes > maxResponseBytes) {
        await reader.cancel();
        return { text: null, oversized: true };
      }
      chunks.push(Buffer.from(value));
    }
  } finally {
    reader.releaseLock();
  }
  return {
    text: Buffer.concat(chunks, totalBytes).toString('utf8'),
    oversized: false,
  };
}

function structuredObservation(content) {
  if (!content) return null;
  const candidate = content
    .replace(/^```(?:json)?\s*/i, '')
    .replace(/\s*```$/, '')
    .trim();
  let decoded;
  try {
    decoded = JSON.parse(candidate);
  } catch {
    return null;
  }
  if (!decoded || typeof decoded !== 'object' || Array.isArray(decoded)) return null;
  if (
    typeof decoded.summary !== 'string' ||
    !Array.isArray(decoded.objects) ||
    !Array.isArray(decoded.visibleText) ||
    !Array.isArray(decoded.warnings) ||
    typeof decoded.confidence !== 'number'
  ) {
    return null;
  }
  return decoded;
}

function requestBody(model) {
  return {
    model,
    messages: [
      {
        role: 'system',
        content:
          'Return only one JSON object with summary, objects, visibleText, warnings, and confidence. Never propose actions.',
      },
      {
        role: 'user',
        content: [
          {
            type: 'text',
            text: 'Describe this synthetic one-pixel image as bounded visual facts.',
          },
          {
            type: 'image_url',
            image_url: { url: `data:image/png;base64,${syntheticPng}` },
          },
        ],
      },
    ],
    thinking: { type: 'disabled' },
    max_tokens: 256,
    temperature: 0,
    stream: false,
  };
}

function baseReport(model) {
  return {
    schema: 'mobilecode.deepseek_vision_probe.v1',
    modelRequested: model,
    requestMedia: 'synthetic_1x1_png',
    toolsSent: false,
    stream: false,
    rawRequestOmitted: true,
    rawResponseOmitted: true,
    credentialsOmitted: true,
    pathsOmitted: true,
  };
}

export async function probeDeepSeekFlashVision({
  apiKey,
  baseUrl = 'https://api.deepseek.com',
  model = defaultVisionModel,
  timeoutMs = 30_000,
  dryRun = false,
  fetchImpl = globalThis.fetch,
} = {}) {
  const endpoint = safeEndpoint(baseUrl);
  const normalizedModel = safeCode(model);
  if (
    !endpoint ||
    !normalizedModel ||
    !Number.isInteger(timeoutMs) ||
    timeoutMs < 1000 ||
    timeoutMs > 120_000
  ) {
    return {
      exitCode: 2,
      report: {
        ...baseReport(normalizedModel || 'invalid_model'),
        status: 'configuration_error',
      },
    };
  }
  if (dryRun) {
    return {
      exitCode: 0,
      report: {
        ...baseReport(normalizedModel),
        status: 'dry_run',
        endpointPolicy: endpoint.protocol === 'https:' ? 'https' : 'loopback_http',
      },
    };
  }
  const credential = typeof apiKey === 'string' ? apiKey.trim() : '';
  if (!credential || /[\r\n]/.test(credential)) {
    return {
      exitCode: 2,
      report: { ...baseReport(normalizedModel), status: 'credential_unavailable' },
    };
  }

  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const response = await fetchImpl(endpoint, {
      method: 'POST',
      redirect: 'error',
      signal: controller.signal,
      headers: {
        authorization: `Bearer ${credential}`,
        'content-type': 'application/json',
      },
      body: JSON.stringify(requestBody(normalizedModel)),
    });
    const responsePayload = await boundedResponseText(response);
    const raw = responsePayload.text;
    let body = null;
    if (raw !== null) {
      try {
        body = JSON.parse(raw);
      } catch {
        // Malformed response remains omitted from the report.
      }
    }
    if (!response.ok) {
      return {
        exitCode: 3,
        report: {
          ...baseReport(normalizedModel),
          status: 'provider_rejected',
          httpStatus: response.status,
          errorCode: safeCode(body?.error?.code || body?.error?.type),
          responseOversized: responsePayload.oversized,
        },
      };
    }

    const content = assistantContent(body);
    const observation = structuredObservation(content);
    if (!observation) {
      return {
        exitCode: 4,
        report: {
          ...baseReport(normalizedModel),
          status: 'invalid_structured_response',
          httpStatus: response.status,
          responseModel: safeCode(body?.model),
          responseOversized: responsePayload.oversized,
          contentDigest: content
            ? crypto.createHash('sha256').update(content).digest('hex')
            : null,
        },
      };
    }
    return {
      exitCode: 0,
      report: {
        ...baseReport(normalizedModel),
        status: 'passed',
        httpStatus: response.status,
        responseModel: safeCode(body?.model),
        structuredJson: true,
        contentDigest: crypto.createHash('sha256').update(content).digest('hex'),
        objectCount: observation.objects.length,
        visibleTextCount: observation.visibleText.length,
        warningCount: observation.warnings.length,
      },
    };
  } catch (error) {
    return {
      exitCode: 5,
      report: {
        ...baseReport(normalizedModel),
        status: error?.name === 'AbortError' ? 'timeout' : 'transport_error',
      },
    };
  } finally {
    clearTimeout(timeout);
  }
}

function parseArgs(argv) {
  const options = {};
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === '--dry-run') {
      options.dryRun = true;
      continue;
    }
    if (arg === '--base-url' || arg === '--model' || arg === '--timeout-ms') {
      const value = argv[index + 1];
      if (!value) return null;
      index += 1;
      if (arg === '--base-url') options.baseUrl = value;
      if (arg === '--model') options.model = value;
      if (arg === '--timeout-ms') options.timeoutMs = Number(value);
      continue;
    }
    return null;
  }
  return options;
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  if (!options) {
    process.stdout.write(
      `${JSON.stringify({ schema: 'mobilecode.deepseek_vision_probe.v1', status: 'invalid_arguments' })}\n`,
    );
    process.exitCode = 2;
    return;
  }
  const result = await probeDeepSeekFlashVision({
    ...options,
    apiKey: process.env.DEEPSEEK_API_KEY,
  });
  process.stdout.write(`${JSON.stringify(result.report)}\n`);
  process.exitCode = result.exitCode;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await main();
}
