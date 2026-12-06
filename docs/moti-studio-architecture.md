# Moti Studio Architecture

Moti Studio turns a phone into a motion-design director. The phone owns the
workspace, the agent loop, live preview and a canvas draft export. A Mac
runs the heavy, deterministic HyperFrames 0.9.61 renderer and the V4 media
verifier. Mika and BotStudio reach the same Mac worker through a stdio MCP
server.

```mermaid
flowchart LR
  subgraph Phone["Moti Studio (Flutter app)"]
    Agent["Agent loop + CodingDINO P0 harness"]
    WS["Workspace: index.html, Timeline.json"]
    Shell["Director shell (WebView)"]
    Draft["WebCodecs canvas draft, max 720p / 30 s"]
    Client["HyperFramesHtmlRenderProvider"]
  end
  subgraph Mac["Mac Moti Render Worker"]
    Worker["moti_hyperframes_worker.py :8790"]
    HF["HyperFrames 0.9.61 + Chrome + FFmpeg"]
    Verifier["moti_media_verifier.py (V4)"]
    Audit["artifact_root/audit/*.verifier.json"]
  end
  MCP["moti_render_mcp.py (stdio JSON-RPC)"]
  Bots["Mika / BotStudio"]
  Agent --> WS --> Shell --> Draft
  Agent -- "render_motion" --> Client
  Client -- "SSH tunnel 127.0.0.1:8790" --> Worker
  Worker --> HF --> Verifier --> Audit
  Bots --> MCP --> Worker
```

## Components

| Layer | File | Role |
| --- | --- | --- |
| Starters | `mobile_agent/assets/moti_templates/starters/*.html` | Offline HyperFrames compositions (16:9 launch, 9:16 promo, 1280x720 canvas) |
| Director shell | `mobile_agent/assets/moti_templates/director_shell.html` | Phone/desktop preview, scrub, shot editor, Auto-Fix, Timeline.json and draft export |
| Timeline solver | `mobile_agent/assets/moti_templates/timeline_solver.mjs` / `.js` | Zero-dependency pre-flight repair of shot timing |
| Template service | `mobile_agent/lib/services/moti_template_service.dart` | Starter catalog, workspace scaffolding, first-draft prompt hint |
| Render client | `mobile_agent/lib/services/html_render_provider.dart` | `moti.html-render.v1` client, content digest, error kinds, health |
| Worker config | `mobile_agent/lib/services/moti_render_worker_config.dart` | Endpoint, token, fps, quality, tunnel flag (SharedPreferences) |
| Agent harness | `mobile_agent/lib/services/harness_efficiency.dart`, `agent_loop_controller.dart`, `core/evidence/action_runner.dart` | `render_motion`, payload compaction, streak and reserve hints |
| Mac worker | `mobile_agent/tooling/moti_hyperframes_worker.py` | Bounded HTTP render service around the HyperFrames CLI |
| Verifier | `mobile_agent/tooling/moti_media_verifier.py` | Decoded-pixel checks: streams, blackouts, frozen windows, audio tracks, keyframe strip |
| MCP | `mobile_agent/tooling/moti_render_mcp.py` | `moti_worker_health`, `moti_render_html_video`, `moti_verify_video`, `moti_list_starters` |

## Workspace layout

`MotiTemplateService.scaffoldWorkspace(dir, starterId: ...)` writes:

| File | Purpose |
| --- | --- |
| `index.html` | The composition (copy of a starter; the agent edits this) |
| `hyperframes.json` | HyperFrames project file, so the CLI renders the folder as-is |
| `director_shell.html` | Open this in the WebView to preview and edit shots |
| `timeline_solver.js` | Loaded by the shell as `window.MotiTimelineSolver` |
| `Timeline.json` | The shot table, identical to the block embedded in `index.html` |

Existing files are never overwritten unless `overwrite: true` is passed. A
custom shot table can be injected with `timeline:`; it is written to both
`Timeline.json` and the embedded block (`</` is escaped as `<\/`).

## Composition contract

Every starter, and every first draft, follows the same rules:

- Root element: `<div id="root" data-composition-id="main" data-start="0"
  data-duration="N" data-width="W" data-height="H">`.
- `window.__timelines['main']` implements `pause()`, `play()`, `duration()`,
  `totalTime(t)`, `seek(t)` and `progress(p)`. `totalTime(t)` paints the
  frame for `t`; the getter form returns the current time.
- Every pixel is a pure function of `t`. HyperFrames lint rejects
  `requestAnimationFrame` and `performance.now()` in compositions, so the
  timeline is seek-only. Playback is driven from outside (the renderer or the
  director shell calling `totalTime`).
- Fully offline: no CDN scripts or web fonts; system font stacks only.
- `<script type="application/json" id="moti-timeline">` holds the shot table:
  `{version, unit: "second", fps, duration, width, height, minShotSeconds?,
  shots: [{id, title, subtitle, accent, start, end, ...creative fields}]}`.
- `window.__moti = { kind: 'dom' | 'canvas', timeline(), apply(plan) }` lets
  the shell read and live-edit shots. Canvas scenes also expose `canvas`,
  `fps`, `width`, `height` and `renderFrame(t)`.

## Director shell

`director_shell.html` is a single self-contained page (no bundler, no CDN)
that works at a 390 px phone viewport and on desktop.

- Loads `?src=` (default `index.html`) into a same-origin iframe, reads
  `data-width/height/duration` and drives `window.__timelines['main']`
  with `totalTime(t)` from its own `requestAnimationFrame` clock.
- Stage aspect `16:9`, `9:16` or `1:1` (auto-picked from the composition,
  override with `?aspect=`), `?t=<sec>` initial seek, Play / Pause / Replay,
  native range scrub and a `2.5 / 6.0s` readout.
- Shot editor: title, subtitle, accent color, start and end per shot. Every
  edit calls `__moti.apply(plan)` and re-validates with
  `MotiTimelineSolver.validateMotionTimeline`; issues are listed in plain words.
- **Auto-Fix Timeline** runs `MotiTimelineSolver.repairMotionTimeline(plan,
  {unit: 'second', fps, duration})` and only accepts results with
  `creativePreserved === true`.
- **Export Timeline.json** downloads the current plan.
- **Export Draft Video (720p)**, see below.
- Optional Flutter bridge: if a `webview_flutter` JavaScript channel named
  `MotiDirector` exists, the shell posts JSON messages `ready`, `timeline`
  (`plan`, `edits`), `draftReady`, `draftUnavailable` (`reason`) and
  `draftFailed`. Downloads inside an Android WebView are unreliable, so the
  app should persist `Timeline.json` from the `timeline` message.

## Pre-flight timeline solver

`closestTimes(ranges, spans, penalty, stride)` is ported verbatim from
OpenMotion `v4/solve.mjs`: a shortest path over ordered shot boundaries where
a monotone queue finds the cheapest feasible predecessor in O(boundaries x
frames). `repairMotionTimeline(plan, options)`:

- Frame clock (`start`/`end`): integer frames, or seconds snapped to the fps
  grid (`unit: 'second'`). Boundary 0 is pinned to 0, the last boundary to
  the total; spans respect `minShotSeconds`/`maxShotSeconds` (or frame
  variants) and per-shot `minDuration`/`maxDuration`. The penalty is the
  squared distance to the requested start and end times, so the smallest
  possible move wins. Reachability windows from cumulative min/max spans keep
  the search band tight without changing the optimum.
- Beat clock (`atBeat`): cuts on a `stride` grid, first cut at 0, spacing in
  `spacing: [min, max]`, bounded by `totalBeats`.
- Only `start`, `end` and `atBeat` may change. `assertCreativePreserved`
  compares every other field (shot and top level) and throws on any change.
- Returns `{accepted, baselineAccepted, baselineErrors, plan, edits,
  creativePreserved, score, elapsedMs, clockUnit}`; failures add `errors`
  such as `NO_FEASIBLE_TIMELINE` plus a hint
  (`MIN_DURATIONS_EXCEED_TOTAL`, `MAX_DURATIONS_BELOW_TOTAL`,
  `MIN_SPACING_EXCEEDS_TOTAL`). The input plan is never mutated.
- Validation codes: `FIRST_START`, `FINAL_FRAME`, `OVERLAP n`, `GAP n`,
  `OUT_OF_BOUNDS n`, `SHOT_SPAN n`, `OFF_GRID n`, `MISSING_TIME n`,
  `FIRST_BEAT`, `CUT_GRID n`, `CUT_SPACING n`.

`timeline_solver.js` is generated from the `.mjs` source (UMD wrapper that
sets `window.MotiTimelineSolver`); the Node test fails if the two drift.

## Render paths

| Need | Path | Limits |
| --- | --- | --- |
| Live preview | Director shell in the app WebView | Any DOM/CSS/canvas scene |
| Quick draft on the phone | Shell steps `totalTime(i / fps)`, copies `<canvas id="stage">` into `VideoFrame`s, encodes with `VideoEncoder` (`avc1.42001f`, Baseline 3.1) and muxes an MP4 in-page | Canvas scenes only, max 1280x720 (short side 720), max 30 s and 30 fps. Never `MediaRecorder` |
| Final video | `render_motion` -> Mac Moti Render Worker -> HyperFrames 0.9.61 | Full DOM/CSS, 1080p and above, verified by V4 |

If `VideoEncoder`/`VideoFrame` are missing, the codec config is unsupported,
or the scene is DOM-only, the shell says so and points to the Mac worker:
"Use Mac Moti Render Worker for full 1080p DOM/CSS MP4 export".

## Worker protocol

- `POST /v1/render/html`, `protocolVersion` `moti.html-render.v1` (legacy
  `mobilecode.html-render.v1` accepted and echoed). The phone sends
  `request.projectFiles` (relative POSIX path -> UTF-8 text; `..`, absolute
  paths and symlinks are rejected) plus `contentDigest`, `fps`, `quality`,
  optional `composition` and `verify`.
- Canonical `contentDigest`: sort paths ascending; for each, feed
  `"<path>\n<byteLength>\n" + bytes + "\n"` into SHA-256. Dart
  (`computeFilesContentDigest`) and Python compute it identically; a
  mismatch is a `content_error` (`digest_mismatch`).
- `GET /v1/health` reports `hyperframesAvailable`, `renderConcurrency`,
  `activeRenders`, `availableRenderSlots` and capabilities.
- Error kinds: `infrastructure_error` (HTTP 503/504, `status: "unknown"`:
  worker, Chrome, FFmpeg, tunnel, timeout, busy queue) versus
  `content_error` (HTTP 400/422, `status: "failed"`: invalid input, render
  error, verifier gate) versus `auth_failed` (401). The app never blames the
  HTML for an infrastructure failure.
- Verifier isolation: the phone only receives `{passed, status,
  contentDigest, defects[{code, timeRangeSec, summary}], keyframeStripUrl}`.
  Raw metrics, lint output and any similarity scores stay in
  `<artifact_root>/audit/<id>.verifier.json`.

## CodingDINO P0 mechanisms and boundaries

| Mechanism | Where | What it guarantees |
| --- | --- | --- |
| Atomic `render_motion` + `verified_current_render` | `action_runner.dart`, `tool_call_adapter.dart`, `agent_loop_controller.dart` | Validate HTML, compute the workspace `contentDigest`, render (MP4 via worker, else PNG snapshot, else validated metadata with `bitmapCaptured: false`) and bind digest + artifact into one evidence record. Any later write marks the render stale; `report_result` after a stale render records `staleRenderWarning` |
| Infra vs content split | `HtmlRenderException.isUnknownInfrastructure` | Worker or tunnel failures become `networkUnavailable` / `status: unknown`, never an HTML defect |
| Payload compaction | `compactToolResultPayload`, `externalizeOldTraceImages` | Successful tool results are trimmed for the model; failures keep full diagnostics; old inline images become references. The full `ActionEvidence` stays in the audit store |
| Readonly streak + submission reserve | `AgentLoopController` (`readonlyStreakThreshold = 3`, `completionWarningRemainingRounds = 1`) | Nudges the model to write a draft and render instead of browsing, and to verify and report before the last round |
| Truncated argument compaction | `compactTruncatedArguments` | Degenerate repetition or cut-off JSON is trimmed and turned into a hint to use smaller `apply_patch` edits |
| Pre-flight timing repair | `MotiTimelineSolver` | Timing conflicts are fixed deterministically before any render, without touching copy or design |
| First-draft guide | `MotiTemplateService.firstDraftSystemPromptHint` | One compact block with the HyperFrames contract and verifier gates so draft one renders cleanly |

Boundaries:

- The phone never runs Chrome or FFmpeg for final output and never claims a
  DOM/CSS MP4 it did not render; the only on-device video is the canvas draft.
- The solver/model side never sees verifier internals (raw scores, weights,
  pixel diffs); they are stripped by the worker and again by the Dart client
  and the harness.
- A render is evidence only for the exact `contentDigest` it was made from.
- The worker accepts files and typed parameters only; it never executes a
  command string from the phone.

## Mika and BotStudio (MCP)

`mobile_agent/tooling/moti_render_mcp.py` is a stdlib-only stdio MCP server
exposing `moti_worker_health`, `moti_render_html_video`,
`moti_verify_video` and `moti_list_starters`. Example client entry:

```json
{
  "mcpServers": {
    "moti-render": {
      "command": "python3",
      "args": ["/Volumes/SanDisk/Builds/moti/mobile_agent/tooling/moti_render_mcp.py"],
      "env": { "MOTI_RENDER_WORKER_URL": "http://127.0.0.1:8790" }
    }
  }
}
```

Set `MOTI_HTML_WORKER_TOKEN` when the worker requires a bearer token.

## SSH tunnel (`127.0.0.1:8790`)

1. On the Mac, start the worker on loopback only:

   ```sh
   python3 mobile_agent/tooling/moti_hyperframes_worker.py \
     --host 127.0.0.1 --port 8790 --public-base-url http://127.0.0.1:8790
   ```

2. Forward the port to the phone so the app talks to its own loopback:
   - In-app SSH (dartssh2) or Termux: `ssh -N -L 8790:127.0.0.1:8790 <user>@<mac-host>`
   - Android emulator or USB device: `adb reverse tcp:8790 tcp:8790`
3. In Moti Studio, keep the Render Worker endpoint at
   `http://127.0.0.1:8790/v1/render/html` and press **Test Connection**
   (`GET /v1/health`). Loopback cleartext is permitted by the Android network
   security config, so no TLS is needed inside the tunnel.
4. If the worker must listen beyond loopback, set `MOTI_HTML_WORKER_TOKEN`
   and enter the same token in the app.

## Local verification

```sh
cd /Volumes/SanDisk/Builds/moti

# Timeline solver (also checks timeline_solver.js matches the .mjs source)
PATH="/Users/mac/.local/bin:$PATH" node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs
# Regenerate the browser bundle after editing timeline_solver.mjs
MOTI_WRITE_BUNDLE=1 PATH="/Users/mac/.local/bin:$PATH" node --test mobile_agent/assets/moti_templates/test_timeline_solver.mjs

# Flutter (from mobile_agent/)
export HOME=/Users/mac PUB_CACHE=/Volumes/SanDisk/Tools/.pub-cache PATH="/Volumes/SanDisk/Tools/flutter/bin:$PATH"
(cd mobile_agent && flutter analyze lib/services/moti_template_service.dart test/services/moti_template_service_test.dart)
(cd mobile_agent && flutter test test/services/moti_template_service_test.dart test/services/html_render_provider_test.dart)

# Mac worker, verifier and MCP
python3 -m unittest discover -s mobile_agent/tooling -p 'test_*.py'

# Lint and render a starter with HyperFrames 0.9.61 (needs index.html + hyperframes.json in the folder)
HF=/Volumes/SanDisk/Builds/HyperFrames/comparison-20261117.4SLOvbvu/node_modules/.bin/hyperframes
$HF lint <workspace> --json
$HF render <workspace> -o out.mp4 --fps 30 --quality draft
python3 mobile_agent/tooling/moti_media_verifier.py out.mp4 --strict-motion --keyframes out.keyframes.png
```
