import assert from 'node:assert/strict';
import test from 'node:test';

import worker from './mobilecode-token-relay-worker.js';

function visionBody(overrides = {}) {
  return {
    model: 'deepseek-v4-flash-vision-exp',
    messages: [
      { role: 'system', content: 'Return structured visual facts only.' },
      {
        role: 'user',
        content: [
          { type: 'text', text: 'Observe this synthetic image.' },
          {
            type: 'image_url',
            image_url: { url: 'data:image/png;base64,iVBORw0KGgo=' },
          },
        ],
      },
    ],
    thinking: { type: 'disabled' },
    max_tokens: 1024,
    temperature: 0,
    stream: false,
    ...overrides,
  };
}

function relayRequest(body, provider = 'deepSeekAuto') {
  return new Request('https://relay.invalid/v1/provider', {
    method: 'POST',
    headers: {
      authorization: 'Bearer relay-test-placeholder',
      'content-type': 'application/json',
      'x-mobilecode-provider': 'deepSeekAuto',
    },
    body: JSON.stringify({
      provider,
      flavor: 'openai',
      body,
    }),
  });
}

function capabilitiesRequest(token = 'relay-test-placeholder') {
  return new Request('https://relay.invalid/v1/capabilities', {
    method: 'POST',
    headers: {
      authorization: `Bearer ${token}`,
      'content-type': 'application/json',
    },
    body: '{}',
  });
}

const env = {
  MOBILECODE_RELAY_TOKEN: 'relay-test-placeholder',
  DEEPSEEK_API_KEY: 'provider-test-placeholder',
  DEEPSEEK_VISION_ENABLED: 'true',
};

test('capability document advertises only explicitly enabled vision', async () => {
  const unauthorized = await worker.fetch(
    capabilitiesRequest('wrong-placeholder'),
    env,
  );
  assert.equal(unauthorized.status, 401);

  const enabledResponse = await worker.fetch(capabilitiesRequest(), env);
  assert.equal(enabledResponse.status, 200);
  const enabled = await enabledResponse.json();
  assert.equal(enabled.schema, 'mobilecode.relay.capabilities.v1');
  assert.equal(enabled.providers.deepSeek.chat, true);
  assert.equal(enabled.providers.deepSeek.vision, true);
  assert.deepEqual(enabled.providers.deepSeek.visionModels, [
    'deepseek-v4-flash-vision-exp',
  ]);

  const disabledResponse = await worker.fetch(capabilitiesRequest(), {
    ...env,
    DEEPSEEK_VISION_ENABLED: 'false',
  });
  const disabled = await disabledResponse.json();
  assert.equal(disabled.providers.deepSeek.chat, true);
  assert.equal(disabled.providers.deepSeek.vision, false);
  assert.deepEqual(disabled.providers.deepSeek.visionModels, []);
});

test('managed relay accepts DeepSeek Auto vision as inference only', async () => {
  const originalFetch = globalThis.fetch;
  let capturedUrl;
  let capturedOptions;
  globalThis.fetch = async (url, options) => {
    capturedUrl = url;
    capturedOptions = options;
    return new Response(JSON.stringify({ choices: [] }), {
      status: 200,
      headers: { 'content-type': 'application/json' },
    });
  };
  try {
    const response = await worker.fetch(relayRequest(visionBody()), env);
    assert.equal(response.status, 200);
    assert.equal(capturedUrl, 'https://api.deepseek.com/chat/completions');
    assert.equal(
      capturedOptions.headers.authorization,
      'Bearer provider-test-placeholder',
    );
    const upstreamBody = JSON.parse(capturedOptions.body);
    assert.equal(upstreamBody.model, 'deepseek-v4-flash-vision-exp');
    assert.equal('tools' in upstreamBody, false);
    assert.equal(upstreamBody.stream, false);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('managed relay rejects tools on the vision model before upstream I/O', async () => {
  const originalFetch = globalThis.fetch;
  let upstreamCalls = 0;
  globalThis.fetch = async () => {
    upstreamCalls += 1;
    return new Response('{}');
  };
  try {
    const response = await worker.fetch(
      relayRequest(visionBody({ tools: [{ type: 'function' }] })),
      env,
    );
    assert.equal(response.status, 400);
    assert.equal(upstreamCalls, 0);
    assert.match((await response.json()).error, /unsupported fields/i);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('managed relay rejects streaming on the vision model', async () => {
  const originalFetch = globalThis.fetch;
  let upstreamCalls = 0;
  globalThis.fetch = async () => {
    upstreamCalls += 1;
    return new Response('{}');
  };
  try {
    const response = await worker.fetch(
      relayRequest(visionBody({ stream: true })),
      env,
    );
    assert.equal(response.status, 400);
    assert.equal(upstreamCalls, 0);
    assert.match((await response.json()).error, /non-streaming/i);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('managed relay rejects vision upstream I/O when deployment flag is off', async () => {
  const originalFetch = globalThis.fetch;
  let upstreamCalls = 0;
  globalThis.fetch = async () => {
    upstreamCalls += 1;
    return new Response('{}');
  };
  try {
    const response = await worker.fetch(relayRequest(visionBody()), {
      ...env,
      DEEPSEEK_VISION_ENABLED: 'false',
    });
    assert.equal(response.status, 403);
    assert.equal(upstreamCalls, 0);
    assert.match((await response.json()).error, /not enabled/i);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('managed relay rejects the vision model on a non-DeepSeek provider', async () => {
  const originalFetch = globalThis.fetch;
  let upstreamCalls = 0;
  globalThis.fetch = async () => {
    upstreamCalls += 1;
    return new Response('{}');
  };
  try {
    const response = await worker.fetch(relayRequest(visionBody(), 'mimo'), {
      ...env,
      MIMO_API_KEY: 'mimo-test-placeholder',
    });
    assert.equal(response.status, 400);
    assert.equal(upstreamCalls, 0);
    assert.match((await response.json()).error, /DeepSeek provider/i);
  } finally {
    globalThis.fetch = originalFetch;
  }
});

test('managed relay rejects a forged image MIME before upstream I/O', async () => {
  const originalFetch = globalThis.fetch;
  let upstreamCalls = 0;
  globalThis.fetch = async () => {
    upstreamCalls += 1;
    return new Response('{}');
  };
  try {
    const body = visionBody();
    body.messages[1].content[1].image_url.url =
      'data:image/jpeg;base64,iVBORw0KGgo=';
    const response = await worker.fetch(relayRequest(body), env);
    assert.equal(response.status, 400);
    assert.equal(upstreamCalls, 0);
    assert.match((await response.json()).error, /supported inline image/i);
  } finally {
    globalThis.fetch = originalFetch;
  }
});
