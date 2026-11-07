import { readFile, readdir, stat } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { resolve, extname, relative } from 'node:path';
import { spawnSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const failures = [];
const manifest = JSON.parse(await readFile(resolve(root, 'package.json'), 'utf8'));
const expect = (value, message) => { if (!value) failures.push(message); };
expect(manifest.name === 'dsh-mobilecode-clihub' && manifest.version === '0.1.0', 'package identity');
expect(manifest.type === 'module' && manifest.exports['.'] === './lib/index.js', 'built ESM Host entry');
expect(!manifest.dsh?.client && !manifest.exports['./client'], 'Host-only contract');
expect(!manifest.scripts.build && !manifest.scripts.prepare, 'no source build/install hook');
expect(manifest.engines.node === '^22.19.0 || >=24', 'Node baseline');
for (const [name, version] of Object.entries({
  '@deepseek-ai/cordis': '4.0.1', '@deepseek-ai/dsh-tools': '0.1.1-rc.2',
  '@deepseek-ai/schemastery': '3.18.1',
})) {
  expect(manifest.peerDependencies[name] === version, `exact peer ${name}`);
  expect(manifest.devDependencies[name] === version, `matching dev peer ${name}`);
}
expect(manifest.devDependencies['@deepseek-ai/cordis-plugin-loader'] === '1.0.2', 'Loader test baseline');
expect(manifest.devDependencies['@deepseek-ai/cordis-plugin-include'] === '1.0.6', 'Include test baseline');
for (const entry of ['lib/index.js', 'lib/bridge.js', 'README.md']) {
  expect(await stat(resolve(root, entry)).then((s) => s.isFile()).catch(() => false), `missing ${entry}`);
}
const secretPatterns = [
  /AKIA[0-9A-Z]{16}/, /sk-[A-Za-z0-9_-]{20,}/,
  /-----BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY-----/,
  /(?:api[_-]?key|access[_-]?token|client[_-]?secret)\s*[:=]\s*["'][^"']{8,}["']/i,
  /\/Users\/[A-Za-z0-9._-]+\//, /\/Volumes\/[A-Za-z0-9._ -]+\//,
  /[A-Za-z]:\\Users\\[^\\]+\\/,
];
async function walk(directory) {
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    if (['node_modules', '.git', 'coverage'].includes(entry.name)) continue;
    const path = resolve(directory, entry.name);
    if (entry.isSymbolicLink()) { failures.push('unexpected symlink'); continue; }
    if (entry.isDirectory()) { await walk(path); continue; }
    if (!['.js', '.mjs', '.json', '.md'].includes(extname(path))) continue;
    const content = await readFile(path, 'utf8');
    const label = relative(root, path);
    expect(!secretPatterns.some((pattern) => pattern.test(content)), `sensitive content in ${label}`);
    if (['.js', '.mjs'].includes(extname(path))) {
      const checked = spawnSync(process.execPath, ['--check', path], { stdio: 'pipe' });
      expect(checked.status === 0, `syntax ${label}`);
    }
  }
}
await walk(root);
if (failures.length) {
  for (const failure of failures) process.stderr.write(`FAIL: ${failure}\n`);
  process.exitCode = 1;
} else {
  process.stdout.write('MobileCode DSH Host package preflight passed.\n');
}
