import { listRepositories } from '../lib/bridge.js';

// Diagnostic client only: approval must still happen on the phone. Output never
// includes metadata, credentials, paths, URLs, or raw exception messages.
try {
  const result = await listRepositories({
    connectionFile: process.argv[2], limit: Number(process.argv[3] ?? 5),
    signal: AbortSignal.timeout(165_000),
  });
  process.stdout.write(JSON.stringify({ status: result.status,
    count: result.repositories.length,
    ...(result.failureKind ? { failureKind: result.failureKind } : {}),
  }) + '\n');
} catch {
  process.stdout.write(JSON.stringify({ status: 'failed', count: 0,
    failureKind: 'bridgeUnavailable' }) + '\n');
  process.exitCode = 1;
}
