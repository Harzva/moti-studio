# HTML Render Worker

Moti Studio (formerly MobileCore/MobileCode) keeps the rendering boundary split by artifact cost:

| Output | Default backend | Runtime requirement |
| --- | --- | --- |
| PNG | Android WebView / iOS WKWebView | Mobile app only |
| PDF | Android `PdfDocument` / iOS `WKWebView.createPDF` | Mobile app only; iOS 14+ for native PDF |
| MP4 | Moti Render Worker (HyperFrames 0.9.61) | Node.js 22+, Chrome and FFmpeg on the Mac |
| PPTX | HTML-to-PPTX worker | Node.js 18+, Playwright Chromium and `pptxgenjs` |

The app-side contract is `moti.html-render.v1` (the legacy
`mobilecode.html-render.v1` is still accepted), implemented by
`HtmlRenderProvider`. `PlatformHtmlRenderProvider` calls the native channel for
PNG/PDF. `HyperFramesHtmlRenderProvider` calls `POST /v1/render/html`, then
downloads the worker's artifact URL and recomputes the SHA-256 before the file
enters the app's artifact store.

## Moti Render Worker

`mobile_agent/tooling/moti_hyperframes_worker.py` is the Mac-side worker
(stdlib Python 3.9+). `mobilecode_hyperframes_worker.py` is a thin
backward-compatible wrapper that runs the same worker under the old name,
flags and `MOBILECODE_*` environment variables.

```sh
python3 mobile_agent/tooling/moti_hyperframes_worker.py \
  --port 8790 \
  --render-concurrency 1
```

It binds to `127.0.0.1` by default. What it does:

- **Finds the HyperFrames CLI** in this order: `--hyperframes-bin`, then
  `MOTI_HYPERFRAMES_BIN` / `MOBILECODE_HYPERFRAMES_BIN`, then `hyperframes` on
  `PATH`, then the SanDisk install
  `/Volumes/SanDisk/Builds/HyperFrames/comparison-20261117.4SLOvbvu/node_modules/.bin/hyperframes`,
  then `npx --yes hyperframes`.
- **Runs it in a controlled environment.** `PATH` starts with
  `/Users/mac/.local/bin:/opt/homebrew/bin:/usr/local/bin`, so `node`, `ffmpeg`
  and `ffprobe` are always found. `HYPERFRAMES_BROWSER_PATH` is set to Google
  Chrome when it is installed. `TMPDIR`, `HYPERFRAMES_CACHE_DIR`,
  `HYPERFRAMES_HISTORY_DIR`, `NODE_COMPILE_CACHE` and `npm_config_cache` all
  live under `<artifact_root>/runtime/`, not `/tmp`. The worker also sets
  `CI=1`, `HYPERFRAMES_NO_UPDATE_CHECK=1` and `HF_NO_BROWSER=1`. Without
  `CI=1`, HyperFrames 0.9.61 run from an agent shell probes Spotlight
  (`mdfind`) after rendering with no timeout, which can hang the request.
- **Renders the project directory.** The command is
  `hyperframes render <project> -o <out.mp4> --fps <fps> --quality <quality>`.
  `-c <composition>` is added only when a non-root composition is requested;
  `index.html` is never passed through `-c`. Before rendering, the worker runs
  `hyperframes lint <project> --json` and keeps the result in the audit report.
- **Accepts four kinds of input.** In order of preference: `request.projectFiles`
  (a relative POSIX path -> UTF-8 text map), `request.inlineHtml`,
  `request.sourcePath` (must be under `--source-root`; symlinks are rejected),
  or `request.url` (`http(s)` and reachable from the worker). In
  `projectFiles`, `..`, absolute paths, backslashes and anything over
  `--max-body-mb` are rejected. If the project has no `hyperframes.json`, the
  worker writes a minimal one.
- **Limits parallel renders.** `--render-concurrency` (1..4, default 1) caps
  how many Chrome/FFmpeg renders run at once. A request that cannot get a slot
  within `--queue-timeout` seconds (default 2) gets HTTP 503
  `render_queue_busy`.
- **Has a timeout floor.** A `request.timeoutMs` below `--min-timeout-ms`
  (default 120000) is raised to that floor, because the app's 15 s WebView
  default is too short for an MP4 render.
- The default artifact root is `MOTI_HTML_WORKER_ARTIFACT_ROOT`. If that is not
  set, it is `/Volumes/SanDisk/Builds/moti-render-artifacts` when that volume is
  writable, otherwise `~/.cache/moti-render-worker`. Artifacts expire after
  `--artifact-ttl` seconds (default 900).

### Canonical `contentDigest`

The Dart client (`computeFilesContentDigest`) and the worker
(`compute_content_digest`) must produce the same hash. It is computed over the
submitted source files, before any fallback `hyperframes.json` is generated. An
`inlineHtml`-only request counts as `{"index.html": inlineHtml}`.

```text
sha = SHA-256()
for key in sorted(files):               # relative POSIX paths, ascending
    data = utf8(files[key])
    sha.update(utf8(f"{key}\n{len(data)}\n") + data + b"\n")
contentDigest = sha.hexdigest()
```

Test vector: `{"index.html": "<h1>Moti</h1>", "styles/app.css": "body{margin:0}"}`
-> `2a3b577efca555a9b54e51aac4ff8f63bf225ab5360a43fa7bd4a5a0dd324f11`.
If `request.contentDigest` is sent and does not match, the worker returns HTTP
422 `content_error` / `digest_mismatch` without rendering. Every successful
response echoes `contentDigest`, so the app can mark an older MP4 as stale once
the HTML changes.

### Health endpoint

`GET /v1/health` (requires the bearer token if one is configured):

```json
{
  "ok": true,
  "service": "moti_hyperframes_worker",
  "acceptedProtocols": ["moti.html-render.v1", "mobilecode.html-render.v1"],
  "hyperframesBin": [".../node_modules/.bin/hyperframes"],
  "hyperframesAvailable": true,
  "renderConcurrency": 1,
  "activeRenders": 0,
  "availableRenderSlots": 1,
  "capabilities": ["mp4", "projectFiles", "contentDigest", "v4MediaVerifier", "keyframeStrip"]
}
```

### Error classes (CodingDINO split)

| errorKind | HTTP | status | Meaning |
| --- | --- | --- | --- |
| `infrastructure_error` | 503 / 504 | `unknown` | Missing HyperFrames/FFmpeg, Chrome crash, timeout (504), busy render queue, source URL fetch failure, unexpected I/O. **The HTML was not judged.** |
| `content_error` | 400 / 422 | `failed` | Invalid protocol or parameters, path traversal, symlink, digest mismatch, composition render error, or a failed V4 verifier gate. `defects` explains how to fix it. |
| `auth_failed` | 401 | `failed` | Missing or wrong bearer token. |

Error body: `{success:false, status, errorKind, error, code, defects, recoveryActions, contentDigest?}`.

### V4 decoded-media verifier

`moti_media_verifier.py` is a stdlib port of the OpenMotion V4 `media.py`
gate. It checks:

- the streams, using `ffprobe`
- the size and duration declared by the composition's `data-width` /
  `data-height` / `data-duration`
- blackout windows
- frozen motion inside declared `motionIntervals`, or anywhere with
  `strictMotion`
- `NO_MOTION`, for clips where nothing ever moves
- audio: a silent HTML composition with 0 audio streams is valid unless
  `expectAudio` is true, but more than one audio stream is always rejected

It also writes a 4-frame contact sheet, served at
`GET /v1/render/artifacts/<id>/keyframes.png`. You can run it on its own:
`python3 mobile_agent/tooling/moti_media_verifier.py movie.mp4 --keyframes strip.png --gate`.

**Solver/Verifier isolation.** The full raw report goes only to
`<artifact_root>/audit/<artifact_id>.verifier.json`. That includes frame
metrics, lint output, file hashes and a reserved reference-similarity slot.
Responses to the phone/Solver contain only:

```json
{"passed": true, "status": "passed", "contentDigest": "...",
 "defects": [{"code": "BLACKOUT", "timeRangeSec": [2.0, 3.5], "summary": "..."}],
 "keyframeStripUrl": "http://127.0.0.1:8790/v1/render/artifacts/<id>/keyframes.png"}
```

Raw scores, verifier weights and pixel diff maps are never returned. A
successful render also sets `verifiedCurrentRender: true` and repeats this
summary under `metadata.verification`. If the verifier fails, the worker
returns 422 `verifier_failed`, still with `artifactUrl` and `keyframeStripUrl`
so the defects can be inspected and repaired.

## Phone access over an SSH tunnel

Keep the worker on loopback and forward the port. Then the phone uses
`http://127.0.0.1:8790/v1/render/html`, which Android's network security config
already allows for loopback.

```sh
# Worker runs on another Mac: forward it to the machine the phone talks to.
ssh -N -L 8790:127.0.0.1:8790 user@render-mac
# Android device over USB: expose the forwarded port on the device's loopback.
adb reverse tcp:8790 tcp:8790
```

An Android emulator can reach a host-loopback worker at `http://10.0.2.2:8790`.
Artifact URLs come from the request `Host` header unless `--public-base-url`
is set. Set `MOTI_HTML_WORKER_TOKEN` (or `--token`) and use the same bearer
token in the app before exposing the worker beyond loopback. The worker never
accepts a shell command from the phone.

## Mika / BotStudio MCP server

`moti_render_mcp.py` is a stdlib MCP server that speaks newline-delimited
JSON-RPC 2.0 over stdio (`initialize`, `notifications/initialized`,
`tools/list`, `tools/call`, `ping`). It provides four tools:

| Tool | Purpose |
| --- | --- |
| `moti_worker_health` | `GET /v1/health`. If the worker is unreachable, it returns `infrastructure_error` / `unknown` with tunnel recovery steps. |
| `moti_render_html_video` | Sends `projectDir` text files as `projectFiles` with a canonical `contentDigest`; `inlineHtml`, `sourcePath` and `url` also work. `outputPath` downloads the MP4 plus `.keyframes.png`. |
| `moti_verify_video` | Runs the V4 verifier on a local video and writes the audit file locally. Returns only the Solver-safe summary. |
| `moti_list_starters` | Lists the 16:9 launch, 9:16 vertical and canvas-draft starters, plus the QA poster fixture. |

```json
{"mcpServers": {"moti-render": {
  "command": "python3",
  "args": ["/Volumes/SanDisk/Builds/moti/mobile_agent/tooling/moti_render_mcp.py"],
  "env": {"MOTI_RENDER_WORKER_URL": "http://127.0.0.1:8790"}}}}
```

## Verification

```sh
python3 -m unittest discover -s mobile_agent/tooling -p 'test_*.py'
```

`test_moti_hyperframes_worker.py` covers:

- both protocols
- multi-file bundles and path traversal
- the digest test vectors
- the render-slot semaphore
- infrastructure vs content errors
- score redaction
- MCP over stdio

It also renders `mobile_agent/qa-fixtures/hyperframes-poster` for real through
HyperFrames 0.9.61 and the V4 verifier. Set `MOTI_SKIP_REAL_E2E=1` to skip that
test on machines without the CLI.

HyperFrames is used as the external frame engine because its CLI renders HTML
compositions through headless Chrome and FFmpeg, while the app remains the
mobile evidence/artifact owner. See the upstream [HyperFrames repository](https://github.com/heygen-com/hyperframes).
