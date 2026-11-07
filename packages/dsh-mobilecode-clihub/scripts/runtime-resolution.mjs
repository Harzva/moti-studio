import { registerHooks } from 'node:module';
import { resolve, isAbsolute } from 'node:path';
import { pathToFileURL } from 'node:url';

// Optional read-only dependency resolution against an already installed DSH.
// No symlinks, installs, profile edits, or writes to that runtime are performed.
// Without this variable, ordinary package-local devDependencies are used.
const runtimeRoot = process.env.DSH_RUNTIME_ROOT;
if (runtimeRoot) {
  if (!isAbsolute(runtimeRoot)) throw new Error('DSH_RUNTIME_ROOT must be absolute');
  const runtimeParent = pathToFileURL(resolve(runtimeRoot, 'package.json')).href;
  const packagePrefix = new URL('../', import.meta.url).href;
  registerHooks({
    resolve(specifier, context, nextResolve) {
      if (specifier.startsWith('@deepseek-ai/') && context.parentURL?.startsWith(packagePrefix)) {
        return nextResolve(specifier, { ...context, parentURL: runtimeParent });
      }
      return nextResolve(specifier, context);
    },
  });
}
