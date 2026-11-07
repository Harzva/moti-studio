import { mkdtemp, writeFile, chmod, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createServer } from 'node:http';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { PROTOCOL } from '../lib/bridge.js';

export const repository = { nameWithOwner: 'example/sample',
  url: 'https://github.com/example/sample', isPrivate: true, description: 'Fixture only' };
export const result = (requestId, status = 'succeeded', extra = {}) => ({
  protocol: PROTOCOL, requestId, status,
  repositories: status === 'succeeded' ? [repository] : [], ...extra,
});

export async function fixture(t, handler = ({ body, res }) => {
  res.end(JSON.stringify(result(body.requestId)));
}) {
  const directory = await mkdtemp(join(tmpdir(), 'mobilecode-clihub-test-'));
  await chmod(directory, 0o700);
  const calls = [];
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const body = JSON.parse(Buffer.concat(chunks).toString());
    const call = { req, res, body };
    calls.push(call);
    res.setHeader('content-type', 'application/json');
    handler(call);
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const connectionFile = join(directory, 'connection.json');
  const descriptor = { protocol: PROTOCOL,
    baseUrl: `http://127.0.0.1:${server.address().port}`, token: randomBytes(32).toString('base64url') };
  const save = async (value = descriptor) => {
    await writeFile(connectionFile, JSON.stringify(value), { mode: 0o600 });
    await chmod(connectionFile, 0o600);
  };
  await save();
  t.after(async () => {
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
    await rm(directory, { recursive: true, force: true });
  });
  return { directory, server, calls, connectionFile, descriptor, save };
}

export function deferred() {
  let resolve;
  const promise = new Promise((done) => { resolve = done; });
  return { promise, resolve };
}
