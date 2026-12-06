# Awesome Motion & SFX Market Blueprint

The **Awesome Motion & SFX Market** is Moti Studio's two-tier motion-design asset registry and knowledge base. It pairs **offline-first curated HyperFrames starters** bundled inside the mobile app with a **twice-daily auto-synced library of 20 open-source GitHub repositories** (15 HTML motion repos totaling **1,274** templates/blocks/components + 11 SFX repos totaling **1,993** unique deduplicated sounds), all governed by strict license compliance and verified through the Mac Render Worker's single-track audio + V4 media verifier pipeline.

---

## 1. Two-Tier Market Architecture

| Tier | Source | Assets | Offline Ready | Commercial Default | Update Cadence |
| --- | --- | --- | --- | --- | --- |
| **Tier 1: Official Moti Curated** | `mobile_agent/assets/moti_templates/starters/*.html` + `awesome_motion_manifest.json` | 3 full starters + compact 16 KB market index | Yes (bundled in app) | 100% (`commercialSafe: true`) | App release / signed manifest refresh |
| **Tier 2: GitHub Auto-Synced** | `/Volumes/SanDisk/Builds/html-motion-library` via `WeMediaBot :3847` | 1,274 HTML motion items + 1,993 unique SFX across 20 GitHub repos | Index offline; assets live-fetched via WeMediaBot / Mac Worker | Filtered by `commercialSafe: true` (1,238 HTML + 1,882 SFX) | `09:00` & `21:00` daily (`launchd`) |

### Tier 1 — Official Moti Curated Starters

All three official starters conform strictly to the Moti HyperFrames contract (`data-composition-id="main"`, deterministic seek-only `window.__timelines['main']`, embedded `<script type="application/json" id="moti-timeline">`, zero CDN dependencies):

| Starter ID | MCP ID | Title | Aspect | Resolution | Duration | On-Device 720p Draft | Asset Path |
| --- | --- | --- | --- | --- | ---: | --- | --- |
| `launch_16x9` | `starter_launch_16x9` | Product launch | 16:9 | 1920x1080 | 6 s | No (DOM/CSS -> Mac Worker) | `mobile_agent/assets/moti_templates/starters/starter_launch_16x9.html` |
| `vertical_9x16` | `starter_vertical_9x16` | Vertical promo card | 9:16 | 1080x1920 | 6 s | No (DOM/CSS -> Mac Worker) | `mobile_agent/assets/moti_templates/starters/starter_vertical_9x16.html` |
| `canvas_draft` | `starter_canvas_draft` | Canvas waves | 16:9 | 1280x720 | 4 s | Yes (WebCodecs `<canvas>`) | `mobile_agent/assets/moti_templates/starters/starter_canvas_draft.html` |

---

## 2. Mobile Ingestion & Real-SFX Render Flow

Moti separates **discovery & authoring** on the phone from **library hosting** (`WeMediaBot :3847`) and **deterministic rendering + audio mastering** (`Mac Render Worker :8790`).

```mermaid
flowchart LR
  subgraph Phone["Moti Mobile App"]
    Offline["awesome_motion_manifest.json (16 KB offline index)"]
    Browser["Market UI & Agent Discovery"]
    WS["Workspace (index.html + Timeline.json + sfxEvents)"]
    Solver["MotiTimelineSolver (pre-flight timing repair)"]
  end

  subgraph Hub["WeMediaBot API (127.0.0.1:3847)"]
    HTMLAPI["GET /api/studio/html-templates"]
    SFXAPI["GET /api/studio/sfx-library"]
    Lib["SanDisk html-motion-library (catalog.json + sfx-catalog.json)"]
  end

  subgraph Worker["Mac Render Worker (127.0.0.1:8790)"]
    HF["HyperFrames 0.9.61 (Chrome + FFmpeg)"]
    SFXMix["Strict-Contained SFX Mixer (48kHz stereo AAC, -16 LUFS)"]
    V4["moti_media_verifier.py (V4 single-track + pixel gate)"]
  end

  Offline --> Browser
  Browser -- "Search / Preview (commercialOnly=true)" --> HTMLAPI
  Browser -- "Pick SFX cues / aliases" --> SFXAPI
  HTMLAPI --> Lib
  SFXAPI --> Lib
  Browser --> WS --> Solver
  Solver -- "POST /v1/render/html (projectFiles + sfxEvents/autoSfx)" --> HF
  HF --> SFXMix
  Lib -. "Read-only contained SFX files" .-> SFXMix
  SFXMix -- "-c:v copy + 1x AAC track" --> V4
  V4 -- "Verified MP4 + keyframes.png + sfxMixedCount" --> Phone
```

### API & Worker Contracts

1. **Offline Bootstrap**: Moti loads `mobile_agent/assets/moti_templates/awesome_motion_manifest.json` (< 25 KB) immediately on startup with zero network latency to render repo badges, counts, license metadata, and the 3 bundled starters.
2. **Live Catalog Discovery (WeMediaBot `:3847`)**:
   - `GET /api/studio/html-templates` — serves `wemediabot.html-motion-catalog/1` (`1,274` assets across 15 repos; filterable by `q`, `repo`, `category`, `engine`, `commercialOnly`, `limit`, `offset`).
   - `GET /api/studio/sfx-library` — serves `wemediabot.sfx-catalog/1` (`1,993` sounds across 11 repos; filterable by `q`, `repo`, `category`, `pack`, `format`, `commercialOnly`, `limit`, `offset`), returning ready-to-use `cueJson` payloads.
3. **Render + Real SFX Mixing (`Mac Render Worker :8790`)**:
   - `POST /v1/render/html` (`protocolVersion: "moti.html-render.v1"`) accepts optional `request.sfxEvents` (bounded to `<= 40` cues of `{time, sample, level}`) and `request.autoSfx` (`bool`, default `false`).
   - Sample resolution enforces **strict path containment** inside `--sfx-library-root` (default `/Volumes/SanDisk/Builds/html-motion-library`) and HyperFrames' bundled `assets/sfx/`, rejecting `..`, absolute paths, backslashes, null bytes, symlinks, and non-audio files before Chrome launches.
   - Built-in short aliases (`click`, `click-soft`, `pop`, `whoosh`, `whoosh-short`, `ping`, `sparkle`, `typing`, `impact`), `sfx-catalog.json` IDs, and validated relative paths are mixed in `< 0.5 s` via `ffmpeg` (`adelay`, `volume`, `amix=normalize=0`, `loudnorm=I=-16:TP=-1.5:LRA=11`, `alimiter`, `-c:v copy`, `48 kHz` stereo AAC) **before** `moti_media_verifier.py` runs, guaranteeing a single clean audio track.
   - Response `metadata.sfxMixedCount` reports the mixed cue count with zero verifier-internal leakage.

---

## 3. GitHub Auto-Synced HTML Motion Registry (15 Repos, 1,274 Assets)

Breakdown by category: `component` (502), `card` (408), `block` (219), `full-template` (63), `style-demo` (32), `preset` (26), `gallery` (14), `3d-webgl` (10).  
Breakdown by engine contract: `hyperframes` (1,182), `threejs-canvas` (52), `standalone-html` (39), `p5-canvas` (1).

### Commercial-Safe Open-Source HTML Repositories (10 Repos, 1,238 Assets)

| # | Repository | License | Commercial Default | Assets | Categories | Engine Contract | Commit |
| ---: | --- | --- | --- | ---: | --- | --- | --- |
| 1 | [heygen-com/hyperframes](https://github.com/heygen-com/hyperframes) | Apache-2.0 | Yes | 721 | `block`, `component`, `full-template` | `hyperframes`, `threejs-canvas` | `65184df750a6` |
| 2 | [nateherkai/herk-edit-kit](https://github.com/nateherkai/herk-edit-kit) | MIT | Yes | 409 | `card`, `full-template` | `hyperframes` | `10511e5af86f` |
| 3 | [nexu-io/html-video](https://github.com/nexu-io/html-video) | Apache-2.0 | Yes | 47 | `component`, `full-template` | `hyperframes` | `ae9a8cd3a7ec` |
| 4 | [Vincentwei1021/mg-styles-15](https://github.com/Vincentwei1021/mg-styles-15) | MIT | Yes | 15 | `style-demo` | `standalone-html`, `threejs-canvas` | `3d7fcf76ecfb` |
| 5 | [lovisdotio/motion2code](https://github.com/lovisdotio/motion2code) | MIT | Yes | 12 | `full-template`, `gallery` | `standalone-html` | `0f0032889976` |
| 6 | [artemnovitckii/claude-animation-skills](https://github.com/artemnovitckii/claude-animation-skills) | MIT | Yes | 10 | `full-template` | `hyperframes`, `standalone-html`, `threejs-canvas` | `86f70106c9ae` |
| 7 | [S1mpleSonny/neon-vibe-motion](https://github.com/S1mpleSonny/neon-vibe-motion) | BSD-3-Clause | Yes | 10 | `style-demo` | `standalone-html`, `threejs-canvas` | `db1b83258073` |
| 8 | [Vincentwei1021/video-shotcraft](https://github.com/Vincentwei1021/video-shotcraft) | Apache-2.0 | Yes | 6 | `component`, `full-template`, `gallery` | `hyperframes` | `4f563b92a0fa` |
| 9 | [Tejashmakwana/motionmaxxing](https://github.com/Tejashmakwana/motionmaxxing) | Apache-2.0 | Yes | 5 | `full-template`, `style-demo` | `hyperframes`, `standalone-html` | `8c8ec0f2a6f6` |
| 10 | [vibe-motion/3D-Chladni](https://github.com/vibe-motion/3D-Chladni) | Apache-2.0 \* | Yes (code only) | 3 | `3d-webgl` | `threejs-canvas` | `74d31fa1abfc` |

> \* `vibe-motion/3D-Chladni` code is `Apache-2.0`, while promotional presets (`ASSET_LICENSE.md`) are `CC-BY-NC-4.0` and its demo MP3 is third-party Pixabay content (`UNLICENSED-REF`, excluded from commercial audio).

### Reference-Only HTML Repositories (5 Repos, 36 Assets — Excluded from Commercial Default)

| # | Repository | License | Commercial Default | Assets | Categories | Engine Contract | Commit |
| ---: | --- | --- | --- | ---: | --- | --- | --- |
| 11 | [vibe-motion/auto-motion](https://github.com/vibe-motion/auto-motion) | UNLICENSED-REF | No (study only) | 26 | `preset` | `hyperframes` | `17ead629d010` |
| 12 | [vibe-motion/skills](https://github.com/vibe-motion/skills) | UNLICENSED-REF | No (study only) | 7 | `3d-webgl`, `style-demo` | `p5-canvas`, `standalone-html`, `threejs-canvas` | `f558ec411484` |
| 13 | [vibe-motion/threejs-earth](https://github.com/vibe-motion/threejs-earth) | UNLICENSED-REF | No (study only) | 1 | `3d-webgl` | `threejs-canvas` | `19fbaf6c0f05` |
| 14 | [vibe-motion/threejs-boids](https://github.com/vibe-motion/threejs-boids) | UNLICENSED-REF | No (study only) | 1 | `3d-webgl` | `threejs-canvas` | `b184c3762130` |
| 15 | [vibe-motion/fisheye-motion](https://github.com/vibe-motion/fisheye-motion) | UNLICENSED-REF | No (study only) | 1 | `style-demo` | `standalone-html` | `c163ee8c20ff` |

---

## 4. GitHub Auto-Synced SFX & Audio Registry (11 Repos, 1,993 Unique Sounds)

All audio assets are SHA-256 deduplicated across repositories (`1,882` commercial-safe: `CC0-1.0` 1,730, `MIT` 110, `Apache-2.0` 42; `111` reference-only `UNLICENSED-REF`).  
Breakdown by category: `click` (514), `notification` (353), `impact` (259), `whoosh` (253), `ui-misc` (229), `instrument` (102), `ambient` (100), `music` (95), `pop` (73), `typing` (15).  
Breakdown by format: `mp3` (977), `ogg` (804), `wav` (110), `flac` (102).

### Dedicated SFX Repositories (5 Repos)

| # | Repository | License | Commercial-Safe / Ref | Formats | Categories | Notes |
| ---: | --- | --- | ---: | --- | --- | --- |
| 1 | [romainsimon/uisfx](https://github.com/romainsimon/uisfx) | CC0-1.0 (audio) / MIT (code) | 936 / 0 | `mp3` | `ambient`, `click`, `impact`, `notification`, `pop`, `typing`, `whoosh` | 12 sonic packs x 78 cues (`LICENSE-AUDIO` CC0-1.0) |
| 2 | [kapishdima/soundcn](https://github.com/kapishdima/soundcn) | CC0-1.0 (`kenney_*`) / UNLICENSED-REF (`wow/`) | 621 / 110 | `ogg` | `ambient`, `click`, `impact`, `music`, `notification`, `pop`, `ui-misc`, `whoosh` | `assets/wow/` (110 Blizzard sounds) quarantined as `commercialSafe: false` |
| 3 | [Calinou/kenney-interface-sounds](https://github.com/Calinou/kenney-interface-sounds) | CC0-1.0 | 100 / 0 | `wav` | `click`, `impact`, `notification`, `pop`, `ui-misc`, `whoosh` | Lossless WAV Kenney Interface Sounds |
| 4 | [ignition-bench/sound-library](https://github.com/ignition-bench/sound-library) | CC0-1.0 | 73 / 0 | `ogg` | `ambient`, `impact`, `pop`, `ui-misc`, `whoosh` | UCS-named cinematic & sci-fi cues |
| 5 | [vibe-motion/sound](https://github.com/vibe-motion/sound) | UNLICENSED-REF | 0 / 0 | — | — | Python Freesound search/preview CLI skill (0 bundled audio files) |

### Motion Repositories Contributing Indexed SFX & BGM (6 Repos)

| # | Repository | Audio License | Commercial-Safe / Ref | Formats | Categories | Scope |
| ---: | --- | --- | ---: | --- | --- | --- |
| 6 | [Vincentwei1021/mg-styles-15](https://github.com/Vincentwei1021/mg-styles-15) | MIT | 108 / 0 | `flac`, `wav` | `instrument`, `pop`, `whoosh` | Collage SFX (6) + instrument samples (102) |
| 7 | [heygen-com/hyperframes](https://github.com/heygen-com/hyperframes) | Apache-2.0 | 22 / 0 | `mp3`, `wav` | `click`, `impact`, `music`, `notification`, `pop`, `typing`, `whoosh` | `skills/media-use/audio/assets/sfx/` + block assets + changelog BGM |
| 8 | [Vincentwei1021/video-shotcraft](https://github.com/Vincentwei1021/video-shotcraft) | Apache-2.0 | 16 / 0 | `mp3` | `click`, `impact`, `music`, `notification`, `pop`, `typing`, `whoosh` | `assets/audio/bgm/` (5) + `template/public/audio/` (11) |
| 9 | [nexu-io/html-video](https://github.com/nexu-io/html-video) | Apache-2.0 | 4 / 0 | `mp3` | `ambient`, `notification`, `whoosh` | Canonical Apache-2.0 promo audio (deduped against `herk-edit-kit`) |
| 10 | [nateherkai/herk-edit-kit](https://github.com/nateherkai/herk-edit-kit) | MIT | 2 / 0 | `mp3` | `music` | Project BGM only (voiceovers and SHA-256 duplicates excluded) |
| 11 | [vibe-motion/3D-Chladni](https://github.com/vibe-motion/3D-Chladni) | UNLICENSED-REF | 0 / 1 | `mp3` | `music` | Pixabay Content License — no standalone audio redistribution |

---

## 5. License Compliance Matrix

Every repository is audited directly against its root `LICENSE`, `LICENSE-AUDIO`, `LICENSE.txt`, and subdirectory notices (`CREDITS.md` is the authoritative audit ledger).

| License / Classification | `commercialSafe` | Default in Moti Market | Allowed Usage | Policy Rule |
| --- | --- | --- | --- | --- |
| `CC0-1.0` | `true` | Included | Commercial & non-commercial; remix & redistribute freely | Preferred for SFX & `autoSfx` defaults |
| `MIT` | `true` | Included | Commercial & non-commercial with attribution | Keep notice in `CREDITS.md` |
| `Apache-2.0` | `true` | Included | Commercial & non-commercial with patent grant & notice | Keep notice & `NOTICE` attribution |
| `BSD-3-Clause` | `true` | Included | Commercial & non-commercial with notice | No endorsement by author |
| `AGPL-3.0` / `GPL-*` | `false` | **Excluded** | Copyleft; blocked from commercial default bundle | Never auto-bundled into mobile APK or commercial exports |
| `CC-BY-NC-*` / Non-Commercial | `false` | **Excluded** | Non-commercial reference only | Excluded from `commercialOnly=true` and `autoSfx` |
| `UNLICENSED-REF` / Third-Party Restricted | `false` | **Excluded** | Clean-room study & architecture reference only | Blocked by default filter (e.g., `soundcn/assets/wow/`, `vibe-motion/*` unlicensed repos, standalone Pixabay audio) |

Enforcement checkpoints:
- **Index-time**: `build-catalog.mjs` and `build-sfx-catalog.mjs` apply per-repo and per-path `licenseOverrides` (e.g., quarantining `kapishdima/soundcn/assets/wow/` and `vibe-motion/3D-Chladni/app/assets/pulsebox-lofi-production-*.mp3`).
- **API-time**: Moti defaults to `commercialOnly=true` when querying `/api/studio/html-templates` and `/api/studio/sfx-library`.
- **Render-time**: Mac Render Worker's `autoSfx` selects only verified `CC0-1.0` / `Apache-2.0` cues; all SFX paths are strictly contained inside `--sfx-library-root` and HyperFrames' bundled `assets/sfx/`.

---

## 6. Automated Sync & Knowledge Base Pipeline

The local knowledge base lives at `/Volumes/SanDisk/Builds/html-motion-library` and refreshes automatically twice daily without manual intervention:

| Component | Path / Identifier | Role |
| --- | --- | --- |
| LaunchAgent | `~/Library/LaunchAgents/com.wemediabot.html-library-sync.plist` | Fires `sync-library.mjs` daily at **09:00** and **21:00** (`LowPriorityIO: true`, `Background`) |
| Sync runner | `/Volumes/SanDisk/Builds/html-motion-library/scripts/sync-library.mjs` | Runs `git fetch`/`pull` across all 20 tracked repos, computes diffs, rebuilds catalogs & thumbnails |
| HTML indexer | `scripts/build-catalog.mjs` + `scripts/repo-specs.json` | Builds `catalog.json` (`wemediabot.html-motion-catalog/1`) |
| SFX indexer | `scripts/build-sfx-catalog.mjs` + `scripts/sfx-specs.json` | SHA-256 deduplicates audio and builds `sfx-catalog.json` (`wemediabot.sfx-catalog/1`) |
| State ledger | `sync-state.json` (`wemediabot.library-sync/1`) + `sync-history.jsonl` | Tracks per-repo commit SHAs, added/removed item counts, and sync latency |
| Offline snapshot | `mobile_agent/assets/moti_templates/awesome_motion_manifest.json` | Compact (< 25 KB) mobile-bundled summary manifest synced from `catalog.json` & `sfx-catalog.json` |

---

## 7. Roadmap to Public Awesome Motion Repo + Market

| Phase | Milestone | Scope & Verification Gates |
| --- | --- | --- |
| **Phase 1 (Current)** | **Local SanDisk Knowledge Base + Offline Mobile Manifest** | 20 tracked GitHub repos (1,274 HTML + 1,993 SFX), twice-daily `launchd` sync, WeMediaBot `:3847` API, compact 16 KB `awesome_motion_manifest.json`, and Mac Render Worker `:8790` real-SFX single-track AAC mixing + V4 verification. |
| **Phase 2** | **Signed Remote Manifests & Lightweight Preview CDN** | Adopt Ed25519 signature verification (reusing `CliHubCatalogService`'s keyring model) for over-the-air `awesome_motion_manifest.json` updates, plus WebP/JPG keyframe strips and short low-bitrate SFX preview streams for phones outside LAN/SSH. |
| **Phase 3** | **Public `awesome-motion` GitHub Repository** | Publish an open-source `awesome-motion` registry repo (`README.md` + machine-readable `registry.json` + `sfx-registry.json`) with GitHub Actions CI that runs license checks, `hyperframes lint --json`, `MotiTimelineSolver` validation, and V4 media verifier smoke renders on every PR. |
| **Phase 4** | **Community Motion & SFX Market** | Verified creator packs (HTML blocks, kinetic typography themes, CC0 foley packs), one-tap install into Moti workspaces, automatic attribution export (`CREDITS.md` bundled alongside rendered videos), and on-device Alpine CLI manifest sync. |
