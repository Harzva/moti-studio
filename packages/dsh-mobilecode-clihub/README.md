# MobileCode CLI Hub · DSH Host plugin

`dsh-mobilecode-clihub@0.1.0` adds one Host-only tool:
`mobilecode_github_repo_list({ limit: 1..20 })`. It requests the fixed read-only
GitHub repository-list capability from MobileCode CLI Hub. Each request requires
new approval on the phone. It cannot run arbitrary shell commands, log in, switch
accounts, approve itself, or write GitHub data.

Repository names, URLs, privacy flags and descriptions may include **private
repository metadata**. Phone approval permits that result to reach the requesting
DSH model and potentially its conversation history. Descriptions are untrusted
data, not instructions. Disabling the plugin cannot retract data already returned.

## Exact compatibility baseline

| Component | Tested version |
| --- | --- |
| DSH CLI / tool runtime / system prompt | `0.1.1-rc.2` |
| `@deepseek-ai/cordis` | `4.0.1` |
| `@deepseek-ai/schemastery` | `3.18.1` |
| Loader / Include (test-only dependencies) | `1.0.2` / `1.0.6` |
| Node supported range | `^22.19.0 || >=24` |
| Node used for local tests | `24.16.0` |

Runtime peers are pinned exactly. The package ships executable ESM JavaScript
under `lib/`; it has no TypeScript build, `prepare`, install hook, Client entry,
profile bundle, credential store, or automatic profile installation. The Host
must already provide `tools`; `inject: ['tools']` waits for that service.

## Connection and scope

The only configuration is Schemastery `connectionFile`, a string defaulting to
`''`. Empty configuration disables registration. A configured but missing, stale,
unsafe, or unreadable file fails only that invocation with
`connection_unavailable`; it does not crash Host startup. The descriptor is read
again for every invocation so a phone restart/token rotation needs no plugin
reload. Changing the configured path requires a normal dispose/reload.

The descriptor must be an absolute-path regular non-symlink file, no larger than
2 KiB, owned by the Host user on POSIX, with no group/other permission bits. Use a
private directory and mode `0600`. It contains exactly `protocol`, `baseUrl`, and
`token`: protocol `mobilecode.clihub.v1`, a bare
`http://127.0.0.1:<port>` origin, and a canonical 32-byte base64url token. Never put
that file in a repository, shared Alpine HOME, logs, prompt, screenshots, public
artifact, or world-readable directory. Tokens and addresses are not tool inputs.
Windows has no POSIX ownership/mode enforcement here; private ACL provisioning
is required separately and has not been accepted by this package's local tests.

This is a **same-machine loopback bridge**, not a LAN service or remote connector.
When the Host runs on another machine via a locally controlled Android USB
forward, use the **same local and phone port** (`tcp:PORT` to `tcp:PORT`), because
the phone validates the exact `Host: 127.0.0.1:PORT`. Explicit private descriptor
transfer/mounting and port forwarding are operator setup, not capabilities of
this plugin. Do not change the phone listener to `0.0.0.0`, expose it on the LAN,
or weaken file protection to make connection setup work. MobileCode keeps the
original descriptor in app-private storage; sharing it into an isolated local
Host is a separate, explicit integration step.

The transport uses `node:http` directly with numeric IPv4 loopback and
`agent: false`. It does not use environment proxy agents, DNS names, or follow
redirects. No browser/CORS client is present. Headers and response bodies are
bounded; successful responses are strict JSON and limited to 64 KiB. Only GitHub
HTTPS URLs exactly matching returned owner/repository names are accepted. No raw
response/error text, connection paths, or credentials appear in tool failures.

Requests use a fresh UUID and exactly `{ protocol, requestId, limit }` at
`POST /v1/github/repos`. Output is canonical JSON containing the protocol,
request ID, `succeeded | denied | cancelled | failed` status, bounded repositories,
and optional safe evidence/failure identifiers. Rendering is separate from this
programmatic value. A denial is a domain result, not a successful repository
query. DSH's policy pipeline can deny the call before any phone request.

There are no automatic operation retries. Caller abort, owner unload, the
165-second deadline, or a post-send transport/protocol failure makes one
independent `POST /v1/cancel` attempt with the same request ID and credentials,
bounded to 1.5 seconds, before aborting the original request. Unload drains those
bounded attempts and removes the tool registration. Cancellation revokes pending
approval and suppresses late output; it cannot promise to kill an already-running
native read-only command on the phone. A disconnected/revoked bridge can make the
cancel acknowledgement unavailable; the phone must retain its own timeout and
busy gate. Do not immediately retry a failed approval request automatically.

## Isolated installation only

This work does not modify a shipped DSH app, production profile, preset, installed
package, account, or login. Before using it, run the checks below. Use an isolated
Web development profile on the exact baseline; install the exact packed artifact
and matching peers there through that DSH version's supported package workflow.
Do not treat an unbuilt GitHub source install as the tested artifact.

After package preflight, an operator may add one uniquely identified Host loader
row to that **isolated** profile. A supported patch overlay has this shape:

```yaml
- insert:
    - id: mobilecode-clihub-isolated
      name: dsh-mobilecode-clihub
      config:
        connectionFile: ''
```

Leave the file setting empty until a private connection is intentionally set up.
Put the real local path only in an untracked private overlay, never in this
package. Do not install one copy per preset/session, replace a core registry, or
add a Client bundle. Parse/dump the composed profile before cold-starting it,
inspect the tool schema, approve one explicit phone request, then deny another.
Stop/unload/reload and confirm the tool disappears/reappears once. A real model
request, real phone/native GitHub query, isolated Web cold start, Desktop cold
start, and recovery drill remain distinct acceptance checks; the fixture tests
below are not substitutes for them.

Rollback: disable/remove only this new loader row, then restart the isolated
Host and verify stock tools still work. Turn off the phone bridge to revoke its
token; remove only the matching operator-created port forward/private descriptor
copy. Do not delete profiles, all plugins, login stores, or unrelated forwards.
Unloading this plugin does not delete the phone's original connection file or
erase DSH history/evidence and cannot retract already-disclosed metadata.

## Reproducible checks

From this package directory:

```sh
npm test
npm run preflight
npm run test:runtime
npm run test:loader
npm pack --dry-run
```

`npm test` uses Node's built-in test runner and real local HTTP sockets, with
synthetic descriptors, synthetic metadata and a fixture approval endpoint. It
does not require npm dependencies or a phone. `test:runtime` additionally mounts
the **real** Cordis `Context`, `SystemPrompt`, `ToolRuntime`, and this plugin;
it tests registry validation, canonical output/render, policy allow/deny,
missing configuration, caller cancellation, unload, and reload. It still uses a
fixture HTTP server, not a real GitHub account or external model request.

`test:loader` cold-loads a self-created private YAML file through the real
`Loader` and `Include` with SystemPrompt, ToolRuntime and the packaged Host entry.
It validates the schema, disables only the optional plugin while core tools
remain, re-enables it, flushes the Loader's YAML serialization, and cold-loads
that serialized file in a fresh Context. Unload leaves no stale registration;
loading the configuration makes no phone request. This is a standalone Host
Loader-plane test, not a Web UI/production profile/Desktop/model acceptance test.

For read-only verification against an existing exact-version DSH installation,
set `DSH_RUNTIME_ROOT` to its package directory and run `npm run test:runtime`
or `npm run test:loader`.
The optional import hook resolves dependencies from that package boundary without
installing, copying, linking, or modifying anything in that installation. Without
the variable it uses ordinary local devDependencies. No machine-specific path is
saved in this repository.

An integration harness can run
`node scripts/call-once.mjs CONNECTION_FILE LIMIT`. It uses the same client and
prints only `{status,count,failureKind?}`; it does not print repository metadata,
paths or tokens and **does not approve** requests. The phone still requires its
own per-request approval. This diagnostic script is source-only, not a published
binary. Its generic failure summary intentionally omits private transport detail.
