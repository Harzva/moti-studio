import test from 'node:test';
import assert from 'node:assert/strict';
import { chmod, writeFile, symlink, unlink, mkdir } from 'node:fs/promises';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { createServer } from 'node:http';
import { BridgeError, PROTOCOL, listRepositories, readConnection,
  validateArguments, validateResult } from '../lib/bridge.js';
import { fixture, result, repository, deferred } from './fixtures.mjs';

const call = (f, extra = {}) => listRepositories({ connectionFile: f.connectionFile,
  limit: 5, signal: new AbortController().signal, ...extra });
const code = (expected) => (error) => {
  assert.ok(error instanceof BridgeError);
  assert.equal(error.code, expected);
  assert.equal(error.message, `MobileCode CLI Hub: ${expected}`);
  assert.equal(error.cause, undefined);
  return true;
};

test('only limit integer 1..20 is accepted, never config, URL, credentials or approval', () => {
  for (const limit of [1, 20]) assert.equal(validateArguments({ limit }), limit);
  for (const args of [{}, null, [], { limit: 0 }, { limit: 21 }, { limit: 1.5 },
    { limit: '5' }, { limit: NaN }, { limit: Infinity }, { limit: 5, token: 'secret' },
    { limit: 5, connectionFile: 'private' }, { limit: 5, baseUrl: 'https://example.test' },
    { limit: 5, approved: true }, { limit: 5, command: 'anything' }]) {
    assert.throws(() => validateArguments(args), code('invalid_arguments'));
  }
});

test('descriptor is private, bounded, exact, regular, non-symlink and errors are sanitized', async (t) => {
  const f = await fixture(t);
  assert.equal((await readConnection(f.connectionFile)).port, f.server.address().port);
  for (const path of ['', 'relative.json', join(f.directory, 'missing')]) {
    await assert.rejects(readConnection(path), code('connection_unavailable'));
  }
  for (const mode of [0o644, 0o640, 0o601]) {
    await chmod(f.connectionFile, mode);
    await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  }
  await f.save();
  const alias = join(f.directory, 'alias.json');
  await symlink(f.connectionFile, alias);
  await assert.rejects(readConnection(alias), code('connection_unavailable'));
  await assert.rejects(readConnection(f.directory), code('connection_unavailable'));
  await writeFile(f.connectionFile, 'private-secret-' + 'x'.repeat(2048));
  await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  await writeFile(f.connectionFile, '{private-secret');
  await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  await writeFile(f.connectionFile, Buffer.from([0xff]));
  await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  await unlink(f.connectionFile);
  await mkdir(f.connectionFile);
  await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
});

test('descriptor rejects URL normalization, network, path, credential and token tricks', async (t) => {
  const f = await fixture(t);
  for (const baseUrl of ['https://127.0.0.1:1234', 'http://localhost:1234',
    'http://127.1:1234', 'http://2130706433:1234', 'http://0x7f000001:1234',
    'http://[::1]:1234', 'http://0.0.0.0:1234', 'http://192.168.1.1:1234',
    'http://127.0.0.1:1234/', 'http://127.0.0.1:1234/a', 'http://127.0.0.1:1234?x',
    'http://127.0.0.1:1234#x', 'http://user:password@127.0.0.1:1234',
    'http://127.0.0.1:0', 'http://127.0.0.1:65536', 'http://127.0.0.1:00123',
    ' http://127.0.0.1:1234', 'http://127.0.0.1:1234\n']) {
    await f.save({ ...f.descriptor, baseUrl });
    await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  }
  for (const value of [{ ...f.descriptor, extra: true }, { ...f.descriptor, protocol: 'v2' },
    { ...f.descriptor, token: 'secret' }, { ...f.descriptor, token: 'a'.repeat(43) },
    { ...f.descriptor, token: f.descriptor.token + '=' }, [], null]) {
    await f.save(value);
    await assert.rejects(readConnection(f.connectionFile), code('connection_unavailable'));
  }
  assert.equal(f.calls.length, 0);
});

test('real loopback transport sends one bounded capability request and rotates descriptor per call', async (t) => {
  const f = await fixture(t);
  const first = await call(f);
  assert.deepEqual(first.repositories, [repository]);
  const sent = f.calls[0];
  assert.deepEqual(Object.keys(sent.body).sort(), ['limit', 'protocol', 'requestId']);
  assert.match(sent.body.requestId, /^[a-f0-9-]{36}$/);
  assert.equal(sent.body.protocol, PROTOCOL);
  assert.equal(sent.body.limit, 5);
  assert.equal(sent.req.url, '/v1/github/repos');
  assert.equal(sent.req.method, 'POST');
  assert.equal(sent.req.headers.authorization, `Bearer ${f.descriptor.token}`);
  assert.equal(sent.req.headers.host, `127.0.0.1:${f.server.address().port}`);
  assert.equal(sent.req.headers.origin, undefined);
  const rotated = randomBytes(32).toString('base64url');
  await f.save({ ...f.descriptor, token: rotated });
  await call(f);
  assert.equal(f.calls[1].req.headers.authorization, `Bearer ${rotated}`);
  assert.notEqual(f.calls[0].body.requestId, f.calls[1].body.requestId);
});

test('non-success domain outcomes stay canonical and do not retry', async (t) => {
  for (const status of ['denied', 'cancelled', 'failed']) {
    const f = await fixture(t, ({ body, res }) => res.end(JSON.stringify(result(body.requestId, status,
      status === 'failed' ? { failureKind: 'authFailed' } : {}))));
    assert.equal((await call(f)).status, status);
    assert.equal(f.calls.length, 1);
  }
});

test('strict result validation rejects unsolicited or unsafe metadata', () => {
  const good = result('request-id');
  assert.deepEqual(validateResult(good, 'request-id', 1), good);
  for (const bad of [{ ...good, requestId: 'another' }, { ...good, protocol: 'v2' },
    { ...good, status: 'unknown' }, { ...good, status: 'failed' }, { ...good, extra: true },
    { ...good, failureKind: 'private-secret' }, { ...good, evidenceId: 'path/private' },
    { ...good, repositories: [repository, repository] },
    ...[
      { ...repository, extra: 'private' }, { ...repository, isPrivate: 'true' },
      { ...repository, description: null }, { ...repository, description: 'x'.repeat(501) },
      { ...repository, url: 'https://evil.test/example/sample' },
      { ...repository, url: repository.url + '?token=private' },
      { ...repository, url: 'https://user:password@github.com/example/sample' },
      { ...repository, url: 'https://github.com:443/example/sample' },
      { ...repository, url: 'https://github.com/../sample', nameWithOwner: '../sample' },
    ].map((row) => ({ ...good, repositories: [row] }))]) {
    assert.throws(() => validateResult(bad, 'request-id', 1), code('invalid_response'));
  }
});

test('HTTP failures, malformed/oversize JSON and response diagnostics cannot leak', async (t) => {
  for (const [status, body, expected] of [
    [401, '{"error":"unauthorized"}', 'unauthorized'],
    [409, '{"error":"busyOrReplayed"}', 'busyOrReplayed'],
    [500, '{"error":"private-secret"}', 'request_rejected'],
    [500, '{"error":"unauthorized","path":"private-secret"}', 'request_rejected'],
    [200, '{private-secret', 'invalid_response'],
    [200, '"' + 'private-secret'.repeat(6000) + '"', 'invalid_response'],
  ]) {
    const f = await fixture(t, ({ res }) => { res.statusCode = status; res.end(body); });
    await assert.rejects(call(f), code(expected));
    assert.deepEqual(f.calls.map(({ req }) => req.url), ['/v1/github/repos', '/v1/cancel']);
  }
});

test('redirects never receive credentials and proxy environment is ignored', async (t) => {
  let otherRequests = 0;
  const other = createServer((_req, res) => { otherRequests++; res.end('{}'); });
  other.listen(0, '127.0.0.1');
  await once(other, 'listening');
  t.after(() => other.close());
  const f = await fixture(t, ({ res }) => {
    res.statusCode = 307;
    res.setHeader('location', `http://127.0.0.1:${other.address().port}/leak`);
    res.end('{"error":"redirect"}');
  });
  const environment = ['HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NODE_USE_ENV_PROXY'];
  const previous = Object.fromEntries(environment.map((key) => [key, process.env[key]]));
  try {
    for (const key of environment) process.env[key] = key === 'NODE_USE_ENV_PROXY'
      ? '1' : `http://127.0.0.1:${other.address().port}`;
    await assert.rejects(call(f), code('request_rejected'));
    assert.equal(otherRequests, 0);
    assert.equal(f.calls.length, 2);
  } finally {
    for (const key of environment) {
      if (previous[key] === undefined) delete process.env[key];
      else process.env[key] = previous[key];
    }
  }
});

for (const cause of ['caller', 'owner', 'deadline']) {
  test(`${cause} cancellation uses independent auth request then aborts original once`, async (t) => {
    const started = deferred();
    let original;
    const f = await fixture(t, ({ req, res, body }) => {
      if (req.url === '/v1/github/repos') { original = res; started.resolve(); }
      else {
        assert.equal(original.destroyed, false, 'cancel reaches server before original is aborted');
        res.end(JSON.stringify(result(body.requestId, 'cancelled')));
      }
    });
    const caller = new AbortController();
    const owner = new AbortController();
    const promise = call(f, { signal: caller.signal, ownerSignal: owner.signal,
      deadlineMs: cause === 'deadline' ? 50 : 1000 });
    const rejected = assert.rejects(promise, code(cause === 'owner' ? 'owner_disposed'
      : cause === 'deadline' ? 'deadline_exceeded' : 'cancelled'));
    await started.promise;
    if (cause === 'caller') caller.abort();
    if (cause === 'owner') owner.abort();
    await rejected;
    assert.deepEqual(f.calls.map(({ req }) => req.url), ['/v1/github/repos', '/v1/cancel']);
    assert.deepEqual(f.calls[1].body, { protocol: PROTOCOL, requestId: f.calls[0].body.requestId });
    assert.equal(f.calls[1].req.headers.authorization, f.calls[0].req.headers.authorization);
  });
}

test('cancel timeout is bounded; late success is suppressed, no approval retries', async (t) => {
  const started = deferred();
  let original;
  const f = await fixture(t, ({ req, res }) => {
    if (req.url === '/v1/github/repos') { original = res; started.resolve(); }
    // Deliberately do not reply to /cancel.
  });
  const controller = new AbortController();
  const promise = call(f, { signal: controller.signal, cancelTimeoutMs: 40 });
  const rejected = assert.rejects(promise, code('cancelled'));
  await started.promise;
  controller.abort();
  original.end(JSON.stringify(result(f.calls[0].body.requestId)));
  await rejected;
  assert.equal(f.calls.length, 2);
});

test('pre-aborted callers and disposed owners never read descriptor or send requests', async (t) => {
  const f = await fixture(t);
  const aborted = AbortSignal.abort();
  await assert.rejects(call(f, { signal: aborted }), code('cancelled'));
  await assert.rejects(call(f, { ownerSignal: aborted }), code('owner_disposed'));
  assert.equal(f.calls.length, 0);
});

test('lost response cancels potentially pending phone approval without retrying work', async (t) => {
  const f = await fixture(t, ({ req, res, body }) => {
    if (req.url === '/v1/github/repos') req.socket.destroy();
    else res.end(JSON.stringify(result(body.requestId, 'cancelled')));
  });
  await assert.rejects(call(f), code('transport_unavailable'));
  assert.deepEqual(f.calls.map(({ req }) => req.url), ['/v1/github/repos', '/v1/cancel']);
  assert.equal(f.calls[0].body.requestId, f.calls[1].body.requestId);
});
