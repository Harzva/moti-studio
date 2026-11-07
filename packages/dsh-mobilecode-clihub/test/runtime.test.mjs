import test from 'node:test';
import assert from 'node:assert/strict';
import { Context } from '@deepseek-ai/cordis';
import SystemPrompt from '@deepseek-ai/dsh-system-prompt';
import ToolRuntime from '@deepseek-ai/dsh-tools';
import * as Plugin from '../lib/index.js';
import { fixture, deferred, result } from './fixtures.mjs';

const TOOL = 'mobilecode_github_repo_list';
async function mount(t, config = {}) {
  const ctx = new Context();
  const prompt = await ctx.plugin(SystemPrompt);
  const tools = await ctx.plugin(ToolRuntime);
  const fiber = await ctx.plugin(Plugin, config);
  t.after(async () => {
    await fiber.dispose();
    await tools.dispose();
    await prompt.dispose();
  });
  let id = 0;
  const call = (args, signal = new AbortController().signal) => ctx.tools.execute({
    signal, callId: `test-${++id}`, name: TOOL, arguments: args,
  });
  return { ctx, fiber, call };
}

test('real Cordis defaults disabled; tools hard dependency waits without mounting', async (t) => {
  const disabled = await mount(t);
  assert.equal(disabled.ctx.tools.get(TOOL), undefined);
  const ctx = new Context();
  const fiber = ctx.plugin(Plugin, { connectionFile: '/fixture-only/connection.json' });
  // Awaiting a missing hard dependency can remain pending; inspect its state
  // without inventing a tools service or bypassing dependency ownership.
  assert.equal(ctx.get('tools'), undefined);
  await fiber.dispose();
});

test('real tool runtime validates arguments, canonical value and separate render output', async (t) => {
  const f = await fixture(t);
  const { ctx, call } = await mount(t, { connectionFile: f.connectionFile });
  const schema = ctx.tools.schemas().find((entry) => entry.name === TOOL);
  assert.deepEqual(schema.parameters.required, ['limit']);
  assert.equal(schema.parameters.properties.limit.type, 'integer');
  assert.deepEqual(Object.keys(schema.parameters.properties), ['limit']);
  assert.match(schema.description, /private repository metadata/);
  assert.match(schema.description, /approval on the phone/);
  const successful = await call({ limit: 1 });
  assert.equal(successful.isError, false);
  assert.equal(successful.value.status, 'succeeded');
  assert.equal(successful.value.repositories[0].isPrivate, true);
  assert.match(successful.content[0].text, /untrusted data/);
  assert.ok(!Array.isArray(successful.value));
  assert.ok(!JSON.stringify(successful).includes(f.descriptor.token));
  assert.ok(!JSON.stringify(successful).includes(f.connectionFile));
  for (const args of [{}, { limit: '1' }, { limit: 1.5 }, { limit: 0 }, { limit: 21 },
    { limit: 1, approved: true }, { limit: 1, token: 'fixture-only' }]) {
    const invalid = await call(args);
    assert.equal(invalid.isError, true);
  }
  assert.equal(f.calls.length, 1, 'invalid calls never reach the phone');
});

test('real output schema requires every canonical field and rejects missing fields', async (t) => {
  const f = await fixture(t);
  const { ctx } = await mount(t, { connectionFile: f.connectionFile });
  const definition = ctx.tools.get(TOOL);
  assert.deepEqual(definition.output.schema.required,
    ['protocol', 'requestId', 'status', 'repositories']);
  assert.deepEqual(definition.output.schema.properties.repositories.items.required,
    ['nameWithOwner', 'url', 'isPrivate', 'description']);
  // Register a separate fixture definition with the exact actual plugin output
  // contract. The plugin definition remains immutable after registration.
  const invalidName = 'fixture_missing_output';
  const dispose = ctx.tools.register({ ...definition, name: invalidName,
    execute: async () => ({ status: 'succeeded' }) });
  t.after(dispose);
  const invalid = await ctx.tools.execute({ name: invalidName, callId: 'invalid-output',
    arguments: { limit: 1 }, signal: new AbortController().signal });
  assert.equal(invalid.isError, true);
  assert.equal(invalid.value, undefined);
});

test('real guard denial bypasses transport; allow resumes normal execution', async (t) => {
  const f = await fixture(t);
  const { ctx, call } = await mount(t, { connectionFile: f.connectionFile });
  const removeGuard = ctx.tools.guard((exec) => exec.name === TOOL ? 'Fixture policy denied' : undefined);
  const denied = await call({ limit: 1 });
  assert.equal(denied.isError, true);
  assert.equal(f.calls.length, 0);
  removeGuard();
  const allowed = await call({ limit: 1 });
  assert.equal(allowed.isError, false);
  assert.equal(f.calls.length, 1);
});

test('real phone denial is a canonical domain outcome, not an infrastructure throw', async (t) => {
  const f = await fixture(t, ({ body, res }) => {
    res.end(JSON.stringify(result(body.requestId, 'denied', { failureKind: 'approvalDenied' })));
  });
  const { call } = await mount(t, { connectionFile: f.connectionFile });
  const denied = await call({ limit: 1 });
  assert.equal(denied.isError, false);
  assert.equal(denied.value.status, 'denied');
  assert.deepEqual(denied.value.repositories, []);
});

test('real missing descriptor fails locally without leaking configured path', async (t) => {
  const privatePath = '/fixture-only/secret/connection.json';
  const { ctx, call } = await mount(t, { connectionFile: privatePath });
  assert.ok(ctx.tools.get(TOOL));
  const missing = await call({ limit: 1 });
  assert.equal(missing.isError, true);
  assert.ok(!JSON.stringify(missing).includes(privatePath));
  assert.match(missing.content[0].text, /connection_unavailable/);
});

for (const mode of ['signal', 'unload']) {
  test(`real ${mode} cancels in-flight request and unload removes owned registration`, async (t) => {
    const started = deferred();
    const f = await fixture(t, ({ req, body, res }) => {
      if (req.url === '/v1/github/repos') started.resolve();
      else res.end(JSON.stringify(result(body.requestId, 'cancelled')));
    });
    const { ctx, fiber, call } = await mount(t, { connectionFile: f.connectionFile });
    const controller = new AbortController();
    const pending = call({ limit: 1 }, controller.signal);
    await started.promise;
    if (mode === 'signal') controller.abort();
    else await fiber.dispose();
    assert.equal((await pending).isError, true);
    assert.deepEqual(f.calls.map(({ req }) => req.url), ['/v1/github/repos', '/v1/cancel']);
    await fiber.dispose();
    assert.equal(ctx.tools.get(TOOL), undefined);
    const reloaded = await ctx.plugin(Plugin, { connectionFile: f.connectionFile });
    assert.equal(ctx.tools.schemas().filter((entry) => entry.name === TOOL).length, 1);
    await reloaded.dispose();
    assert.equal(ctx.tools.get(TOOL), undefined);
  });
}
