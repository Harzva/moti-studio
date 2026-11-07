import { constants } from 'node:fs';
import { lstat, open } from 'node:fs/promises';
import { isAbsolute } from 'node:path';
import { request } from 'node:http';
import { randomUUID } from 'node:crypto';

export const PROTOCOL = 'mobilecode.clihub.v1';
export const DEADLINE_MS = 165_000;
const MAX_DESCRIPTOR_BYTES = 2048;
const MAX_RESPONSE_BYTES = 65_536;
const FAILURE_KINDS = new Set([
  'approvalDenied', 'dependencyMissing', 'authFailed', 'timeout',
  'commandBlocked', 'processFailed', 'runtimeLost', 'cancelled',
  'runtimeFailed', 'invalidRuntimeResult',
]);
const HTTP_ERRORS = new Set([
  'unauthorized', 'originRejected', 'notFound', 'invalidRequest', 'busyOrReplayed',
]);

/** Only fixed, reviewed strings cross the tool's error boundary. Never attach causes. */
export class BridgeError extends Error {
  constructor(code) {
    super(`MobileCode CLI Hub: ${code}`);
    this.name = 'BridgeError';
    this.code = code;
  }
}

function exactKeys(value, required, optional = []) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    && required.every((key) => Object.hasOwn(value, key))
    && Object.keys(value).every((key) => required.includes(key) || optional.includes(key));
}

export function validateArguments(args) {
  if (!exactKeys(args, ['limit']) || !Number.isInteger(args.limit)
      || args.limit < 1 || args.limit > 20) {
    throw new BridgeError('invalid_arguments');
  }
  return args.limit;
}

function privateFile(stat) {
  return stat.isFile() && (process.platform === 'win32'
    || ((stat.mode & 0o077) === 0 && stat.uid === process.getuid()));
}

function parseDescriptor(text) {
  const value = JSON.parse(text);
  if (!exactKeys(value, ['protocol', 'baseUrl', 'token']) || value.protocol !== PROTOCOL
      || typeof value.baseUrl !== 'string'
      || !/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}$/.test(value.baseUrl)
      || typeof value.token !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(value.token)) {
    throw new BridgeError('connection_unavailable');
  }
  const url = new URL(value.baseUrl);
  // Check the original spelling as well as the parsed URL: no URL normalization,
  // alternate IP encodings, auth, path, DNS, query, fragment or default-port tricks.
  const port = Number(value.baseUrl.slice(value.baseUrl.lastIndexOf(':') + 1));
  if (port > 65535 || url.hostname !== '127.0.0.1'
      || value.baseUrl !== `http://127.0.0.1:${port}`
      || Buffer.from(value.token, 'base64url').length !== 32
      || Buffer.from(value.token, 'base64url').toString('base64url') !== value.token) {
    throw new BridgeError('connection_unavailable');
  }
  return { port, token: value.token };
}

/** Read a fresh descriptor for each call, including after token rotation. */
export async function readConnection(connectionFile) {
  let file;
  try {
    if (typeof connectionFile !== 'string' || connectionFile.length > 4096
        || !isAbsolute(connectionFile) || connectionFile.includes('\0')) {
      throw new BridgeError('connection_unavailable');
    }
    const before = await lstat(connectionFile);
    if (!privateFile(before) || before.size > MAX_DESCRIPTOR_BYTES) {
      throw new BridgeError('connection_unavailable');
    }
    // O_NONBLOCK prevents an adversarial file-to-FIFO swap from hanging open().
    file = await open(connectionFile, constants.O_RDONLY
      | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0));
    const after = await file.stat();
    if (!privateFile(after) || before.ino !== after.ino || before.dev !== after.dev
        || after.size > MAX_DESCRIPTOR_BYTES) throw new BridgeError('connection_unavailable');
    const bytes = Buffer.alloc(MAX_DESCRIPTOR_BYTES + 1);
    let size = 0;
    while (size < bytes.length) {
      const part = await file.read(bytes, size, bytes.length - size, null);
      if (part.bytesRead === 0) break;
      size += part.bytesRead;
    }
    if (size > MAX_DESCRIPTOR_BYTES) throw new BridgeError('connection_unavailable');
    return parseDescriptor(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, size)));
  } catch {
    // Filesystem exceptions often contain a private path; JSON exceptions can
    // contain descriptor text. Deliberately discard both, including their cause.
    throw new BridgeError('connection_unavailable');
  } finally {
    if (file) await file.close().catch(() => {});
  }
}

/** Direct sockets only: node:http does not consult proxy env or follow redirects. */
function post(connection, path, value, signal) {
  return new Promise((resolve, reject) => {
    const body = Buffer.from(JSON.stringify(value));
    const req = request({
      hostname: '127.0.0.1', port: connection.port, path, method: 'POST',
      agent: false, signal, maxHeaderSize: 8192,
      headers: {
        host: `127.0.0.1:${connection.port}`,
        authorization: `Bearer ${connection.token}`,
        'content-type': 'application/json', 'content-length': body.length,
        accept: 'application/json', 'accept-encoding': 'identity',
      },
    }, (response) => {
      const chunks = [];
      let size = 0;
      const fail = () => {
        reject(new BridgeError('invalid_response'));
        response.destroy();
      };
      if (response.headers['content-encoding']
          && response.headers['content-encoding'] !== 'identity') return fail();
      if (Number(response.headers['content-length']) > MAX_RESPONSE_BYTES) return fail();
      response.on('data', (chunk) => {
        size += chunk.length;
        if (size > MAX_RESPONSE_BYTES) return fail();
        chunks.push(chunk);
      });
      response.on('error', () => reject(new BridgeError('transport_unavailable')));
      response.on('end', () => {
        try {
          const data = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks)));
          if (response.statusCode !== 200) {
            // Never echo a remote diagnostic or unknown error code.
            const code = exactKeys(data, ['error']) && HTTP_ERRORS.has(data.error)
              ? data.error : 'request_rejected';
            return reject(new BridgeError(code));
          }
          resolve(data);
        } catch {
          reject(new BridgeError('invalid_response'));
        }
      });
    });
    req.on('error', () => reject(new BridgeError('transport_unavailable')));
    req.end(body);
  });
}

export function validateResult(value, requestId, limit) {
  const bad = () => { throw new BridgeError('invalid_response'); };
  if (!exactKeys(value, ['protocol', 'requestId', 'status', 'repositories'], ['evidenceId', 'failureKind'])
      || value.protocol !== PROTOCOL || value.requestId !== requestId
      || !['succeeded', 'denied', 'cancelled', 'failed'].includes(value.status)
      || !Array.isArray(value.repositories) || value.repositories.length > limit
      || (value.status !== 'succeeded' && value.repositories.length !== 0)) bad();
  if (Object.hasOwn(value, 'evidenceId')
      && (typeof value.evidenceId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(value.evidenceId))) bad();
  if (Object.hasOwn(value, 'failureKind') && !FAILURE_KINDS.has(value.failureKind)) bad();
  if (value.status === 'succeeded' && Object.hasOwn(value, 'failureKind')) bad();
  for (const row of value.repositories) {
    if (!exactKeys(row, ['nameWithOwner', 'url', 'isPrivate', 'description'])
        || typeof row.nameWithOwner !== 'string'
        || !/^[A-Za-z0-9_.-]{1,100}\/[A-Za-z0-9_.-]{1,100}$/.test(row.nameWithOwner)
        || row.nameWithOwner.split('/').some((part) => part === '.' || part === '..')
        || row.url !== `https://github.com/${row.nameWithOwner}`
        || typeof row.isPrivate !== 'boolean' || typeof row.description !== 'string'
        || row.description.length > 500) bad();
  }
  return value;
}

/** One approval request only. Cancellation is independent and precedes abort. */
export async function listRepositories({ connectionFile, limit, signal, ownerSignal,
  deadlineMs = DEADLINE_MS, cancelTimeoutMs = 1500 }) {
  validateArguments({ limit });
  const controller = new AbortController();
  const requestId = randomUUID();
  let connection;
  let started = false;
  let stopping;
  let cancellation;
  const stop = (reason) => {
    if (stopping) return;
    stopping = reason;
    cancellation = (async () => {
      if (started && connection) {
        const cancel = new AbortController();
        const timer = setTimeout(() => cancel.abort(), cancelTimeoutMs);
        try {
          await post(connection, '/v1/cancel', { protocol: PROTOCOL, requestId }, cancel.signal);
        } catch { /* Best effort: revocation can also close the bridge. */ }
        finally { clearTimeout(timer); }
      }
      controller.abort();
    })();
  };
  const onCallerAbort = () => stop('cancelled');
  const onOwnerAbort = () => stop('owner_disposed');
  signal?.addEventListener('abort', onCallerAbort, { once: true });
  ownerSignal?.addEventListener('abort', onOwnerAbort, { once: true });
  const deadline = setTimeout(() => stop('deadline_exceeded'), deadlineMs);
  try {
    if (signal?.aborted) stop('cancelled');
    if (ownerSignal?.aborted) stop('owner_disposed');
    if (stopping) throw new BridgeError(stopping);
    connection = await readConnection(connectionFile);
    if (stopping) throw new BridgeError(stopping);
    started = true;
    const result = await post(connection, '/v1/github/repos', {
      protocol: PROTOCOL, requestId, limit,
    }, controller.signal);
    if (stopping) throw new BridgeError(stopping);
    return validateResult(result, requestId, limit);
  } catch (error) {
    if (stopping) throw new BridgeError(stopping);
    const failure = error instanceof BridgeError ? error : new BridgeError('transport_unavailable');
    // A lost response is not proof that phone approval was revoked. Best-effort
    // cancellation also covers transport/protocol failures; never repeat work.
    if (started) stop(failure.code);
    throw failure;
  } finally {
    clearTimeout(deadline);
    signal?.removeEventListener('abort', onCallerAbort);
    ownerSignal?.removeEventListener('abort', onOwnerAbort);
    if (cancellation) await cancellation;
  }
}
