import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { Context } from '@deepseek-ai/cordis';
import Include from '@deepseek-ai/cordis-plugin-include';
import Loader from '@deepseek-ai/cordis-plugin-loader';
import { fixture } from './fixtures.mjs';

const TOOL = 'mobilecode_github_repo_list';

test('real Loader+Include YAML cold start, disable-only recovery, dump and fresh remount', async (t) => {
  const f = await fixture(t);
  const configFile = join(f.directory, 'isolated.cordis.yml');
  const pluginUrl = new URL('../lib/index.js', import.meta.url).href;
  const yaml = [
    '- id: fixture-system-prompt',
    `  name: ${JSON.stringify(import.meta.resolve('@deepseek-ai/dsh-system-prompt'))}`,
    '- id: fixture-tools',
    `  name: ${JSON.stringify(import.meta.resolve('@deepseek-ai/dsh-tools'))}`,
    '- id: mobilecode-clihub-isolated',
    `  name: ${JSON.stringify(pluginUrl)}`,
    '  config:',
    `    connectionFile: ${JSON.stringify(f.connectionFile)}`,
    '',
  ].join('\n');
  await writeFile(configFile, yaml, { mode: 0o600 });
  const manifest = JSON.parse(await readFile(new URL('../package.json', import.meta.url)));
  assert.equal(manifest.name, 'dsh-mobilecode-clihub');
  assert.equal(manifest.version, '0.1.0');

  async function coldStart() {
    const ctx = new Context();
    t.after(() => ctx.fiber.dispose());
    await ctx.plugin(Loader);
    ctx.loader.builtins.include = Include;
    const includeId = await ctx.loader.create({ name: 'cordis:include',
      config: { path: pathToFileURL(configFile).href, enableLogs: false } });
    await ctx.loader.await();
    const schema = ctx.tools.schemas().find((entry) => entry.name === TOOL);
    assert.equal(schema.parameters.properties.limit.type, 'integer');
    assert.deepEqual(schema.parameters.required, ['limit']);
    assert.equal(ctx.tools.schemas().filter((entry) => entry.name === TOOL).length, 1);
    return { ctx, includeId };
  }

  const { ctx, includeId } = await coldStart();
  const tools = ctx.tools;
  const pluginId = `${includeId}:mobilecode-clihub-isolated`;
  const subtree = ctx.loader.resolve(includeId).subtree;
  assert.deepEqual(subtree.root.data.map((entry) => entry.id),
    ['fixture-system-prompt', 'fixture-tools', 'mobilecode-clihub-isolated']);

  // The exact loader mutation targets only this optional row. Core tools stay.
  await ctx.loader.update(pluginId, { disabled: true });
  await ctx.loader.await();
  assert.ok(ctx.get('tools'), 'core tool runtime survives disabling the optional row');
  assert.equal(ctx.tools.get(TOOL), undefined);
  await ctx.loader.update(pluginId, { disabled: false });
  await ctx.loader.await();
  assert.equal(ctx.tools.schemas().filter((entry) => entry.name === TOOL).length, 1);

  // Include flushes its own YAML serialization on stop. No private config is
  // printed or persisted outside the self-created temporary test directory.
  await ctx.fiber.dispose();
  assert.equal(tools.get(TOOL), undefined);
  const dumped = await readFile(configFile, 'utf8');
  assert.match(dumped, /id: mobilecode-clihub-isolated/);
  assert.match(dumped, /disabled: false/);
  assert.ok(!dumped.includes(f.descriptor.token));

  // Read the serialized YAML using a fresh real Loader, not an in-memory mock.
  const remounted = await coldStart();
  const freshTools = remounted.ctx.tools;
  await remounted.ctx.fiber.dispose();
  assert.equal(freshTools.get(TOOL), undefined);
  assert.equal(f.calls.length, 0, 'loading a profile never sends a phone request');
});
