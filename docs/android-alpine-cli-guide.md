# Android Built-in Alpine 3.24.1 PRoot Linux CLI Guide

Moti ships an opt-in, lightweight **Alpine 3.24.1 Linux CLI runtime** directly inside the Android app (`LinuxSandboxRunner.kt` + `CliHubCatalogService`). It gives on-device agents and users real Linux tooling (`git`, `node`, `python3`, `ffmpeg`, `gh`, `hyperframes lint/check`) without requiring Termux, root access, or a heavy virtual machine.

---

## 1. What Moti's Android Linux Runtime Actually Is

Moti does **not** boot a second Linux kernel or run QEMU/KVM. Android already runs on a native Linux kernel; Moti pairs a tiny user-space **Alpine Linux minirootfs** with bundled **PRoot** native libraries (`libproot.so`) to translate filesystem paths (`/root`, `/tmp`, `/etc`, `/usr`) inside app-owned storage.

| Property | Implementation Details (Verified in `LinuxSandboxRunner.kt` & `linux_sandbox_provider.dart`) |
| --- | --- |
| **Rootfs image (`arm64-v8a`)** | `alpine-minirootfs-3.24.1-aarch64.tar.gz` — **~3.8 MB compressed** (`4,023,732` bytes), **~8.5 MB extracted** (`8,949,760` bytes), SHA-256 verified before extraction |
| **Rootfs image (`x86_64` emulator)** | `alpine-minirootfs-3.24.1-x86_64.tar.gz` — **~3.5 MB compressed** (`3,698,422` bytes), **~8.3 MB extracted** (`8,704,000` bytes) |
| **Execution mechanism** | Bundled native `jniLibs/<abi>/libproot.so` (~208 KB), `libproot-loader.so`, `libtalloc.so` — user-space `ptrace` chroot/bind-mount (`--bind=/dev --bind=/proc --bind=/sys --bind=<sandbox-home>:/root --bind=<tmp>:/tmp -0`) |
| **Storage footprint & isolation** | Rootfs lives in `context.filesDir/linux-sandbox/rootfs`; writable home in `sandbox-home` bound to `/root`. Pure APK downloads on demand; one-tap `reset()` deletes the entire directory cleanly |
| **Security boundary** | **Typed-task allowlist only** — `CliHubCatalogService` forbids `raw_shell`, `shell`, `command`, and `cmd`. Every `cwd` must remain inside `/root`; tar extraction blocks `..` and unsafe symlinks; stdout/stderr redact `token=`, `cookie=`, `secret=`, `password=`, and `Bearer` headers (15 KB output cap) |
| **Package integrity & transport** | Physical Android devices fetch Alpine `v3.24` `main` + `community` repos over **HTTPS** with Alpine APK signature checks (generic Android emulators fall back to HTTP with APK signature checks due to emulator PRoot TLS quirks) |

```mermaid
flowchart TB
  subgraph APK["Moti Android App (Control Plane)"]
    Hub["CliHubCatalogService (Allowlist + Ed25519 Signed Manifests)"]
    Prov["LinuxSandboxRuntimeProvider (Consent & Audit Evidence)"]
    Runner["LinuxSandboxRunner.kt (Typed Tasks Only)"]
  end
  subgraph UserSpace["App-Private PRoot Sandbox (Native Android Linux Kernel)"]
    PRoot["libproot.so + libproot-loader.so + libtalloc.so"]
    RootFS["Alpine 3.24.1 minirootfs (~3.5-3.8 MB tar.gz -> /usr, /bin, apk)"]
    Home["sandbox-home bound to /root (Moti Workspaces)"]
  end
  Hub --> Prov --> Runner --> PRoot
  PRoot --> RootFS
  PRoot --> Home
```

---

## 2. CLIs That Already Exist in Moti

`LinuxSandboxRunner.kt` and `CliHubCatalogService` (`cli_hub_catalog_service.dart`) already implement **9 Alpine package profiles** (with pre/post verification and explicit approval gates) plus **7 planned cloud/deploy entries**.

### Implemented Android PRoot Profiles (`LinuxSandboxRunner.kt`)

| Profile ID | CLI Hub ID | Support Level | Packages | Est. Download / Installed | Exposed Typed Tasks |
| --- | --- | --- | --- | --- | --- |
| `base` | *(built-in)* | `supported` | `busybox`, `apk-tools` | 0 MB / 0 MB | `apk_version`, `project_check` |
| `devBasic` | `git` | `supported` | `git`, `curl`, `ca-certificates` | ~9 MB / ~32 MB | `git_version` |
| `pythonPack` | *(profile)* | `supported` | `python3`, `py3-pip` | ~24 MB / ~90 MB | Base runtime for Python CLIs |
| `nodePack` | `node-npm` | `supported` | `nodejs`, `npm` | ~18 MB / ~76 MB | `node_version`, `npm_version`, `npm_build` |
| `hyperframesCli` | `hyperframes-cli` | `preview` | `nodejs`, `npm`, `chromium`, `ffmpeg`, `ca-certificates`, `hyperframes` | ~185 MB / ~520 MB | `hyperframes_cli_probe`, `hyperframes_lint`, `hyperframes_check`, `hyperframes_compositions`, `hyperframes_render` *(approval)* |
| `githubCli` | `github-cli` (`gh`) | `preview` | `github-cli`, `git`, `curl`, `ca-certificates` | ~22 MB / ~84 MB | `github_cli_probe`, `github_cli_auth_login`, `github_cli_auth_status`, `github_cli_execute` (`repo_list`) |
| `larkCli` | `lark-cli` | `preview` | `nodejs`, `npm`, `curl`, `ca-certificates`, `@larksuite/cli` | ~42 MB / ~142 MB | `lark_cli_probe`, `lark_cli_auth_start`, `lark_cli_auth_status`, `lark_cli_execute` (`auth_status`, `wiki_space_list`) |
| `agentMailCli` | `agent-mail-cli` (`agently-cli`) | `preview` | `nodejs`, `npm`, `curl`, `ca-certificates`, `@tencent-qqmail/agently-cli` | ~36 MB / ~128 MB | `agently_cli_probe`, `agently_cli_auth_start`, `agently_cli_me`, `agently_cli_execute` (`message_list`) |
| `googleWorkspaceCli` | `google-workspace-cli` (`gws`) | `preview` | `nodejs`, `npm`, `curl`, `ca-certificates`, `@googleworkspace/cli` | ~52 MB / ~190 MB | `gws_cli_probe`, `gws_cli_auth_setup`, `gws_cli_auth_login`, `gws_cli_auth_status`, `gws_cli_execute` (`drive_files_list`) |

> **Planned CLI Hub catalog entries** (metadata already registered in `cli_hub_catalog_service.dart`, awaiting typed runner bindings): `firebase-cli`, `vercel-cli`, `netlify-cli`, `cloudflare-wrangler`, `aws-cli`, `google-cloud-cli`, and `azure-cli`.

---

## 3. Lightweight Motion CLIs That Fit Android Alpine PRoot Cleanly

PRoot excels at **short, CPU-light, I/O-bounded CLI tasks** that avoid spinning up a full GPU browser. The following Motion & SFX tools are ideal on-device fits:

| Motion CLI / Task | Alpine Profile Needed | Typical Latency | Why It Fits Android PRoot |
| --- | --- | --- | --- |
| **`timeline_solver`** (`timeline_solver.mjs`) | `nodePack` (~76 MB) | < 100 ms | Zero native dependencies; deterministically validates and repairs `Timeline.json` overlaps, gaps, and frame-grid snapping before rendering. |
| **`hyperframes lint` / `compositions` / `check`** | `nodePack` + `hyperframes` *(static lint needs no Chromium)* | 1–4 s | Catches `requestAnimationFrame`, `performance.now()`, broken `data-composition-id` contracts, and missing assets on-device before uploading to Mac. |
| **`vibe-motion/sound` search CLI** | `pythonPack` (~90 MB) | 0.5–2 s | Pure Python Freesound query/filter/preview metadata search; requires zero audio synthesis or browser overhead. |
| **Lightweight `ffmpeg` audio & muxing** | `ffmpeg` APK (~45 MB, **no Chromium**) | 0.3–2 s | Fast `-c:v copy` SFX muxing (`adelay`, `amix`, `loudnorm` -> 48 kHz stereo AAC), `ffprobe` stream inspection, and 4-frame keyframe PNG strips on existing MP4s. |
| **`awesome-motion` manifest sync** | `devBasic` (`curl`) or `nodePack` | < 1 s | Fetches and verifies compact `awesome_motion_manifest.json` snapshots or diffs against WeMediaBot `:3847` (`/api/studio/html-templates`, `/api/studio/sfx-library`). |

> **Tip — Split `ffmpeg` from `chromium`**: Today `hyperframesCli` bundles `chromium` (~300+ MB extracted, 3600 s install timeout ceiling). Adding a future lightweight `motionCliLite` profile (`nodejs`, `npm`, `ffmpeg`, `ca-certificates`, `hyperframes` without `chromium`) cuts install footprint by > 60% while keeping lint, timeline solving, `ffprobe`, and `-c:v copy` SFX muxing fast on phone storage.

---

## 4. Honest Performance Boundary: Phone PRoot vs Mac Render Worker

Running headless Chromium inside Android PRoot works for emergency or proof-of-concept smoke tests, **not** for production 1080p video exports.

| Workload | Android Alpine PRoot (Observed) | Mac Render Worker (`:8790`, Observed) | Bottleneck Explanation |
| --- | --- | --- | --- |
| **Full HTML -> MP4 render** | **60.57 s** for a **1-second, 640x360 @ 30 fps** clip (`docs/hyperframes-cli-compatibility.md`) | **~11.6 s** for a full **1080p (1920x1080) multi-second** composition | `LinuxSandboxRunner.kt` pins `PRODUCER_BROWSER_GPU_MODE=software` and `PRODUCER_FORCE_SCREENSHOT=true` because Alpine ships system Chromium (no GPU `chrome-headless-shell`), plus PRoot intercepts every syscall via `ptrace`. |
| **Toolchain installation** | Minutes (up to 3600 s cap for Chromium extraction under PRoot) | Pre-installed native Chrome + FFmpeg + HyperFrames 0.9.61 | Extracting thousands of Chromium package files through PRoot `ptrace` is orders of magnitude slower than native disk I/O. |
| **Real SFX audio mixing (`-c:v copy`)** | ~0.5–1.5 s (audio-only encode, lossless video copy) | **~0.25 s** (measured 244 ms on 3 s clip, 48 kHz stereo AAC `-16 LUFS`) | No video re-encode (`-c:v copy`); pure audio filtergraph is lightweight on both ARM64 phone and Apple Silicon Mac. |
| **Canvas 720p quick draft** | Real-time / near-real-time in **WebView WebCodecs** (not PRoot) | N/A (Mac handles full DOM/CSS 1080p+) | Hardware `VideoEncoder` in WebView bypasses PRoot completely for `<canvas id="stage">` drafts up to 720p / 30 s. |

---

## 5. Practical Execution Routing Matrix

Choose the cheapest surface that actually owns the capability:

| User / Agent Goal | Best Surface | Why |
| --- | --- | --- |
| Live scrub, shot copy edits, instant preview | **Moti Director Shell (WebView)** | Native 60 fps browser DOM/CSS preview; zero server round-trip. |
| Quick `<canvas>` draft export (<= 720p, <= 30 s) | **Moti Director Shell (WebCodecs)** | On-device hardware `VideoEncoder`, offline, no PRoot overhead. |
| Pre-flight `Timeline.json` repair, `hyperframes lint`, `ffprobe`, SFX cue search, `git`/`gh`, manifest sync | **Android Alpine 3.24.1 PRoot CLI** | Fast (< 2 s), tiny ~3.5–3.8 MB base rootfs, strict typed-task allowlist, works offline or over mobile data. |
| Final 1080p / 4K DOM+CSS+WebGL MP4 + Real SFX mastering + V4 pixel/audio verification | **Mac Render Worker (`127.0.0.1:8790` via SSH / ADB tunnel)** | ~11.6 s GPU-accelerated Chrome render + < 0.3 s single-track 48 kHz AAC SFX mix + full V4 decoded-media verifier (`moti_media_verifier.py`). |
