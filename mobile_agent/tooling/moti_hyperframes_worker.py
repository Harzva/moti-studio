#!/usr/bin/env python3
"""Moti Studio Mac Render Worker: HTML/HyperFrames -> verified MP4.

The phone (Moti Studio / MobileCode) sends a bounded JSON render request.
This process owns Node.js, Chrome, FFmpeg and the HyperFrames 0.9.61 CLI,
renders the composition, runs the V4 decoded-media verifier, and exposes the
MP4 plus a 4-frame keyframe strip through short-lived artifact URLs.

Endpoints (loopback by default; reach it from a phone through an SSH tunnel):
  GET  /v1/health
  POST /v1/render/html
  GET  /v1/render/artifacts/<id>
  GET  /v1/render/artifacts/<id>/keyframes.png

Error classes follow the CodingDINO split: ``infrastructure_error`` (HTTP
503/504, status ``unknown``) never blames the HTML; ``content_error`` (HTTP
400/422, status ``failed``) carries defects the Solver can repair.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time
import uuid
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path, PurePosixPath
from typing import Any, Dict, List, Mapping, Optional, Tuple
from urllib.parse import urlparse
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))
import moti_media_verifier as verifier  # noqa: E402

SERVICE_NAME = "moti_hyperframes_worker"
PROTOCOL_VERSION = "moti.html-render.v1"
LEGACY_PROTOCOL_VERSION = "mobilecode.html-render.v1"
ACCEPTED_PROTOCOLS = (PROTOCOL_VERSION, LEGACY_PROTOCOL_VERSION)
CAPABILITIES = ("mp4", "projectFiles", "contentDigest", "v4MediaVerifier", "keyframeStrip")
QUALITIES = ("draft", "looks", "delivery", "standard", "high")
EXTRA_PATH = verifier.EXTRA_PATH
CHROME_PATH = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
KNOWN_HYPERFRAMES_BIN = "/Volumes/SanDisk/Builds/HyperFrames/comparison-20261117.4SLOvbvu/node_modules/.bin/hyperframes"
ARTIFACT_PATTERN = re.compile(r"^/v1/render/artifacts/([a-f0-9-]{36})(/keyframes\.png)?$")
SKIP_SOURCE_DIRS = frozenset({".git", "node_modules", ".hyperframes", "renders"})
MAX_PROJECT_FILES = 512
MAX_SFX_EVENTS = 40
DEFAULT_SFX_LIBRARY_ROOT = "/Volumes/SanDisk/Builds/html-motion-library"
SFX_EXTENSIONS = (".mp3", ".wav", ".ogg", ".flac", ".m4a", ".aac")
SFX_ALIASES: Dict[str, Tuple[str, ...]] = {
    "click": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/click.mp3",
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/click-soft.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/check.mp3",
        "assets/sfx/click.mp3",
        "click.mp3",
    ),
    "click-soft": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/click-soft.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/check.mp3",
        "assets/sfx/click-soft.mp3",
        "click-soft.mp3",
    ),
    "pop": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/pop.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/badge.mp3",
        "assets/sfx/pop.mp3",
        "pop.mp3",
    ),
    "whoosh": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/whoosh.mp3",
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/whoosh-short.mp3",
        "assets/sfx/whoosh.mp3",
        "whoosh.mp3",
    ),
    "whoosh-short": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/whoosh-short.mp3",
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/whoosh.mp3",
        "assets/sfx/whoosh-short.mp3",
        "whoosh-short.mp3",
    ),
    "ping": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/ping.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/checkpoint.mp3",
        "assets/sfx/ping.mp3",
        "ping.mp3",
    ),
    "sparkle": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/sparkle.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/bonus.mp3",
        "assets/sfx/sparkle.mp3",
        "sparkle.mp3",
    ),
    "typing": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/typing.mp3",
        "repos/romainsimon__uisfx/packages/uisfx/sounds/soft/typing.mp3",
        "assets/sfx/typing.mp3",
        "typing.mp3",
    ),
    "impact": (
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/impact-bass-1.mp3",
        "repos/heygen-com__hyperframes/skills/media-use/audio/assets/sfx/impact-bass-2.mp3",
        "assets/sfx/impact-bass-1.mp3",
        "impact-bass-1.mp3",
    ),
}
MINIMAL_HYPERFRAMES_JSON = {
    "$schema": "https://hyperframes.heygen.com/schema/hyperframes.json",
    "paths": {"blocks": "compositions", "components": "compositions/components", "assets": "assets"},
}
# Output signatures that mean the render host (not the HTML) failed.
INFRA_SIGNATURES = (
    "failed to launch the browser", "browser process", "target closed", "session closed",
    "protocol error", "econnrefused", "econnreset", "enospc", "no space left", "out of memory",
    "heap out of memory", "ffmpeg not found", "ffmpeg: command not found", "spawn ffmpeg",
    "spawn enoent", "could not find chrome", "chrome not found", "socket hang up", "navigation timeout",
    "browser has disconnected", "sigkill", "segmentation fault",
)


class WorkerError(Exception):
    """A client-visible, non-secret render failure with a CodingDINO class."""

    def __init__(self, message: str, *, error_kind: str = "content_error", http_status: int = 400,
                 code: str = "invalid_request", defects: Optional[List[Dict[str, Any]]] = None,
                 recovery: Optional[List[str]] = None, content_digest: Optional[str] = None,
                 extra: Optional[Dict[str, Any]] = None) -> None:
        super().__init__(message)
        self.message = message
        self.error_kind = error_kind
        self.http_status = http_status
        self.code = code
        self.defects = defects or []
        self.recovery = recovery or []
        self.content_digest = content_digest
        self.extra = extra or {}

    @property
    def status(self) -> str:
        return "unknown" if self.error_kind == "infrastructure_error" else "failed"


def content_error(message: str, code: str = "invalid_request", http_status: int = 400, **kw: Any) -> WorkerError:
    return WorkerError(message, error_kind="content_error", http_status=http_status, code=code, **kw)


def infrastructure_error(message: str, code: str = "infrastructure_unavailable", http_status: int = 503,
                         **kw: Any) -> WorkerError:
    kw.setdefault("recovery", ["Verify the Mac Moti Render Worker is running (GET /v1/health) and the SSH "
                               "tunnel to 127.0.0.1:8790 is active; the HTML itself was not judged."])
    return WorkerError(message, error_kind="infrastructure_error", http_status=http_status, code=code, **kw)


def auth_error() -> WorkerError:
    return WorkerError("missing or invalid bearer token", error_kind="auth_failed", http_status=401,
                       code="auth_failed")


def tool_path(base_path: Optional[str] = None) -> str:
    parts = [p for p in (base_path if base_path is not None else os.environ.get("PATH", "")).split(os.pathsep) if p]
    return os.pathsep.join([*EXTRA_PATH, *[p for p in parts if p not in EXTRA_PATH]])


def discover_hyperframes_bin(explicit: Optional[List[str]] = None,
                             environ: Optional[Mapping[str, str]] = None) -> List[str]:
    """--hyperframes-bin / MOTI_ / MOBILECODE_ env -> PATH -> known SanDisk install -> npx."""
    env = os.environ if environ is None else environ
    if explicit:
        return list(explicit)
    for key in ("MOTI_HYPERFRAMES_BIN", "MOBILECODE_HYPERFRAMES_BIN"):
        value = (env.get(key) or "").strip()
        if value:
            return shlex.split(value)
    found = shutil.which("hyperframes", path=tool_path(env.get("PATH", "")))
    if found:
        return [found]
    if os.access(KNOWN_HYPERFRAMES_BIN, os.X_OK):
        return [KNOWN_HYPERFRAMES_BIN]
    return ["npx", "--yes", "hyperframes"]


def hyperframes_available(command: List[str]) -> bool:
    if not command:
        return False
    head = command[0]
    if os.path.sep in head:
        return os.access(head, os.X_OK)
    return shutil.which(head, path=tool_path()) is not None


def build_subprocess_env(artifact_root: Path, base: Optional[Mapping[str, str]] = None) -> Dict[str, str]:
    env = dict(os.environ if base is None else base)
    env["PATH"] = tool_path(env.get("PATH", ""))
    if os.access(CHROME_PATH, os.X_OK):
        env["HYPERFRAMES_BROWSER_PATH"] = CHROME_PATH
    runtime = Path(artifact_root) / "runtime"
    dirs = {
        "TMPDIR": runtime / "tmp",
        "HYPERFRAMES_CACHE_DIR": runtime / "hyperframes-cache",
        "HYPERFRAMES_HISTORY_DIR": runtime / "hyperframes-history",
        "NODE_COMPILE_CACHE": runtime / "node-compile-cache",
        "npm_config_cache": runtime / "npm-cache",
    }
    for key, path in dirs.items():
        path.mkdir(parents=True, exist_ok=True)
        env[key] = str(path)
    # HyperFrames 0.9.61 treats agent-driven shells as interactive unless CI is
    # set: after a render it runs an unbounded `mdfind` desktop-app probe that
    # can hang on a busy Spotlight. CI=1 only disables hints/update checks/
    # telemetry/colour; rendering is unchanged.
    env["CI"] = "1"
    env["HYPERFRAMES_NO_UPDATE_CHECK"] = "1"
    env["HYPERFRAMES_NO_AUTO_INSTALL"] = "1"
    env["HF_NO_BROWSER"] = "1"
    env.setdefault("DO_NOT_TRACK", "1")
    return env


def compute_content_digest(files: Mapping[str, bytes]) -> str:
    """Canonical SHA-256 shared with the Dart client (computeFilesContentDigest)."""
    digest = hashlib.sha256()
    for key in sorted(files):
        data = files[key]
        if isinstance(data, str):
            data = data.encode("utf-8")
        digest.update(f"{key}\n{len(data)}\n".encode("utf-8") + data + b"\n")
    return digest.hexdigest()


def validate_relative_path(value: Any) -> str:
    """Accept only clean relative POSIX paths inside the project."""
    if not isinstance(value, str) or not value or len(value) > 255:
        raise content_error("project file path must be a non-empty string", "path_invalid")
    if "\\" in value or "\x00" in value or value.startswith("/") or re.match(r"^[A-Za-z]:", value):
        raise content_error(f"project file path must be relative POSIX: {value!r}", "path_traversal")
    parts = value.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise content_error(f"project file path escapes or is not normalized: {value!r}", "path_traversal")
    return str(PurePosixPath(value))


def parse_composition_contract(html: str) -> Dict[str, Any]:
    """Read data-width/height/duration from the root data-composition-id element."""
    match = re.search(r"<[a-zA-Z][^>]*\bdata-composition-id\s*=\s*[\"'][^\"']+[\"'][^>]*>", html or "")
    if not match:
        return {}
    tag = match.group(0)
    contract: Dict[str, Any] = {}
    for attribute, key, cast in (("data-width", "width", int), ("data-height", "height", int),
                                 ("data-duration", "duration", float)):
        found = re.search(rf"\b{attribute}\s*=\s*[\"']([0-9.]+)[\"']", tag)
        if found:
            try:
                contract[key] = cast(float(found.group(1))) if cast is int else cast(found.group(1))
            except ValueError:
                pass
    return contract


def default_artifact_root() -> str:
    for key in ("MOTI_HTML_WORKER_ARTIFACT_ROOT", "MOBILECODE_HTML_WORKER_ARTIFACT_ROOT"):
        if os.environ.get(key):
            return os.environ[key]
    sandisk = Path("/Volumes/SanDisk/Builds")
    if sandisk.is_dir() and os.access(sandisk, os.W_OK):
        return str(sandisk / "moti-render-artifacts")
    return str(Path.home() / ".cache" / "moti-render-worker")


def default_sfx_library_root() -> str:
    for key in ("MOTI_SFX_LIBRARY_ROOT", "MOBILECODE_SFX_LIBRARY_ROOT"):
        if os.environ.get(key):
            return os.environ[key]
    return DEFAULT_SFX_LIBRARY_ROOT


def discover_hyperframes_sfx_dirs(hyperframes_bin: List[str]) -> List[Path]:
    """Locate bundled HyperFrames assets/sfx directories (trusted worker paths only)."""
    candidates: List[Path] = []
    bins: List[str] = []
    if hyperframes_bin:
        bins.append(hyperframes_bin[0])
    bins.append(KNOWN_HYPERFRAMES_BIN)
    for raw in bins:
        if not raw or os.path.sep not in raw:
            continue
        try:
            resolved = Path(raw).expanduser().resolve()
        except OSError:
            continue
        pkg_root = resolved.parent.parent
        for rel in (
            "dist/skills/media-use/audio/assets/sfx",
            "skills/media-use/audio/assets/sfx",
            "assets/sfx",
        ):
            directory = (pkg_root / rel).resolve()
            if directory.is_dir() and directory not in candidates:
                candidates.append(directory)
    return candidates


def validate_sfx_events(raw_events: Any) -> List[Dict[str, Any]]:
    """Validate bounded request.sfxEvents list and reject unsafe sample paths."""
    if raw_events is None:
        return []
    if not isinstance(raw_events, list):
        raise content_error("sfxEvents must be a list of {time, sample, level?}", "invalid_sfx_events")
    if len(raw_events) > MAX_SFX_EVENTS:
        raise content_error(f"sfxEvents exceeds {MAX_SFX_EVENTS} items", "invalid_sfx_events")
    events: List[Dict[str, Any]] = []
    for index, item in enumerate(raw_events):
        if not isinstance(item, dict):
            raise content_error(f"sfxEvents[{index}] must be an object", "invalid_sfx_events")
        raw_time = item.get("time")
        if isinstance(raw_time, bool) or not isinstance(raw_time, (int, float)) or not math.isfinite(float(raw_time)):
            raise content_error(f"sfxEvents[{index}].time must be a finite number >= 0", "invalid_sfx_events")
        cue_time = float(raw_time)
        if cue_time < 0.0 or cue_time > 600.0:
            raise content_error(f"sfxEvents[{index}].time must be within 0..600s", "invalid_sfx_events")
        raw_sample = item.get("sample")
        if not isinstance(raw_sample, str) or not raw_sample.strip() or len(raw_sample) > 255:
            raise content_error(f"sfxEvents[{index}].sample must be a non-empty string", "invalid_sfx_sample")
        sample = raw_sample.strip()
        if "\x00" in sample or "\\" in sample or sample.startswith("/") or re.match(r"^[A-Za-z]:", sample):
            raise content_error(f"sfx sample path escapes library root: {sample!r}", "path_traversal")
        if any(part in ("", ".", "..") for part in sample.split("/")):
            raise content_error(f"sfx sample path escapes or is not normalized: {sample!r}", "path_traversal")
        raw_level = item.get("level")
        if raw_level is None:
            level = 0.55
        elif isinstance(raw_level, bool) or not isinstance(raw_level, (int, float)) or not math.isfinite(float(raw_level)):
            raise content_error(f"sfxEvents[{index}].level must be a finite number (0.05..1.0)", "invalid_sfx_events")
        else:
            level = max(0.05, min(1.0, float(raw_level)))
        events.append({"time": cue_time, "sample": sample, "level": level})
    return events


def build_auto_sfx_events(duration: float) -> List[Dict[str, Any]]:
    """Build 3-4 crisp CC0/Apache-2.0 cues inside the rendered video duration."""
    dur = max(0.1, float(duration or 0.0))
    if dur >= 3.8:
        candidates = (
            (0.2, "whoosh-short", 0.55),
            (1.8, "pop", 0.52),
            (3.4, "click", 0.48),
            (5.0, "ping", 0.50),
        )
        picked = [
            {"time": t, "sample": s, "level": lvl}
            for t, s, lvl in candidates
            if t <= dur - 0.25
        ]
        return picked[:4]
    if dur >= 1.5:
        return [
            {"time": 0.2, "sample": "whoosh-short", "level": 0.55},
            {"time": round(dur * 0.45, 2), "sample": "pop", "level": 0.52},
            {"time": round(dur * 0.80, 2), "sample": "click", "level": 0.48},
        ]
    if dur >= 0.5:
        return [
            {"time": 0.12, "sample": "whoosh-short", "level": 0.55},
            {"time": round(dur * 0.60, 2), "sample": "click", "level": 0.48},
        ]
    return [{"time": 0.05, "sample": "click", "level": 0.50}]


class WorkerConfig:
    """Normalized worker settings; accepts an argparse Namespace or kwargs."""

    DEFAULTS: Dict[str, Any] = {
        "host": "127.0.0.1",
        "port": 8790,
        "public_base_url": "",
        "token": "",
        "source_root": None,
        "artifact_root": None,
        "sfx_library_root": None,
        "hyperframes_bin": None,
        "max_body_mb": 8,
        "render_concurrency": 1,
        "queue_timeout": 2.0,
        "artifact_ttl": 900.0,
        "lint": True,
        "min_timeout_ms": 120_000,
    }

    def __init__(self, source: Any = None, **overrides: Any) -> None:
        for key, default in self.DEFAULTS.items():
            value = overrides.get(key, getattr(source, key, default) if source is not None else default)
            setattr(self, key, default if value is None and default is not None else value)
        self.render_concurrency = max(1, min(4, int(self.render_concurrency or 1)))
        self.source_root = Path(self.source_root or os.getcwd()).expanduser().resolve()
        self.artifact_root = Path(self.artifact_root or default_artifact_root()).expanduser().resolve()
        self.sfx_library_root = Path(self.sfx_library_root or default_sfx_library_root()).expanduser().resolve()
        self.public_base_url = (self.public_base_url or "").rstrip("/")


class MotiRenderWorker:
    def __init__(self, config: Any = None, **overrides: Any) -> None:
        cfg = config if isinstance(config, WorkerConfig) else WorkerConfig(config, **overrides)
        self.config = cfg
        self.bind_host = cfg.host
        self.port = int(cfg.port)
        self.public_base_url = cfg.public_base_url
        self.token = cfg.token or ""
        self.source_root = cfg.source_root
        self.artifact_root = cfg.artifact_root
        self.artifact_root.mkdir(parents=True, exist_ok=True)
        self.sfx_library_root = cfg.sfx_library_root
        self.hyperframes_bin = discover_hyperframes_bin(cfg.hyperframes_bin)
        self._bundled_sfx_dirs = discover_hyperframes_sfx_dirs(self.hyperframes_bin)
        self._sfx_catalog_cache: Optional[Tuple[Optional[float], Dict[str, str]]] = None
        self.max_body_bytes = int(cfg.max_body_mb) * 1024 * 1024
        self.render_concurrency = cfg.render_concurrency
        self.queue_timeout = max(0.0, float(cfg.queue_timeout))
        self.artifact_ttl = float(cfg.artifact_ttl)
        self.min_timeout_ms = max(100, int(cfg.min_timeout_ms))
        self.run_lint = bool(cfg.lint)
        self._slots = threading.Semaphore(self.render_concurrency)
        self._active = 0
        self.artifacts: Dict[str, Dict[str, Any]] = {}
        self.lock = threading.Lock()

    # -- auth / health -------------------------------------------------
    def authorize(self, headers: Mapping[str, str]) -> bool:
        if not self.token:
            return True
        return headers.get("authorization", "") == f"Bearer {self.token}"

    @property
    def active_renders(self) -> int:
        with self.lock:
            return self._active

    def health(self) -> Dict[str, Any]:
        active = self.active_renders
        return {
            "ok": True,
            "service": SERVICE_NAME,
            "acceptedProtocols": list(ACCEPTED_PROTOCOLS),
            "hyperframesBin": list(self.hyperframes_bin),
            "hyperframesAvailable": hyperframes_available(self.hyperframes_bin),
            "ffmpegAvailable": shutil.which("ffmpeg", path=tool_path()) is not None,
            "ffprobeAvailable": shutil.which("ffprobe", path=tool_path()) is not None,
            "sfxLibraryAvailable": self.sfx_library_root.is_dir() or bool(self._bundled_sfx_dirs),
            "renderConcurrency": self.render_concurrency,
            "activeRenders": active,
            "availableRenderSlots": max(0, self.render_concurrency - active),
            "capabilities": list(CAPABILITIES),
        }


    # -- request parsing -----------------------------------------------
    def _params(self, request: Dict[str, Any]) -> Dict[str, Any]:
        quality = request.get("quality") or "looks"
        if quality not in QUALITIES:
            raise content_error(f"quality must be one of {', '.join(QUALITIES)}", "invalid_quality")
        intervals = []
        for item in request.get("motionIntervals") or []:
            try:
                start, end = float(item[0]), float(item[1])
            except (TypeError, ValueError, IndexError, KeyError):
                raise content_error("motionIntervals must be [[start, end], ...] seconds", "invalid_motion_intervals")
            if not 0 <= start < end:
                raise content_error("motionIntervals must satisfy 0 <= start < end", "invalid_motion_intervals")
            intervals.append((start, end))
        expect_audio = request.get("expectAudio")
        auto_sfx = request.get("autoSfx", False)
        if not isinstance(auto_sfx, bool):
            raise content_error("autoSfx must be a boolean", "invalid_sfx_events")
        sfx_events = validate_sfx_events(request.get("sfxEvents"))
        return {
            "width": self._bounded_int(request.get("width"), 1080, 240, 4096),
            "height": self._bounded_int(request.get("height"), 1920, 240, 4096),
            "fps": self._bounded_int(request.get("fps"), 30, 1, 60),
            "quality": quality,
            "timeout_ms": self._bounded_int(request.get("timeoutMs"), 300_000, self.min_timeout_ms, 900_000),
            "verify": request.get("verify", True) is not False,
            "expect_audio": expect_audio if isinstance(expect_audio, bool) else None,
            "strict_motion": request.get("strictMotion") is True,
            "motion_intervals": intervals,
            "sfx_events": sfx_events,
            "auto_sfx": auto_sfx,
        }

    def _materialize(self, request: Dict[str, Any], project: Path) -> Dict[str, bytes]:
        project_files = request.get("projectFiles")
        if project_files is not None and not isinstance(project_files, dict):
            raise content_error("projectFiles must map relative paths to UTF-8 text", "invalid_project_files")
        if project_files:
            if len(project_files) > MAX_PROJECT_FILES:
                raise content_error(f"projectFiles exceeds {MAX_PROJECT_FILES} files", "project_too_large")
            files: Dict[str, bytes] = {}
            total = 0
            for key, content in project_files.items():
                rel = validate_relative_path(key)
                if not isinstance(content, str):
                    raise content_error(f"projectFiles[{rel!r}] must be a UTF-8 string", "invalid_project_files")
                data = content.encode("utf-8")
                total += len(data)
                if total > self.max_body_bytes:
                    raise content_error("projectFiles exceed the configured body limit", "project_too_large")
                files[rel] = data
            self._write_files(project, files)
            return files
        inline_html = request.get("inlineHtml")
        if isinstance(inline_html, str) and inline_html.strip():
            files = {"index.html": inline_html.encode("utf-8")}
            self._write_files(project, files)
            return files
        source_path = request.get("sourcePath")
        if isinstance(source_path, str) and source_path.strip():
            files = self._read_source_path(source_path)
            self._write_files(project, files)
            return files
        source_url = str(request.get("url") or "").strip()
        if urlparse(source_url).scheme not in {"http", "https"}:
            raise content_error("provide projectFiles, inlineHtml, sourcePath, or an http(s) url visible to the worker",
                                "missing_source")
        try:
            fetch = Request(source_url, headers={"User-Agent": "Moti-Render-Worker/1"})
            with urlopen(fetch, timeout=30) as response:
                data = response.read(self.max_body_bytes + 1)
        except Exception as error:
            raise infrastructure_error(f"worker could not fetch source url: {type(error).__name__}",
                                       "source_fetch_failed") from error
        if len(data) > self.max_body_bytes:
            raise content_error("source url body exceeds the configured limit", "project_too_large")
        files = {"index.html": data}
        self._write_files(project, files)
        return files

    def _write_files(self, project: Path, files: Mapping[str, bytes]) -> None:
        root = project.resolve()
        for rel, data in files.items():
            target = project / rel
            try:
                target.parent.mkdir(parents=True, exist_ok=True)
                resolved_parent = target.parent.resolve()
                if resolved_parent != root and root not in resolved_parent.parents:
                    raise content_error(f"project file escapes the project: {rel!r}", "path_traversal")
                if target.is_symlink() or target.is_dir():
                    raise content_error(f"project path collides with a directory or link: {rel!r}", "path_invalid")
                target.write_bytes(data)
            except (NotADirectoryError, FileExistsError, IsADirectoryError) as error:
                raise content_error(f"conflicting project paths around {rel!r}", "path_invalid") from error


    def _read_source_path(self, source_path: str) -> Dict[str, bytes]:
        candidate = Path(source_path).expanduser()
        if not candidate.is_absolute():
            candidate = self.source_root / candidate
        # Resolve parent directories (macOS /var -> /private/var is fine) but
        # never follow a symlink as the source itself or inside its tree.
        if candidate.is_symlink():
            raise content_error("sourcePath must not be a symlink", "symlink_rejected")
        source = candidate.resolve()
        try:
            source.relative_to(self.source_root)
        except ValueError as error:
            raise content_error("sourcePath is outside the configured worker source root", "path_traversal") from error
        limit = max(self.max_body_bytes, 256 * 1024 * 1024)
        files: Dict[str, bytes] = {}
        total = 0
        if source.is_file():
            data = source.read_bytes()
            return {"index.html": data}
        if not source.is_dir():
            raise content_error(f"sourcePath does not exist: {source.name}", "missing_source")
        for directory, dirnames, filenames in os.walk(source, followlinks=False):
            base = Path(directory)
            for name in list(dirnames):
                if (base / name).is_symlink():
                    raise content_error(f"sourcePath contains a symlink: {name}", "symlink_rejected")
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_SOURCE_DIRS)
            for name in sorted(filenames):
                path = base / name
                if path.is_symlink():
                    raise content_error(f"sourcePath contains a symlink: {name}", "symlink_rejected")
                rel = path.relative_to(source).as_posix()
                data = path.read_bytes()
                total += len(data)
                if total > limit or len(files) >= 4096:
                    raise content_error("sourcePath project is too large", "project_too_large")
                files[rel] = data
        return files

    # -- render ----------------------------------------------------------
    def render(self, payload: Any, base_url: Optional[str] = None) -> Dict[str, Any]:
        if not isinstance(payload, dict):
            raise content_error("request body must be a JSON object")
        protocol = payload.get("protocolVersion")
        if protocol not in ACCEPTED_PROTOCOLS:
            raise content_error(f"unsupported protocolVersion; accepted: {', '.join(ACCEPTED_PROTOCOLS)}",
                                "unsupported_protocol")
        if payload.get("engine", "hyperframes") != "hyperframes":
            raise content_error("engine must be hyperframes", "unsupported_engine")
        request = payload.get("request")
        if not isinstance(request, dict):
            raise content_error("request must be an object")
        if request.get("format", "mp4") != "mp4":
            raise content_error("the HyperFrames worker produces MP4 only", "unsupported_format")
        params = self._params(request)
        artifact_id = str(uuid.uuid4())
        job_dir = self.artifact_root / "jobs" / artifact_id
        project = job_dir / "project"
        project.mkdir(parents=True)
        keep = False
        try:
            result = self._render_job(protocol, request, params, artifact_id, job_dir, project, base_url)
            keep = True
            return result
        except WorkerError as error:
            keep = bool(error.extra.get("artifactUrl"))
            error.extra["protocolVersion"] = protocol
            raise
        except Exception as error:  # unexpected I/O or tool failure: never blame the HTML
            raise infrastructure_error(f"unexpected worker failure: {type(error).__name__}",
                                       "worker_internal_error", extra={"protocolVersion": protocol}) from error
        finally:
            if not keep:
                shutil.rmtree(job_dir, ignore_errors=True)


    def _render_job(self, protocol: str, request: Dict[str, Any], params: Dict[str, Any], artifact_id: str,
                    job_dir: Path, project: Path, base_url: Optional[str]) -> Dict[str, Any]:
        files = self._materialize(request, project)
        digest = compute_content_digest(files)
        claimed = request.get("contentDigest")
        if isinstance(claimed, str) and claimed.strip() and claimed.strip().lower() != digest:
            raise content_error("contentDigest does not match the submitted project files", "digest_mismatch", 422,
                                content_digest=digest,
                                defects=[{"code": "DIGEST_MISMATCH", "timeRangeSec": None,
                                          "summary": "Submitted files differ from the client contentDigest; "
                                                     "re-collect the project and retry."}])
        composition = self._composition(request.get("composition"), project)
        entry = composition or "index.html"
        if not (project / entry).is_file():
            raise content_error("project has no index.html entry composition", "missing_index_html",
                                content_digest=digest)
        generated_manifest = not (project / "hyperframes.json").exists()
        if generated_manifest:
            (project / "hyperframes.json").write_text(json.dumps(MINIMAL_HYPERFRAMES_JSON, indent=2) + "\n",
                                                      encoding="utf-8")
        contract = parse_composition_contract((project / entry).read_text("utf-8", errors="replace"))
        resolved_sfx = self._resolve_sfx_events(params["sfx_events"]) if params["sfx_events"] else []
        output = job_dir / "render.mp4"
        keyframes = job_dir / "keyframes.png"
        env = build_subprocess_env(self.artifact_root)
        started = time.monotonic()
        report: Optional[Dict[str, Any]] = None
        sfx_mixed_count = 0
        with self._render_slot(digest):
            lint = self._lint(project, env) if self.run_lint else None
            command, log = self._run_render(project, output, composition, params, env, digest)
            if resolved_sfx or params["auto_sfx"]:
                sfx_mixed_count = self._apply_sfx_mix(
                    output, resolved_sfx, params["auto_sfx"], contract.get("duration"), env, digest
                )
            render_ms = int((time.monotonic() - started) * 1000)
            expect_audio = True if (sfx_mixed_count > 0 and params["expect_audio"] is None) else params["expect_audio"]
            try:
                if params["verify"]:
                    report = verifier.inspect_media(
                        output, expect_audio=expect_audio, expected_width=contract.get("width"),
                        expected_height=contract.get("height"), expected_duration=contract.get("duration"),
                        motion_intervals=params["motion_intervals"], strict_motion=params["strict_motion"],
                        keyframes_path=keyframes)
                else:
                    verifier.generate_keyframe_strip(output, keyframes, float(contract.get("duration") or 1.0))
            except verifier.VerifierInfrastructureError as error:
                raise infrastructure_error(f"V4 media verifier unavailable: {error}", "verifier_unavailable",
                                           content_digest=digest) from error
        has_keyframes = keyframes.is_file() and keyframes.stat().st_size > 0
        with self.lock:
            self.artifacts[artifact_id] = {"video": output, "keyframes": keyframes if has_keyframes else None,
                                           "job": job_dir, "created": time.time()}
            self._prune_artifacts_locked()
        root = (self.public_base_url or base_url or f"http://127.0.0.1:{self.port}").rstrip("/")
        artifact_url = f"{root}/v1/render/artifacts/{artifact_id}"
        keyframe_url = f"{artifact_url}/keyframes.png" if has_keyframes else None
        public = verifier.public_verification(report, digest, keyframe_url) if params["verify"] else None
        verifier.write_audit(self.artifact_root, artifact_id, {
            "artifactId": artifact_id,
            "createdAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "protocolVersion": protocol,
            "contentDigest": digest,
            "sourceFiles": {rel: hashlib.sha256(data).hexdigest() for rel, data in sorted(files.items())},
            "generatedHyperframesJson": generated_manifest,
            "composition": entry,
            "compositionContract": contract,
            "params": {k: v for k, v in params.items() if k != "motion_intervals"},
            "motionIntervals": [list(w) for w in params["motion_intervals"]],
            "command": command,
            "renderElapsedMs": render_ms,
            "sfxMixedCount": sfx_mixed_count,
            "renderLogTail": log[-4000:],
            "lint": lint,
            "mp4": {"bytes": output.stat().st_size, "sha256": verifier.sha256_file(output)},
            "verifier": report,
            "referenceSimilarity": verifier.reference_similarity_placeholder(),
            "publicVerification": public,
        })
        passed = bool(public and public["passed"])
        if public is not None and not passed:
            raise content_error("V4 media verifier rejected the render", "verifier_failed", 422,
                                defects=public["defects"], content_digest=digest,
                                extra={"artifactUrl": artifact_url, "keyframeStripUrl": keyframe_url,
                                       "verification": public, "bytes": output.stat().st_size})
        return self._success(protocol, params, digest, artifact_id, artifact_url, keyframe_url, public, output,
                             contract, render_ms, sfx_mixed_count)


    def _success(self, protocol: str, params: Dict[str, Any], digest: str, artifact_id: str, artifact_url: str,
                 keyframe_url: Optional[str], public: Optional[Dict[str, Any]], output: Path,
                 contract: Dict[str, Any], render_ms: int, sfx_mixed_count: int = 0) -> Dict[str, Any]:
        verified = bool(public and public["passed"])
        metadata: Dict[str, Any] = {
            "width": contract.get("width", params["width"]),
            "height": contract.get("height", params["height"]),
            "durationSeconds": contract.get("duration"),
            "fps": params["fps"],
            "quality": params["quality"],
            "source": "moti_html_render_request",
            "engine": "hyperframes",
            "contentDigest": digest,
            "verifiedCurrentRender": verified,
            "keyframeStripUrl": keyframe_url,
            "renderElapsedMs": render_ms,
            "sfxMixedCount": sfx_mixed_count,
        }
        if public is not None:
            metadata["verification"] = public
        response = {
            "success": True,
            "status": "passed" if verified else "rendered",
            "protocolVersion": protocol,
            "format": "mp4",
            "mimeType": "video/mp4",
            "backend": "hyperframes_cli",
            "artifactId": artifact_id,
            "artifactUrl": artifact_url,
            "keyframeStripUrl": keyframe_url,
            "bytes": output.stat().st_size,
            "contentDigest": digest,
            "verifiedCurrentRender": verified,
            "metadata": metadata,
        }
        if public is not None:
            response["verification"] = public
        return verifier.redact(response)

    @staticmethod
    def _composition(value: Any, project: Path) -> Optional[str]:
        if value is None or (isinstance(value, str) and value.strip() in ("", ".")):
            return None
        rel = validate_relative_path(value)
        if rel == "index.html":
            return None  # the root project already renders index.html; never pass it via -c
        if not rel.lower().endswith((".html", ".htm")) or not (project / rel).is_file():
            raise content_error(f"composition must name an existing .html file in the project: {rel!r}",
                                "invalid_composition")
        return rel

    class _Slot:
        def __init__(self, worker: "MotiRenderWorker", digest: str) -> None:
            self.worker = worker
            self.digest = digest

        def __enter__(self) -> None:
            worker = self.worker
            if worker.queue_timeout > 0:
                acquired = worker._slots.acquire(timeout=worker.queue_timeout)
            else:
                acquired = worker._slots.acquire(blocking=False)
            if not acquired:
                raise infrastructure_error(
                    f"all {worker.render_concurrency} render slot(s) are busy; retry shortly",
                    "render_queue_busy", content_digest=self.digest)
            with worker.lock:
                worker._active += 1

        def __exit__(self, *exc: Any) -> None:
            with self.worker.lock:
                self.worker._active -= 1
            self.worker._slots.release()

    def _render_slot(self, digest: str) -> "MotiRenderWorker._Slot":
        return MotiRenderWorker._Slot(self, digest)

    def _lint(self, project: Path, env: Dict[str, str]) -> Optional[Dict[str, Any]]:
        try:
            completed = subprocess.run([*self.hyperframes_bin, "lint", str(project), "--json"], cwd=project,
                                       env=env, capture_output=True, text=True, timeout=90, check=False)
        except FileNotFoundError as error:
            raise infrastructure_error("HyperFrames CLI is unavailable; install Node.js 22+, FFmpeg and hyperframes",
                                       "hyperframes_unavailable") from error
        except subprocess.TimeoutExpired:
            return {"ok": None, "error": "lint timed out"}
        text = completed.stdout or ""
        start = text.find("\n{")
        candidate = text[start + 1:] if start >= 0 else (text if text.lstrip().startswith("{") else "")
        try:
            data, _ = json.JSONDecoder().raw_decode(candidate.lstrip())
            if not isinstance(data, dict):
                raise ValueError("lint JSON is not an object")
        except ValueError:
            return {"ok": None, "exitCode": completed.returncode, "error": "lint output was not JSON",
                    "tail": (completed.stderr or text)[-800:]}
        findings = data.get("findings") or []
        return {"ok": data.get("ok"), "errorCount": data.get("errorCount"), "warningCount": data.get("warningCount"),
                "findings": findings[:50], "version": (data.get("_meta") or {}).get("version")}


    def _run_render(self, project: Path, output: Path, composition: Optional[str], params: Dict[str, Any],
                    env: Dict[str, str], digest: str) -> Tuple[List[str], str]:
        command = [*self.hyperframes_bin, "render", str(project), "-o", str(output),
                   "--fps", str(params["fps"]), "--quality", params["quality"]]
        if composition:
            command += ["-c", composition]
        timeout_ms = params["timeout_ms"]
        try:
            completed = subprocess.run(command, cwd=project, env=env, capture_output=True, text=True,
                                       timeout=timeout_ms / 1000, check=False)
        except FileNotFoundError as error:
            raise infrastructure_error("HyperFrames CLI is unavailable; install Node.js 22+, FFmpeg and hyperframes",
                                       "hyperframes_unavailable", content_digest=digest) from error
        except subprocess.TimeoutExpired as error:
            raise infrastructure_error(f"HyperFrames render timed out after {timeout_ms}ms", "render_timeout", 504,
                                       content_digest=digest) from error
        log = _clean_log((completed.stdout or "") + "\n" + (completed.stderr or ""))
        if completed.returncode != 0:
            lowered = log.lower()
            if completed.returncode < 0 or any(sig in lowered for sig in INFRA_SIGNATURES) \
                    or "npm err!" in lowered or "command not found" in lowered:
                raise infrastructure_error(f"render host failed ({completed.returncode}): {_tail(log, 600)}",
                                           "render_host_failed", content_digest=digest)
            raise content_error(
                f"HyperFrames render failed ({completed.returncode})", "composition_render_failed", 422,
                content_digest=digest,
                defects=[{"code": "RENDER_FAILED", "timeRangeSec": None, "summary": _tail(log, 1200)}])
        if not output.is_file() or output.stat().st_size == 0:
            raise infrastructure_error("HyperFrames exited cleanly without a non-empty MP4 artifact",
                                       "render_output_missing", content_digest=digest)
        return command, log

    # -- SFX resolution & mixing ----------------------------------------
    def _load_sfx_catalog_index(self) -> Dict[str, str]:
        catalog_path = self.sfx_library_root / "sfx-catalog.json"
        try:
            mtime: Optional[float] = catalog_path.stat().st_mtime
        except OSError:
            return {}
        with self.lock:
            if self._sfx_catalog_cache is not None and self._sfx_catalog_cache[0] == mtime:
                return self._sfx_catalog_cache[1]
        index: Dict[str, str] = {}
        try:
            raw = json.loads(catalog_path.read_text("utf-8"))
            for item in raw.get("items") or []:
                item_id = item.get("id")
                rel_path = item.get("relPath")
                if isinstance(item_id, str) and isinstance(rel_path, str) and item_id and rel_path:
                    index[item_id] = rel_path
        except (OSError, ValueError, TypeError):
            return {}
        with self.lock:
            self._sfx_catalog_cache = (mtime, index)
        return index

    def _contained_audio_file(self, root: Path, rel: str) -> Optional[Path]:
        clean_rel = validate_relative_path(rel)
        if not root.is_dir():
            return None
        resolved_root = root.resolve()
        cursor = resolved_root
        for part in PurePosixPath(clean_rel).parts:
            cursor = cursor / part
            if cursor.is_symlink():
                raise content_error(f"sfx sample must not traverse a symlink: {rel!r}", "path_traversal")
        resolved = cursor.resolve()
        try:
            resolved.relative_to(resolved_root)
        except ValueError as error:
            raise content_error(f"sfx sample escapes library root: {rel!r}", "path_traversal") from error
        if not resolved.is_file():
            return None
        if resolved.suffix.lower() not in SFX_EXTENSIONS:
            raise content_error(f"sfx sample must be an audio file: {rel!r}", "invalid_sfx_sample")
        return resolved

    def _resolve_sfx_sample(self, sample: str) -> Path:
        if "/" not in sample and sample in SFX_ALIASES:
            for candidate_rel in SFX_ALIASES[sample]:
                found = self._contained_audio_file(self.sfx_library_root, candidate_rel)
                if found is not None:
                    return found
            for candidate_rel in SFX_ALIASES[sample]:
                basename = PurePosixPath(candidate_rel).name
                for bundled in self._bundled_sfx_dirs:
                    found = self._contained_audio_file(bundled, basename)
                    if found is not None:
                        return found
        if "/" not in sample:
            catalog_rel = self._load_sfx_catalog_index().get(sample)
            if catalog_rel:
                found = self._contained_audio_file(self.sfx_library_root, catalog_rel)
                if found is not None:
                    return found
        rel = validate_relative_path(sample)
        suffix = PurePosixPath(rel).suffix.lower()
        if suffix in SFX_EXTENSIONS:
            found = self._contained_audio_file(self.sfx_library_root, rel)
            if found is not None:
                return found
            bundled_rel = rel[len("assets/sfx/"):] if rel.startswith("assets/sfx/") else (rel if "/" not in rel else "")
            if bundled_rel:
                for bundled in self._bundled_sfx_dirs:
                    found = self._contained_audio_file(bundled, bundled_rel)
                    if found is not None:
                        return found
            raise content_error(f"sfx sample not found in library: {sample!r}", "sfx_sample_not_found")
        if "/" in rel or "." in rel:
            raise content_error(f"sfx sample must be an audio file: {sample!r}", "invalid_sfx_sample")
        raise content_error(f"sfx sample not found in library: {sample!r}", "sfx_sample_not_found")

    def _resolve_sfx_events(self, events: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
        resolved: List[Dict[str, Any]] = []
        for event in events:
            resolved.append({
                "time": event["time"],
                "sample": event["sample"],
                "level": event["level"],
                "path": self._resolve_sfx_sample(event["sample"]),
            })
        return resolved

    def _apply_sfx_mix(
        self,
        output: Path,
        resolved_sfx: List[Dict[str, Any]],
        auto_sfx: bool,
        fallback_duration: Optional[float],
        env: Dict[str, str],
        digest: str,
    ) -> int:
        try:
            meta = verifier.probe(output)
        except verifier.VerifierInfrastructureError as error:
            raise infrastructure_error(f"ffprobe unavailable for SFX mixing: {error}", "ffmpeg_unavailable",
                                       content_digest=digest) from error
        except (subprocess.CalledProcessError, ValueError):
            meta = {}
        streams = meta.get("streams") or []
        video = next((s for s in streams if s.get("codec_type") == "video"), None)
        has_audio = any(s.get("codec_type") == "audio" for s in streams)
        duration = 0.0
        for candidate in (
            (video or {}).get("duration"),
            (meta.get("format") or {}).get("duration"),
            fallback_duration,
        ):
            try:
                value = float(candidate)
                if math.isfinite(value) and value > 0:
                    duration = value
                    break
            except (TypeError, ValueError):
                continue
        if duration <= 0.0:
            duration = 1.0
        cues = list(resolved_sfx)
        if not cues and auto_sfx:
            auto_candidates = build_auto_sfx_events(duration)
            try:
                cues = self._resolve_sfx_events(auto_candidates)
            except WorkerError as error:
                raise infrastructure_error(
                    f"SFX library is unavailable for autoSfx: {error.message}",
                    "sfx_library_unavailable",
                    content_digest=digest,
                ) from error
        return self._mix_sfx(output, cues, duration, has_audio, env, digest)

    def _mix_sfx(
        self,
        output: Path,
        resolved_events: List[Dict[str, Any]],
        duration: float,
        has_existing_audio: bool,
        env: Dict[str, str],
        digest: str,
    ) -> int:
        cutoff = max(0.05, duration - 0.02)
        active = [ev for ev in resolved_events if 0.0 <= ev["time"] < cutoff]
        if not active:
            return 0
        ffmpeg_bin = shutil.which("ffmpeg", path=env.get("PATH") or tool_path())
        if not ffmpeg_bin:
            raise infrastructure_error("ffmpeg is unavailable for SFX mixing", "ffmpeg_unavailable",
                                       content_digest=digest)
        mixed = output.with_suffix(".sfx.mp4")
        cmd: List[str] = [ffmpeg_bin, "-nostdin", "-v", "error", "-y", "-i", str(output)]
        for cue in active:
            cmd += ["-i", str(cue["path"])]
        if has_existing_audio:
            bed = (f"[0:a]aformat=sample_rates=48000:channel_layouts=stereo,"
                   f"apad=whole_dur={duration:.3f},atrim=0:{duration:.3f},asetpts=PTS-STARTPTS[bed]")
        else:
            bed = f"anullsrc=r=48000:cl=stereo:d={duration:.3f}[bed]"
        chains = [bed]
        for index, cue in enumerate(active):
            delay_ms = max(0, int(round(cue["time"] * 1000)))
            delay_part = f",adelay={delay_ms}:all=1" if delay_ms > 0 else ""
            chains.append(
                f"[{index + 1}:a]aformat=sample_rates=48000:channel_layouts=stereo,"
                f"volume={cue['level']:.4f}{delay_part}[s{index}]"
            )
        mix_inputs = "[bed]" + "".join(f"[s{index}]" for index in range(len(active)))
        chains.append(
            f"{mix_inputs}amix=inputs={len(active) + 1}:duration=first:dropout_transition=0:normalize=0,"
            f"loudnorm=I=-16:TP=-1.5:LRA=11,"
            f"alimiter=limit=0.84:attack=2:release=50:level=disabled,"
            f"aresample=48000,aformat=sample_rates=48000:channel_layouts=stereo,"
            f"atrim=0:{duration:.3f},asetpts=PTS-STARTPTS[aout]"
        )
        cmd += [
            "-filter_complex", ";".join(chains),
            "-map", "0:v:0", "-map", "[aout]",
            "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2",
            "-movflags", "+faststart", str(mixed),
        ]
        try:
            completed = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=120, check=False)
        except FileNotFoundError as error:
            raise infrastructure_error("ffmpeg is unavailable for SFX mixing", "ffmpeg_unavailable",
                                       content_digest=digest) from error
        except subprocess.TimeoutExpired as error:
            mixed.unlink(missing_ok=True)
            raise infrastructure_error("ffmpeg SFX mix timed out", "sfx_mix_timeout", 504,
                                       content_digest=digest) from error
        if completed.returncode != 0 or not mixed.is_file() or mixed.stat().st_size == 0:
            mixed.unlink(missing_ok=True)
            detail = _tail(_clean_log((completed.stderr or "") + "\n" + (completed.stdout or "")), 400)
            raise infrastructure_error(f"SFX audio mix failed ({completed.returncode}): {detail}",
                                       "sfx_mix_failed", content_digest=digest)
        os.replace(mixed, output)
        return len(active)

    # -- artifacts -------------------------------------------------------
    def artifact(self, artifact_id: str, keyframes: bool = False) -> Optional[Tuple[Path, str]]:
        with self.lock:
            record = self.artifacts.get(artifact_id)
            if record is None:
                return None
            path = record["keyframes"] if keyframes else record["video"]
            if path is None or not Path(path).exists():
                if not keyframes:
                    self.artifacts.pop(artifact_id, None)
                return None
            return Path(path), "image/png" if keyframes else "video/mp4"

    def _prune_artifacts_locked(self) -> None:
        cutoff = time.time() - self.artifact_ttl
        for artifact_id, record in list(self.artifacts.items()):
            if record["created"] < cutoff:
                self.artifacts.pop(artifact_id, None)
                shutil.rmtree(record["job"], ignore_errors=True)

    @staticmethod
    def _bounded_int(value: Any, fallback: int, lower: int, upper: int) -> int:
        try:
            return max(lower, min(upper, int(value)))
        except (TypeError, ValueError):
            return fallback


# Backward-compatible name used by the original MobileCode worker.
HyperFramesWorker = MotiRenderWorker

_ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def _clean_log(text: str) -> str:
    lines = []
    for raw in _ANSI.sub("", text).replace("\r", "\n").splitlines():
        line = raw.strip()
        if line and "█" not in line and "░" not in line:
            lines.append(line)
    return "\n".join(lines)


def _tail(log: str, limit: int) -> str:
    lines = log.splitlines()
    errors = [l for l in lines if re.search(r"\b(error|failed|exception|cannot|invalid)\b", l, re.I)]
    picked = errors[-8:] if errors else lines[-10:]
    return "\n".join(picked)[-limit:]


def error_payload(error: WorkerError) -> Dict[str, Any]:
    payload: Dict[str, Any] = {
        "success": False,
        "status": error.status,
        "errorKind": error.error_kind,
        "error": error.message,
        "code": error.code,
        "defects": error.defects,
        "recoveryActions": error.recovery,
    }
    if error.content_digest:
        payload["contentDigest"] = error.content_digest
    payload.update(error.extra)
    return verifier.redact(payload)


class Handler(BaseHTTPRequestHandler):
    server: "WorkerServer"

    def do_GET(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        if not self._authorized():
            self._error(auth_error())
            return
        if path == "/v1/health":
            self._json(HTTPStatus.OK, self.server.worker.health())
            return
        match = ARTIFACT_PATTERN.match(path)
        if not match:
            self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not_found"})
            return
        artifact = self.server.worker.artifact(match.group(1), keyframes=bool(match.group(2)))
        if artifact is None:
            self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "artifact_not_found"})
            return
        file_path, mime_type = artifact
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", mime_type)
        self.send_header("Content-Length", str(file_path.stat().st_size))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        with file_path.open("rb") as stream:
            shutil.copyfileobj(stream, self.wfile)

    def do_POST(self) -> None:  # noqa: N802
        if urlparse(self.path).path != "/v1/render/html":
            self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not_found"})
            return
        if not self._authorized():
            self._error(auth_error())
            return
        worker = self.server.worker
        try:
            raw = self._read_request_body(worker.max_body_bytes)
            try:
                payload = json.loads(raw.decode("utf-8"))
            except (UnicodeDecodeError, ValueError) as error:
                raise content_error("request body must be UTF-8 JSON", "invalid_json") from error
            response = worker.render(payload, base_url=self._base_url())
        except WorkerError as error:
            self._error(error)
            return
        except Exception as error:  # keep the server alive; never a traceback
            self._error(infrastructure_error(f"unexpected worker failure: {type(error).__name__}",
                                             "worker_internal_error"))
            return
        self._json(HTTPStatus.OK, response)

    def _read_request_body(self, max_body_bytes: int) -> bytes:
        te_headers = self.headers.get_all("Transfer-Encoding") or []
        codings = [
            token.strip().lower()
            for header in te_headers
            for token in header.split(",")
            if token.strip()
        ]
        if codings:
            if codings != ["chunked"]:
                self.close_connection = True
                raise content_error(
                    f"unsupported Transfer-Encoding: {', '.join(codings)}",
                    "unsupported_transfer_encoding",
                )
            return self._read_chunked_body(max_body_bytes)
        raw_length = self.headers.get("Content-Length")
        try:
            length = int(raw_length) if raw_length is not None else 0
        except ValueError as error:
            self.close_connection = True
            raise content_error("Content-Length must be a non-negative integer", "invalid_content_length") from error
        if length <= 0 or length > max_body_bytes:
            self.close_connection = True
            raise content_error("request body is empty or exceeds the configured limit", "body_too_large")
        raw = self.rfile.read(length)
        if len(raw) != length:
            self.close_connection = True
            raise content_error("truncated request body", "truncated_body")
        return raw

    def _read_chunked_body(self, max_body_bytes: int) -> bytes:
        max_line_bytes = 8192
        max_trailer_lines = 64
        chunks: List[bytes] = []
        total = 0
        while True:
            size_line = self.rfile.readline(max_line_bytes + 1)
            if not size_line or len(size_line) > max_line_bytes or not size_line.endswith(b"\n"):
                self.close_connection = True
                raise content_error("malformed chunked request body", "invalid_chunked_body")
            size_token = size_line.split(b";", 1)[0].strip()
            if not re.fullmatch(rb"[0-9A-Fa-f]+", size_token):
                self.close_connection = True
                raise content_error("malformed chunk size in chunked request body", "invalid_chunked_body")
            chunk_size = int(size_token, 16)
            if chunk_size == 0:
                for _ in range(max_trailer_lines + 1):
                    trailer = self.rfile.readline(max_line_bytes + 1)
                    if trailer in (b"\r\n", b"\n", b""):
                        break
                    if len(trailer) > max_line_bytes or not trailer.endswith(b"\n"):
                        self.close_connection = True
                        raise content_error("malformed chunked trailer", "invalid_chunked_body")
                else:
                    self.close_connection = True
                    raise content_error("too many chunked trailers", "invalid_chunked_body")
                break
            if chunk_size > max_body_bytes - total:
                self.close_connection = True
                raise content_error("request body is empty or exceeds the configured limit", "body_too_large")
            chunk = self.rfile.read(chunk_size)
            if len(chunk) != chunk_size:
                self.close_connection = True
                raise content_error("truncated chunked request body", "invalid_chunked_body")
            crlf = self.rfile.readline(4)
            if crlf not in (b"\r\n", b"\n"):
                self.close_connection = True
                raise content_error("missing CRLF after chunk data", "invalid_chunked_body")
            chunks.append(chunk)
            total += chunk_size
        raw = b"".join(chunks)
        if not raw:
            raise content_error("request body is empty or exceeds the configured limit", "body_too_large")
        return raw

    def _base_url(self) -> Optional[str]:
        host = self.headers.get("Host", "")
        return f"http://{host}" if re.fullmatch(r"[A-Za-z0-9.\-:\[\]]{1,255}", host or "") else None

    def _authorized(self) -> bool:
        return self.server.worker.authorize({key.lower(): value for key, value in self.headers.items()})

    def _error(self, error: WorkerError) -> None:
        self._json(HTTPStatus(error.http_status), error_payload(error))

    def _json(self, status: HTTPStatus, payload: Dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=True).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        if not getattr(self.server, "quiet", False):
            print(f"[moti-render-worker] {format % args}", flush=True)


class WorkerServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address: Tuple[str, int], worker: MotiRenderWorker, quiet: bool = False) -> None:
        super().__init__(address, Handler)
        self.worker = worker
        self.quiet = quiet


def _env(*keys: str, default: str = "") -> str:
    for key in keys:
        value = os.environ.get(key)
        if value:
            return value
    return default


def build_parser(description: Optional[str] = None) -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=description or __doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--host", default=_env("MOTI_HTML_WORKER_HOST", "MOBILECODE_HTML_WORKER_HOST",
                                               default="127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(_env("MOTI_HTML_WORKER_PORT", "MOBILECODE_HTML_WORKER_PORT",
                                                             default="8790")))
    parser.add_argument("--public-base-url", default=_env("MOTI_HTML_WORKER_PUBLIC_BASE_URL",
                                                          "MOBILECODE_HTML_WORKER_PUBLIC_BASE_URL"),
                        help="artifact URL prefix; default derives from the request Host header")
    parser.add_argument("--token", default=_env("MOTI_HTML_WORKER_TOKEN", "MOBILECODE_HTML_WORKER_TOKEN"))
    parser.add_argument("--source-root", default=_env("MOTI_HTML_WORKER_SOURCE_ROOT",
                                                      "MOBILECODE_HTML_WORKER_SOURCE_ROOT", default=os.getcwd()))
    parser.add_argument("--artifact-root", default=default_artifact_root())
    parser.add_argument("--sfx-library-root", default=default_sfx_library_root(),
                        help="root directory of the local HTML motion & SFX library (strictly contained)")
    parser.add_argument("--hyperframes-bin", nargs="+", default=None,
                        help="explicit CLI argv, e.g. --hyperframes-bin npx --yes hyperframes")
    parser.add_argument("--max-body-mb", type=int, default=8)
    parser.add_argument("--render-concurrency", type=int,
                        default=int(_env("MOTI_RENDER_CONCURRENCY", default="1")),
                        help="parallel Chrome/FFmpeg renders (1..4)")
    parser.add_argument("--queue-timeout", type=float, default=2.0,
                        help="seconds to wait for a free render slot before HTTP 503")
    parser.add_argument("--artifact-ttl", type=float, default=900.0)
    parser.add_argument("--min-timeout-ms", type=int, default=120_000,
                        help="floor for request.timeoutMs (phone WebView defaults of 15s are too short for MP4)")
    parser.add_argument("--no-lint", dest="lint", action="store_false")
    return parser


def main(argv: Optional[List[str]] = None, banner: str = "Moti Render Worker") -> None:
    args = build_parser().parse_args(argv)
    worker = MotiRenderWorker(args)
    server = WorkerServer((worker.bind_host, worker.port), worker)
    health = worker.health()
    print(
        f"{banner} listening on http://{worker.bind_host}:{server.server_address[1]} "
        f"(protocols: {', '.join(ACCEPTED_PROTOCOLS)}; hyperframes: {' '.join(worker.hyperframes_bin)} "
        f"available={health['hyperframesAvailable']}; concurrency: {worker.render_concurrency}; "
        f"artifacts: {worker.artifact_root})",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
