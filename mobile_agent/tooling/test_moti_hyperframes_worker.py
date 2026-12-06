#!/usr/bin/env python3
"""Tests for the Moti Render Worker, V4 media verifier and stdio MCP server.

Most tests drive the worker with a deterministic fake HyperFrames CLI that
encodes real MP4s through the local ffmpeg, so the decoded-media verifier
runs for real. ``RealHyperFramesE2ETest`` renders the QA poster fixture
through the actual HyperFrames 0.9.61 CLI (skipped only if it is absent or
``MOTI_SKIP_REAL_E2E=1``).
"""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import mobilecode_hyperframes_worker as legacy  # noqa: E402
import moti_hyperframes_worker as worker_mod  # noqa: E402
import moti_media_verifier as verifier  # noqa: E402
from moti_hyperframes_worker import (  # noqa: E402
    MotiRenderWorker,
    WorkerConfig,
    WorkerError,
    WorkerServer,
    compute_content_digest,
    validate_relative_path,
)

FIXTURE = HERE.parent / "qa-fixtures" / "hyperframes-poster"
MCP_SCRIPT = HERE / "moti_render_mcp.py"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
FORBIDDEN = {"rawScore", "dinoScore", "verifierWeights", "pixelDiff", "reward", "img_diff", "visual",
             "frameMetrics", "referenceSimilarity", "similarity"}

FAKE_HYPERFRAMES = r'''
import json, os, re, subprocess, sys, time
from pathlib import Path
args = sys.argv[1:]
log = os.environ.get("FAKE_HF_LOG")
if log:
    keys = ("PATH", "TMPDIR", "HYPERFRAMES_CACHE_DIR", "HYPERFRAMES_HISTORY_DIR", "NODE_COMPILE_CACHE",
            "HYPERFRAMES_BROWSER_PATH", "CI", "HYPERFRAMES_NO_UPDATE_CHECK")
    with open(log, "a") as fh:
        fh.write(json.dumps({"argv": args, "env": {k: os.environ.get(k) for k in keys}}) + "\n")
if args and args[0] == "lint":
    print("Hyperframes collects usage data (banner)")
    print(json.dumps({"ok": True, "errorCount": 0, "warningCount": 1, "findings": [{"code": "demo"}],
                      "_meta": {"version": "0.9.61-fake"}}, indent=2))
    sys.exit(0)
if not args or args[0] != "render":
    sys.exit(2)
project = Path(args[1])
out = Path(args[args.index("-o") + 1])
index = project / "index.html"
html = index.read_text() if index.exists() else ""
found = re.search(r"fake-mode:([a-z_]+)", html)
mode = found.group(1) if found else "ok"
if mode == "sleep":
    time.sleep(float(os.environ.get("FAKE_HF_SLEEP", "1.5")))
    mode = "ok"
if mode == "fail":
    print("Error: composition 'main' threw ReferenceError: gsap is not defined", file=sys.stderr)
    sys.exit(1)
if mode == "crash":
    print("Error: Failed to launch the browser process!", file=sys.stderr)
    sys.exit(1)
if mode == "hang":
    time.sleep(30)
if mode == "empty":
    sys.exit(0)
sources = {"ok": "testsrc2=size=320x180:rate=15", "black": "color=c=black:size=320x180:rate=15",
           "static": "color=c=0x406080:size=320x180:rate=15"}
subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", sources[mode] + ":duration=3",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", str(out)], check=True)
'''

FAKE_BIN: Optional[Path] = None
FAKE_DIR: Optional[tempfile.TemporaryDirectory] = None


def setUpModule() -> None:  # noqa: N802
    global FAKE_BIN, FAKE_DIR
    FAKE_DIR = tempfile.TemporaryDirectory(prefix="moti-fake-hf-")
    FAKE_BIN = Path(FAKE_DIR.name) / "hyperframes"
    FAKE_BIN.write_text(f"#!{sys.executable}\n{FAKE_HYPERFRAMES}", encoding="utf-8")
    FAKE_BIN.chmod(0o755)
    os.environ["FAKE_HF_SLEEP"] = "1.5"


def tearDownModule() -> None:  # noqa: N802
    if FAKE_DIR is not None:
        FAKE_DIR.cleanup()


def composition_html(mode: str = "ok", width: int = 320, height: int = 180, duration: float = 3) -> str:
    return ("<!doctype html><html><body><!-- fake-mode:%s -->"
            '<div id="root" data-composition-id="main" data-start="0" data-duration="%s" '
            'data-width="%d" data-height="%d"><h1>Moti</h1></div></body></html>' % (mode, duration, width, height))


def payload(request: Dict[str, Any], protocol: str = "moti.html-render.v1") -> Dict[str, Any]:
    return {"protocolVersion": protocol, "engine": "hyperframes", "request": dict({"format": "mp4"}, **request)}


def digest_of(files: Dict[str, str]) -> str:
    return compute_content_digest({k: v.encode("utf-8") for k, v in files.items()})


def walk_keys(value: Any) -> set:
    keys: set = set()
    if isinstance(value, dict):
        for key, item in value.items():
            keys.add(key)
            keys |= walk_keys(item)
    elif isinstance(value, list):
        for item in value:
            keys |= walk_keys(item)
    return keys


def ffmpeg_make(target: Path, *args: str) -> Path:
    subprocess.run([verifier.find_tool("ffmpeg"), "-nostdin", "-v", "error", "-y", *args, str(target)],
                   check=True, env=verifier.tool_env())
    return target


class WorkerTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="moti-worker-test-")
        self.tmp = Path(self._tmp.name)
        self.log = self.tmp / "fake-hf.log"
        os.environ["FAKE_HF_LOG"] = str(self.log)

    def tearDown(self) -> None:
        os.environ.pop("FAKE_HF_LOG", None)
        self._tmp.cleanup()

    def make_worker(self, **overrides: Any) -> MotiRenderWorker:
        options = dict(artifact_root=str(self.tmp / "artifacts"), source_root=str(self.tmp / "sources"),
                       hyperframes_bin=[str(FAKE_BIN)], min_timeout_ms=200, port=0)
        options.update(overrides)
        (self.tmp / "sources").mkdir(exist_ok=True)
        return MotiRenderWorker(**options)

    def fake_calls(self) -> list:
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines() if line.strip()]

    def assertWorkerError(self, worker: MotiRenderWorker, body: Dict[str, Any], kind: str, http: int,
                          code: Optional[str] = None) -> WorkerError:
        with self.assertRaises(WorkerError) as caught:
            worker.render(body)
        error = caught.exception
        self.assertEqual(error.error_kind, kind, error.message)
        self.assertEqual(error.http_status, http, error.message)
        self.assertEqual(error.status, "unknown" if kind == "infrastructure_error" else "failed")
        if code:
            self.assertEqual(error.code, code, error.message)
        return error


class ServerMixin:
    def start_server(self, worker: MotiRenderWorker) -> str:
        server = WorkerServer(("127.0.0.1", 0), worker, quiet=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)  # type: ignore[attr-defined]
        self.addCleanup(server.shutdown)  # type: ignore[attr-defined]
        return f"http://127.0.0.1:{server.server_address[1]}"

    @staticmethod
    def http(url: str, body: Optional[Dict[str, Any]] = None, token: str = "",
             timeout: float = 120) -> Tuple[int, bytes, str]:
        headers = {"Content-Type": "application/json"} if body is not None else {}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        request = urllib.request.Request(url, data=data, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.status, response.read(), response.headers.get("Content-Type", "")
        except urllib.error.HTTPError as error:
            return error.code, error.read(), error.headers.get("Content-Type", "")


class ContentDigestTest(unittest.TestCase):
    def test_canonical_algorithm_matches_manual_construction(self) -> None:
        files = {"styles/app.css": "body{margin:0}", "index.html": "<h1>Moti</h1>"}
        manual = hashlib.sha256()
        for key in sorted(files):
            data = files[key].encode("utf-8")
            manual.update(f"{key}\n{len(data)}\n".encode("utf-8") + data + b"\n")
        self.assertEqual(digest_of(files), manual.hexdigest())

    def test_cross_language_vectors_shared_with_dart(self) -> None:
        self.assertEqual(digest_of({"index.html": "<h1>Moti</h1>", "styles/app.css": "body{margin:0}"}),
                         "2a3b577efca555a9b54e51aac4ff8f63bf225ab5360a43fa7bd4a5a0dd324f11")
        # Length is the UTF-8 byte count, not the code point count.
        self.assertEqual(digest_of({"index.html": "<p>é</p>"}),
                         "bd0755b9ba12d188d7cfbc9f20053ba510fe929cde3be9649d8f71ef6dd94dc5")

    def test_order_independent_and_content_sensitive(self) -> None:
        a = {"a.html": "1", "b.css": "2"}
        self.assertEqual(digest_of(a), digest_of(dict(reversed(list(a.items())))))
        self.assertNotEqual(digest_of(a), digest_of({"a.html": "1", "b.css": "3"}))
        # Path/content boundaries are length-delimited, so these must not collide.
        self.assertNotEqual(digest_of({"ab": "c"}), digest_of({"a": "bc"}))


class PathValidationTest(unittest.TestCase):
    def test_rejects_traversal_and_absolute_paths(self) -> None:
        for bad in ("../x.html", "/etc/passwd", "a/../../b.html", "a\\b.html", "C:/x.html", "", "./a.html",
                    "a//b.html", "a/./b.html", "x\x00.html"):
            with self.subTest(path=bad), self.assertRaises(WorkerError) as caught:
                validate_relative_path(bad)
            self.assertEqual(caught.exception.error_kind, "content_error")

    def test_accepts_clean_relative_paths(self) -> None:
        self.assertEqual(validate_relative_path("compositions/intro.html"), "compositions/intro.html")
        self.assertEqual(validate_relative_path(".hidden/app.js"), ".hidden/app.js")


class DiscoveryAndEnvTest(unittest.TestCase):
    def test_discovery_order(self) -> None:
        self.assertEqual(worker_mod.discover_hyperframes_bin(["/x/hf"], {}), ["/x/hf"])
        self.assertEqual(worker_mod.discover_hyperframes_bin(None, {"MOTI_HYPERFRAMES_BIN": "npx --yes hyperframes",
                                                                    "MOBILECODE_HYPERFRAMES_BIN": "/y"}),
                         ["npx", "--yes", "hyperframes"])
        self.assertEqual(worker_mod.discover_hyperframes_bin(None, {"MOBILECODE_HYPERFRAMES_BIN": "/y/hf"}), ["/y/hf"])
        fallback = worker_mod.discover_hyperframes_bin(None, {"PATH": "/nonexistent"})
        if os.access(worker_mod.KNOWN_HYPERFRAMES_BIN, os.X_OK) and not shutil.which(
                "hyperframes", path=worker_mod.tool_path("/nonexistent")):
            self.assertEqual(fallback, [worker_mod.KNOWN_HYPERFRAMES_BIN])
        self.assertTrue(fallback)

    def test_subprocess_env_prepends_tools_and_keeps_caches_in_artifact_root(self) -> None:
        with tempfile.TemporaryDirectory() as root:
            env = worker_mod.build_subprocess_env(Path(root), {"PATH": "/usr/bin:/bin"})
            self.assertTrue(env["PATH"].startswith("/Users/mac/.local/bin:/opt/homebrew/bin:/usr/local/bin"))
            self.assertTrue(env["PATH"].endswith("/usr/bin:/bin"))
            for key in ("TMPDIR", "HYPERFRAMES_CACHE_DIR", "HYPERFRAMES_HISTORY_DIR", "NODE_COMPILE_CACHE"):
                self.assertTrue(env[key].startswith(str(Path(root).resolve())) or env[key].startswith(root), key)
                self.assertTrue(Path(env[key]).is_dir(), key)
            if os.access(CHROME, os.X_OK):
                self.assertEqual(env["HYPERFRAMES_BROWSER_PATH"], CHROME)
            # Non-interactive mode: no unbounded post-render `mdfind` desktop probe or update check.
            self.assertEqual(env["CI"], "1")
            self.assertEqual(env["HYPERFRAMES_NO_UPDATE_CHECK"], "1")
            self.assertEqual(env["HF_NO_BROWSER"], "1")
            # An inherited CI=0 must not re-enable the interactive hint path.
            self.assertEqual(worker_mod.build_subprocess_env(Path(root), {"PATH": "", "CI": "0"})["CI"], "1")

    def test_render_concurrency_is_bounded(self) -> None:
        self.assertEqual(WorkerConfig(render_concurrency=9, artifact_root=tempfile.gettempdir()).render_concurrency, 4)
        self.assertEqual(WorkerConfig(render_concurrency=0, artifact_root=tempfile.gettempdir()).render_concurrency, 1)

    def test_composition_contract_parser(self) -> None:
        contract = worker_mod.parse_composition_contract(composition_html(width=1080, height=1920, duration=6))
        self.assertEqual(contract, {"width": 1080, "height": 1920, "duration": 6.0})
        self.assertEqual(worker_mod.parse_composition_contract("<div>no root</div>"), {})


class RenderPipelineTest(WorkerTestCase):
    def test_both_protocols_accepted_and_echoed(self) -> None:
        worker = self.make_worker()
        for protocol in ("moti.html-render.v1", "mobilecode.html-render.v1"):
            with self.subTest(protocol=protocol):
                result = worker.render(payload({"inlineHtml": composition_html()}, protocol))
                self.assertTrue(result["success"])
                self.assertEqual(result["protocolVersion"], protocol)
                self.assertEqual(result["status"], "passed")
        error = self.assertWorkerError(worker, payload({"inlineHtml": "x"}, "other.v9"), "content_error", 400,
                                       "unsupported_protocol")
        self.assertIn("moti.html-render.v1", error.message)

    def test_multi_file_bundle_digest_and_generated_manifest(self) -> None:
        worker = self.make_worker()
        files = {"index.html": composition_html(), "styles/app.css": "h1{color:red}", "js/app.js": "1;"}
        result = worker.render(payload({"projectFiles": files, "contentDigest": digest_of(files)}))
        self.assertEqual(result["contentDigest"], digest_of(files))
        self.assertTrue(result["verifiedCurrentRender"])
        self.assertEqual(result["metadata"]["contentDigest"], digest_of(files))
        project = worker.artifacts[result["artifactId"]]["job"] / "project"
        self.assertEqual((project / "styles/app.css").read_text(), "h1{color:red}")
        manifest = json.loads((project / "hyperframes.json").read_text())
        self.assertIn("paths", manifest)
        # The digest covers only the submitted files, never the generated manifest.
        self.assertNotIn("hyperframes.json", files)

    def test_client_manifest_is_preserved(self) -> None:
        worker = self.make_worker()
        files = {"index.html": composition_html(), "hyperframes.json": '{"paths": {"assets": "media"}}'}
        result = worker.render(payload({"projectFiles": files}))
        project = worker.artifacts[result["artifactId"]]["job"] / "project"
        self.assertEqual(json.loads((project / "hyperframes.json").read_text()), {"paths": {"assets": "media"}})
        self.assertEqual(result["contentDigest"], digest_of(files))

    def test_inline_html_digest_is_single_index_file(self) -> None:
        html = composition_html()
        result = self.make_worker().render(payload({"inlineHtml": html}))
        self.assertEqual(result["contentDigest"], digest_of({"index.html": html}))

    def test_digest_mismatch_is_content_error(self) -> None:
        files = {"index.html": composition_html()}
        error = self.assertWorkerError(self.make_worker(), payload({"projectFiles": files, "contentDigest": "0" * 64}),
                                       "content_error", 422, "digest_mismatch")
        self.assertEqual(error.content_digest, digest_of(files))
        self.assertEqual(error.defects[0]["code"], "DIGEST_MISMATCH")
        self.assertEqual(self.fake_calls(), [], "renderer must not run on digest mismatch")

    def test_path_traversal_in_project_files_rejected(self) -> None:
        worker = self.make_worker()
        for bad in ("../escape.html", "/abs/index.html", "a/../../x.js"):
            with self.subTest(path=bad):
                self.assertWorkerError(worker, payload({"projectFiles": {"index.html": composition_html(), bad: "x"}}),
                                       "content_error", 400, "path_traversal")
        self.assertFalse((self.tmp / "escape.html").exists())
        self.assertEqual(self.fake_calls(), [])

    def test_project_size_limit_and_non_string_content(self) -> None:
        worker = self.make_worker(max_body_mb=1)
        big = {"index.html": composition_html(), "big.txt": "x" * (1024 * 1024 + 1)}
        self.assertWorkerError(worker, payload({"projectFiles": big}), "content_error", 400, "project_too_large")
        self.assertWorkerError(worker, payload({"projectFiles": {"index.html": 5}}), "content_error", 400,
                               "invalid_project_files")

    def test_render_command_contract(self) -> None:
        worker = self.make_worker()
        worker.render(payload({"inlineHtml": composition_html(), "fps": 24, "quality": "draft",
                               "composition": "index.html"}))
        files = {"index.html": composition_html(), "compositions/intro.html": composition_html()}
        worker.render(payload({"projectFiles": files, "composition": "compositions/intro.html"}))
        renders = [c for c in self.fake_calls() if c["argv"][0] == "render"]
        lints = [c for c in self.fake_calls() if c["argv"][0] == "lint"]
        first, second = renders[0]["argv"], renders[1]["argv"]
        self.assertEqual(first[0], "render")
        self.assertTrue(first[1].endswith("/project"))
        self.assertEqual(first[2:], ["-o", first[3], "--fps", "24", "--quality", "draft"])
        self.assertNotIn("-c", first, "index.html must never be passed via -c")
        self.assertEqual(second[-2:], ["-c", "compositions/intro.html"])
        self.assertEqual(second[second.index("--quality") + 1], "looks")
        self.assertEqual(lints[0]["argv"][2], "--json")
        env = renders[0]["env"]
        self.assertTrue(env["PATH"].startswith("/Users/mac/.local/bin"))
        self.assertTrue(env["TMPDIR"].startswith(str(worker.artifact_root)))
        self.assertTrue(env["HYPERFRAMES_CACHE_DIR"].startswith(str(worker.artifact_root)))
        self.assertEqual((env["CI"], env["HYPERFRAMES_NO_UPDATE_CHECK"]), ("1", "1"))
        if os.access(CHROME, os.X_OK):
            self.assertEqual(env["HYPERFRAMES_BROWSER_PATH"], CHROME)


    def test_invalid_composition_rejected(self) -> None:
        worker = self.make_worker()
        self.assertWorkerError(worker, payload({"inlineHtml": composition_html(), "composition": "../x.html"}),
                               "content_error", 400, "path_traversal")
        self.assertWorkerError(worker, payload({"inlineHtml": composition_html(), "composition": "missing.html"}),
                               "content_error", 400, "invalid_composition")

    def test_invalid_params_are_content_errors(self) -> None:
        worker = self.make_worker()
        self.assertWorkerError(worker, payload({"inlineHtml": "x", "quality": "ultra"}), "content_error", 400,
                               "invalid_quality")
        self.assertWorkerError(worker, payload({"inlineHtml": "x", "format": "gif"}), "content_error", 400,
                               "unsupported_format")
        self.assertWorkerError(worker, {"protocolVersion": "moti.html-render.v1", "engine": "remotion",
                                        "request": {}}, "content_error", 400, "unsupported_engine")
        self.assertWorkerError(worker, payload({}), "content_error", 400, "missing_source")

    def test_source_path_inside_root_and_symlink_rejection(self) -> None:
        worker = self.make_worker()
        project = self.tmp / "sources" / "poster"
        project.mkdir(parents=True)
        (project / "index.html").write_text(composition_html())
        result = worker.render(payload({"sourcePath": str(project)}))
        self.assertEqual(result["contentDigest"], digest_of({"index.html": composition_html()}))
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "index.html").write_text(composition_html())
        self.assertWorkerError(worker, payload({"sourcePath": str(outside)}), "content_error", 400, "path_traversal")
        (project / "leak.txt").symlink_to(self.tmp / "fake-hf.log")
        self.assertWorkerError(worker, payload({"sourcePath": str(project)}), "content_error", 400,
                               "symlink_rejected")

    def test_infrastructure_errors_are_unknown_not_html_failures(self) -> None:
        missing = self.make_worker(hyperframes_bin=["/nonexistent/hyperframes"])
        error = self.assertWorkerError(missing, payload({"inlineHtml": composition_html()}), "infrastructure_error",
                                       503, "hyperframes_unavailable")
        self.assertTrue(error.recovery)
        no_lint = self.make_worker(hyperframes_bin=["/nonexistent/hyperframes"], lint=False)
        self.assertWorkerError(no_lint, payload({"inlineHtml": composition_html()}), "infrastructure_error", 503,
                               "hyperframes_unavailable")
        worker = self.make_worker()
        self.assertWorkerError(worker, payload({"inlineHtml": composition_html("crash")}), "infrastructure_error",
                               503, "render_host_failed")
        self.assertWorkerError(worker, payload({"inlineHtml": composition_html("empty")}), "infrastructure_error",
                               503, "render_output_missing")
        started = time.monotonic()
        self.assertWorkerError(worker, payload({"inlineHtml": composition_html("hang"), "timeoutMs": 400}),
                               "infrastructure_error", 504, "render_timeout")
        self.assertLess(time.monotonic() - started, 20)
        self.assertWorkerError(worker, payload({"url": "http://127.0.0.1:9/index.html"}), "infrastructure_error",
                               503, "source_fetch_failed")

    def test_content_errors_carry_defects(self) -> None:
        worker = self.make_worker()
        error = self.assertWorkerError(worker, payload({"inlineHtml": composition_html("fail")}), "content_error",
                                       422, "composition_render_failed")
        self.assertEqual(error.defects[0]["code"], "RENDER_FAILED")
        self.assertIn("gsap is not defined", error.defects[0]["summary"])
        black = self.assertWorkerError(worker, payload({"inlineHtml": composition_html("black")}), "content_error",
                                       422, "verifier_failed")
        self.assertIn("BLACKOUT", [d["code"] for d in black.defects])
        self.assertEqual(set(black.extra["verification"]), set(verifier.PUBLIC_KEYS))
        self.assertFalse(black.extra["verification"]["passed"])
        static = self.assertWorkerError(worker, payload({"inlineHtml": composition_html("static")}), "content_error",
                                        422, "verifier_failed")
        self.assertIn("NO_MOTION", [d["code"] for d in static.defects])
        contract = self.assertWorkerError(worker, payload({"inlineHtml": composition_html(width=1920, height=1080)}),
                                          "content_error", 422, "verifier_failed")
        self.assertIn("VIDEO_CONTRACT", [d["code"] for d in contract.defects])

    def test_verify_false_skips_gate_but_reports_unverified(self) -> None:
        result = self.make_worker().render(payload({"inlineHtml": composition_html("black"), "verify": False}))
        self.assertTrue(result["success"])
        self.assertEqual(result["status"], "rendered")
        self.assertFalse(result["verifiedCurrentRender"])
        self.assertNotIn("verification", result)


class ConcurrencyTest(WorkerTestCase):
    def test_semaphore_rejects_overload_with_infrastructure_503(self) -> None:
        worker = self.make_worker(render_concurrency=1, queue_timeout=0.05, lint=False)
        results: Dict[str, Any] = {}

        def slow() -> None:
            results["slow"] = worker.render(payload({"inlineHtml": composition_html("sleep")}))

        thread = threading.Thread(target=slow)
        thread.start()
        deadline = time.monotonic() + 10
        while worker.active_renders == 0 and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertEqual(worker.active_renders, 1)
        health = worker.health()
        self.assertEqual((health["renderConcurrency"], health["activeRenders"], health["availableRenderSlots"]),
                         (1, 1, 0))
        error = self.assertWorkerError(worker, payload({"inlineHtml": composition_html()}), "infrastructure_error",
                                       503, "render_queue_busy")
        self.assertTrue(error.content_digest)
        thread.join(30)
        self.assertTrue(results["slow"]["success"])
        self.assertEqual(worker.active_renders, 0)
        self.assertEqual(worker.health()["availableRenderSlots"], 1)

    def test_two_slots_allow_parallel_renders(self) -> None:
        worker = self.make_worker(render_concurrency=2, queue_timeout=0.05, lint=False)
        outcomes: list = []

        def run() -> None:
            try:
                outcomes.append(worker.render(payload({"inlineHtml": composition_html("sleep")}))["success"])
            except WorkerError as error:  # pragma: no cover - reported via assertion
                outcomes.append(error.code)

        threads = [threading.Thread(target=run) for _ in range(2)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(30)
        self.assertEqual(outcomes, [True, True])


class SolverVerifierIsolationTest(WorkerTestCase):
    def test_response_only_exposes_whitelisted_verification(self) -> None:
        worker = self.make_worker()
        result = worker.render(payload({"inlineHtml": composition_html()}))
        self.assertEqual(set(result["verification"]), set(verifier.PUBLIC_KEYS))
        self.assertEqual(set(result["metadata"]["verification"]), set(verifier.PUBLIC_KEYS))
        self.assertTrue(result["verification"]["passed"])
        self.assertTrue(result["verification"]["keyframeStripUrl"].endswith("/keyframes.png"))
        self.assertFalse(walk_keys(result) & FORBIDDEN, walk_keys(result) & FORBIDDEN)
        self.assertNotIn("sha256", walk_keys(result))
        self.assertNotIn("lint", walk_keys(result))
        audit = json.loads((worker.artifact_root / "audit" / f"{result['artifactId']}.verifier.json").read_text())
        self.assertEqual(audit["contentDigest"], result["contentDigest"])
        self.assertIn("litFraction", audit["verifier"]["visual"])
        self.assertEqual(len(audit["mp4"]["sha256"]), 64)
        self.assertEqual(audit["referenceSimilarity"]["status"], "not_configured")
        self.assertEqual(audit["lint"]["warningCount"], 1)
        self.assertEqual(audit["publicVerification"], result["verification"])

    def test_public_projection_and_redaction_strip_scores(self) -> None:
        report = {"passed": False, "defects": [{"code": "BLACKOUT", "timeRangeSec": [0, 1], "summary": "s",
                                                "rawScore": 0.3}], "visual": {"x": 1}, "rawScore": 0.9,
                  "verifierWeights": [1, 2], "pixelDiff": "..."}
        public = verifier.public_verification(report, "abc", None)
        self.assertEqual(set(public), set(verifier.PUBLIC_KEYS))
        self.assertEqual(public["defects"], [{"code": "BLACKOUT", "timeRangeSec": [0.0, 1.0], "summary": "s"}])
        self.assertEqual(public["status"], "failed")
        nested = verifier.redact({"metadata": {"dinoScore": 1, "keep": [{"pixelDiff": 1, "ok": 2}]}, "reward": 3})
        self.assertEqual(nested, {"metadata": {"keep": [{"ok": 2}]}})


class HttpServerTest(WorkerTestCase, ServerMixin):
    def test_health_render_and_artifact_endpoints(self) -> None:
        base = self.start_server(self.make_worker(render_concurrency=2))
        status, body, ctype = self.http(f"{base}/v1/health")
        health = json.loads(body)
        self.assertEqual((status, ctype), (200, "application/json"))
        self.assertEqual(health["service"], "moti_hyperframes_worker")
        self.assertEqual(health["acceptedProtocols"], ["moti.html-render.v1", "mobilecode.html-render.v1"])
        self.assertEqual(health["capabilities"], ["mp4", "projectFiles", "contentDigest", "v4MediaVerifier",
                                                  "keyframeStrip"])
        self.assertTrue(health["hyperframesAvailable"])
        self.assertEqual((health["renderConcurrency"], health["activeRenders"], health["availableRenderSlots"]),
                         (2, 0, 2))
        files = {"index.html": composition_html()}
        status, body, _ = self.http(f"{base}/v1/render/html",
                                    payload({"projectFiles": files, "contentDigest": digest_of(files)},
                                            "mobilecode.html-render.v1"))
        result = json.loads(body)
        self.assertEqual(status, 200, result)
        self.assertEqual(result["protocolVersion"], "mobilecode.html-render.v1")
        self.assertTrue(result["artifactUrl"].startswith(base))
        status, video, ctype = self.http(result["artifactUrl"])
        self.assertEqual((status, ctype, len(video)), (200, "video/mp4", result["bytes"]))
        self.assertEqual(video[4:8], b"ftyp")
        status, strip, ctype = self.http(result["keyframeStripUrl"])
        self.assertEqual((status, ctype), (200, "image/png"))
        self.assertTrue(strip.startswith(b"\x89PNG\r\n\x1a\n"))
        status, _, _ = self.http(f"{base}/v1/render/artifacts/{'0' * 8}-0000-0000-0000-{'0' * 12}")
        self.assertEqual(status, 404)

    def test_http_error_classes(self) -> None:
        base = self.start_server(self.make_worker())
        status, body, _ = self.http(f"{base}/v1/render/html", payload({"inlineHtml": composition_html("crash")}))
        crash = json.loads(body)
        self.assertEqual((status, crash["status"], crash["errorKind"]), (503, "unknown", "infrastructure_error"))
        self.assertEqual(crash["protocolVersion"], "moti.html-render.v1")
        status, body, _ = self.http(f"{base}/v1/render/html", payload({"inlineHtml": composition_html("black")}))
        black = json.loads(body)
        self.assertEqual((status, black["status"], black["errorKind"]), (422, "failed", "content_error"))
        self.assertIn("BLACKOUT", [d["code"] for d in black["defects"]])
        self.assertFalse(walk_keys(black) & FORBIDDEN)
        self.assertEqual(self.http(black["keyframeStripUrl"])[0], 200, "failed renders keep a strip for repair")
        status, body, _ = self.http(f"{base}/v1/render/html", {"protocolVersion": "nope"})
        self.assertEqual((status, json.loads(body)["errorKind"]), (400, "content_error"))

    def test_bearer_auth(self) -> None:
        base = self.start_server(self.make_worker(token="s3cret"))
        status, body, _ = self.http(f"{base}/v1/health")
        denied = json.loads(body)
        self.assertEqual((status, denied["errorKind"], denied["status"]), (401, "auth_failed", "failed"))
        status, body, _ = self.http(f"{base}/v1/render/html", payload({"inlineHtml": composition_html()}))
        self.assertEqual((status, json.loads(body)["errorKind"]), (401, "auth_failed"))
        self.assertEqual(self.http(f"{base}/v1/health", token="s3cret")[0], 200)
        status, body, _ = self.http(f"{base}/v1/render/html", payload({"inlineHtml": composition_html()}),
                                    token="s3cret")
        self.assertEqual(status, 200, body)
        self.assertEqual(self.http(json.loads(body)["artifactUrl"])[0], 401)

    @staticmethod
    def _send_raw_chunked_post(host: str, port: int, raw_chunks: list[bytes],
                               path: str = "/v1/render/html",
                               extra_headers: Optional[Dict[str, str]] = None) -> Tuple[int, Dict[str, Any]]:
        header_lines = [
            f"POST {path} HTTP/1.1",
            f"Host: {host}:{port}",
            "Content-Type: application/json",
            "Transfer-Encoding: chunked",
            "Connection: close",
        ]
        for key, value in (extra_headers or {}).items():
            header_lines.append(f"{key}: {value}")
        wire = ("\r\n".join(header_lines) + "\r\n\r\n").encode("ascii") + b"".join(raw_chunks)
        with socket.create_connection((host, port), timeout=120) as sock:
            sock.sendall(wire)
            response = http.client.HTTPResponse(sock)
            response.begin()
            body = response.read()
            return response.status, json.loads(body.decode("utf-8"))

    def test_chunked_post_accepted_over_raw_http11_socket(self) -> None:
        worker = self.make_worker()
        base = self.start_server(worker)
        host, port_s = base.removeprefix("http://").split(":")
        port = int(port_s)
        files = {"index.html": composition_html(), "notes.txt": "Moti 动画 ✨"}
        raw_json = json.dumps(
            payload({"projectFiles": files, "contentDigest": digest_of(files)}),
            ensure_ascii=False,
        ).encode("utf-8")
        # Split across multiple chunks, including mid-UTF-8 byte boundaries and a chunk extension.
        split1 = 17
        split2 = raw_json.index("动画".encode("utf-8")) + 1
        parts = [raw_json[:split1], raw_json[split1:split2], raw_json[split2:]]
        framed = [
            f"{len(parts[0]):x};ext=demo\r\n".encode("ascii") + parts[0] + b"\r\n",
            f"{len(parts[1]):X}\r\n".encode("ascii") + parts[1] + b"\r\n",
            f"{len(parts[2]):x}\r\n".encode("ascii") + parts[2] + b"\r\n",
            b"0\r\nX-Trailer: ok\r\n\r\n",
        ]
        status, result = self._send_raw_chunked_post(host, port, framed)
        self.assertEqual(status, 200, result)
        self.assertTrue(result["success"])
        self.assertEqual(result["contentDigest"], digest_of(files))
        self.assertTrue(result["verifiedCurrentRender"])
        status, video, ctype = self.http(result["artifactUrl"])
        self.assertEqual((status, ctype, len(video)), (200, "video/mp4", result["bytes"]))

    def test_chunked_post_enforces_max_body_bytes_and_rejects_empty_or_malformed(self) -> None:
        worker = self.make_worker()
        worker.max_body_bytes = 256
        base = self.start_server(worker)
        host, port_s = base.removeprefix("http://").split(":")
        port = int(port_s)

        # Cumulative chunks exceeding max_body_bytes -> HTTP 400 body_too_large.
        chunk_a = b'{"protocolVersion":"moti.html-render.v1","pad":"' + (b"a" * 150)
        chunk_b = (b"b" * 150) + b'"}'
        status, body = self._send_raw_chunked_post(host, port, [
            f"{len(chunk_a):x}\r\n".encode("ascii") + chunk_a + b"\r\n",
            f"{len(chunk_b):x}\r\n".encode("ascii") + chunk_b + b"\r\n",
            b"0\r\n\r\n",
        ])
        self.assertEqual((status, body["errorKind"], body["code"]), (400, "content_error", "body_too_large"))

        # Single declared chunk header larger than max_body_bytes (no payload bytes sent) -> immediate HTTP 400.
        status, body = self._send_raw_chunked_post(host, port, [b"400000\r\n"])
        self.assertEqual((status, body["errorKind"], body["code"]), (400, "content_error", "body_too_large"))

        # Empty chunked body -> HTTP 400 body_too_large.
        status, body = self._send_raw_chunked_post(host, port, [b"0\r\n\r\n"])
        self.assertEqual((status, body["errorKind"], body["code"]), (400, "content_error", "body_too_large"))

        # Malformed hex chunk size -> HTTP 400 invalid_chunked_body.
        status, body = self._send_raw_chunked_post(host, port, [b"-5\r\nhello\r\n0\r\n\r\n"])
        self.assertEqual((status, body["errorKind"], body["code"]), (400, "content_error", "invalid_chunked_body"))

        # Server remains healthy after rejected chunked requests.
        health_status, health_body, _ = self.http(f"{base}/v1/health")
        self.assertEqual((health_status, json.loads(health_body)["ok"]), (200, True))


class LegacyWrapperTest(unittest.TestCase):
    def test_wrapper_delegates_to_moti_worker(self) -> None:
        self.assertIs(legacy.HyperFramesWorker, MotiRenderWorker)
        self.assertIs(legacy.WorkerServer, WorkerServer)
        self.assertEqual(legacy.PROTOCOL_VERSION, "mobilecode.html-render.v1")
        self.assertIn("moti.html-render.v1", legacy.ACCEPTED_PROTOCOLS)
        args = legacy.build_parser().parse_args(["--port", "9999", "--hyperframes-bin", "node", "/opt/hf.mjs",
                                                  "--render-concurrency", "3"])
        self.assertEqual((args.port, args.hyperframes_bin, args.render_concurrency),
                         (9999, ["node", "/opt/hf.mjs"], 3))
        with tempfile.TemporaryDirectory(prefix="moti-legacy-") as root:
            self.assertEqual(MotiRenderWorker(args, artifact_root=root).hyperframes_bin, ["node", "/opt/hf.mjs"])


class MediaVerifierTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = tempfile.TemporaryDirectory(prefix="moti-verifier-test-")
        cls.tmp = Path(cls._tmp.name)
        video = ["-c:v", "libx264", "-pix_fmt", "yuv420p"]
        moving = "testsrc2=size=320x180:rate=15:duration=3"
        cls.moving = ffmpeg_make(cls.tmp / "moving.mp4", "-f", "lavfi", "-i", moving, *video)
        cls.black = ffmpeg_make(cls.tmp / "black.mp4", "-f", "lavfi", "-i",
                                "color=c=black:size=320x180:rate=15:duration=3", *video)
        cls.static = ffmpeg_make(cls.tmp / "static.mp4", "-f", "lavfi", "-i",
                                 "color=c=0x406080:size=320x180:rate=15:duration=3", *video)
        sine = "sine=frequency=440:duration=3"
        cls.one_audio = ffmpeg_make(cls.tmp / "one_audio.mp4", "-f", "lavfi", "-i", moving, "-f", "lavfi", "-i",
                                    sine, *video, "-c:a", "aac", "-shortest")
        cls.two_audio = ffmpeg_make(cls.tmp / "two_audio.mp4", "-f", "lavfi", "-i", moving, "-f", "lavfi", "-i",
                                    sine, "-f", "lavfi", "-i", "sine=frequency=220:duration=3", "-map", "0:v",
                                    "-map", "1:a", "-map", "2:a", *video, "-c:a", "aac", "-shortest")

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def codes(self, movie: Path, **kwargs: Any) -> list:
        return [d["code"] for d in verifier.inspect_media(movie, **kwargs)["defects"]]

    def test_moving_silent_video_passes_with_keyframe_strip(self) -> None:
        strip = self.tmp / "moving.keyframes.png"
        report = verifier.inspect_media(self.moving, keyframes_path=strip, expected_width=320, expected_height=180,
                                        expected_duration=3)
        self.assertTrue(report["passed"], report["defects"])
        self.assertEqual(report["streams"]["audioStreams"], 0)
        self.assertTrue(report["keyframes"]["ok"])
        self.assertTrue(strip.read_bytes().startswith(b"\x89PNG"))
        probe = verifier.probe(strip)["streams"][0]
        self.assertEqual((probe["width"], probe["height"]), (1280, 180))

    def test_blackout_and_no_motion(self) -> None:
        black = verifier.inspect_media(self.black)
        self.assertIn("BLACKOUT", [d["code"] for d in black["defects"]])
        self.assertEqual(black["defects"][0]["timeRangeSec"][0], 0.0)
        self.assertEqual(self.codes(self.static), ["NO_MOTION"])

    def test_frozen_motion_inside_declared_motion_window(self) -> None:
        self.assertIn("FROZEN_MOTION", self.codes(self.static, motion_intervals=[(0.0, 3.0)]))
        self.assertNotIn("FROZEN_MOTION", self.codes(self.moving, motion_intervals=[(0.0, 3.0)]))

    def test_single_audio_track_rules(self) -> None:
        self.assertEqual(self.codes(self.one_audio, expect_audio=True), [])
        self.assertEqual(self.codes(self.two_audio), ["MULTIPLE_AUDIO_TRACKS"])
        self.assertEqual(self.codes(self.moving, expect_audio=True), ["AUDIO_MISSING"])
        self.assertEqual(self.codes(self.moving, expect_audio=False), [])

    def test_contract_and_undecodable(self) -> None:
        self.assertEqual(self.codes(self.moving, expected_width=640), ["VIDEO_CONTRACT"])
        broken = self.tmp / "broken.mp4"
        broken.write_bytes(b"not a video at all")
        self.assertEqual(self.codes(broken), ["UNDECODABLE_MEDIA"])
        self.assertEqual(self.codes(self.tmp / "missing.mp4"), ["UNDECODABLE_MEDIA"])


class SfxMixingTest(WorkerTestCase):
    def _build_sfx_library(self) -> Path:
        lib = self.tmp / "sfx-lib"
        hf_sfx = lib / "repos" / "heygen-com__hyperframes" / "skills" / "media-use" / "audio" / "assets" / "sfx"
        hf_sfx.mkdir(parents=True)
        demo = lib / "repos" / "demo"
        demo.mkdir(parents=True)
        for name, freq in (("click.mp3", 1200), ("pop.mp3", 800), ("whoosh-short.mp3", 440), ("ping.mp3", 1600)):
            ffmpeg_make(hf_sfx / name, "-f", "lavfi", "-i", f"sine=frequency={freq}:duration=0.25",
                        "-c:a", "libmp3lame", "-q:a", "4")
        ffmpeg_make(demo / "chime.wav", "-f", "lavfi", "-i", "sine=frequency=960:duration=0.3",
                    "-ar", "44100", "-ac", "1")
        catalog = {
            "schema": "wemediabot.sfx-catalog/1",
            "items": [
                {"id": "demo-chime-01", "relPath": "repos/demo/chime.wav", "commercialSafe": True, "license": "CC0-1.0"}
            ],
        }
        (lib / "sfx-catalog.json").write_text(json.dumps(catalog), encoding="utf-8")
        return lib

    def test_sfx_path_traversal_symlink_and_bounds_rejected(self) -> None:
        lib = self._build_sfx_library()
        outside = self.tmp / "secret.wav"
        ffmpeg_make(outside, "-f", "lavfi", "-i", "sine=frequency=300:duration=0.2")
        (lib / "repos" / "demo" / "escape.wav").symlink_to(outside)
        worker = self.make_worker(sfx_library_root=str(lib))
        for bad in ("../secret.wav", "../../etc/passwd", "/etc/passwd", str(outside), "repos/../../secret.wav",
                    "repos\\demo\\chime.wav", "C:/secret.wav", "click\x00.mp3", "./click.mp3",
                    "repos/demo//chime.wav", "repos/demo/escape.wav"):
            with self.subTest(sample=bad):
                self.assertWorkerError(
                    worker,
                    payload({"inlineHtml": composition_html(), "sfxEvents": [{"time": 0.2, "sample": bad}]}),
                    "content_error", 400, "path_traversal",
                )
        self.assertWorkerError(
            worker,
            payload({"inlineHtml": composition_html(), "sfxEvents": [{"time": 0.2, "sample": "sfx-catalog.json"}]}),
            "content_error", 400, "invalid_sfx_sample",
        )
        too_many = [{"time": i * 0.05, "sample": "click"} for i in range(41)]
        self.assertWorkerError(
            worker, payload({"inlineHtml": composition_html(), "sfxEvents": too_many}),
            "content_error", 400, "invalid_sfx_events",
        )
        self.assertWorkerError(
            worker, payload({"inlineHtml": composition_html(), "sfxEvents": [{"time": -0.5, "sample": "click"}]}),
            "content_error", 400, "invalid_sfx_events",
        )
        self.assertEqual(self.fake_calls(), [], "renderer must not run when sfxEvents are rejected")

    def test_real_ffmpeg_sfx_mixing_produces_verified_single_aac_mp4(self) -> None:
        lib = self._build_sfx_library()
        worker = self.make_worker(sfx_library_root=str(lib))
        result = worker.render(payload({
            "inlineHtml": composition_html(),
            "sfxEvents": [
                {"time": 0.2, "sample": "whoosh-short", "level": 0.6},
                {"time": 1.1, "sample": "demo-chime-01", "level": 0.55},
                {"time": 2.1, "sample": "repos/demo/chime.wav", "level": 0.45},
            ],
        }))
        self.assertTrue(result["success"])
        self.assertTrue(result["verifiedCurrentRender"])
        self.assertEqual(result["metadata"]["sfxMixedCount"], 3)
        self.assertFalse(walk_keys(result) & FORBIDDEN)
        video_path = worker.artifacts[result["artifactId"]]["video"]
        streams = verifier.probe(video_path)["streams"]
        video_streams = [s for s in streams if s.get("codec_type") == "video"]
        audio_streams = [s for s in streams if s.get("codec_type") == "audio"]
        self.assertEqual(len(video_streams), 1)
        self.assertEqual(len(audio_streams), 1)
        self.assertEqual(audio_streams[0]["codec_name"], "aac")
        self.assertEqual(str(audio_streams[0]["sample_rate"]), "48000")
        self.assertEqual(int(audio_streams[0]["channels"]), 2)
        self.assertEqual(audio_streams[0].get("channel_layout"), "stereo")
        report = verifier.inspect_media(video_path, expect_audio=True, expected_width=320, expected_height=180,
                                        expected_duration=3.0)
        self.assertTrue(report["passed"], report["defects"])
        self.assertEqual(report["streams"]["audioStreams"], 1)

    def test_auto_sfx_places_cues_and_mixes_verified_audio(self) -> None:
        lib = Path(worker_mod.DEFAULT_SFX_LIBRARY_ROOT)
        if not (lib / "sfx-catalog.json").is_file():
            lib = self._build_sfx_library()
        worker = self.make_worker(sfx_library_root=str(lib))
        result = worker.render(payload({"inlineHtml": composition_html(), "autoSfx": True}))
        self.assertTrue(result["success"])
        self.assertTrue(result["verifiedCurrentRender"])
        self.assertGreaterEqual(result["metadata"]["sfxMixedCount"], 3)
        self.assertFalse(walk_keys(result) & FORBIDDEN)
        video_path = worker.artifacts[result["artifactId"]]["video"]
        streams = verifier.probe(video_path)["streams"]
        audio_streams = [s for s in streams if s.get("codec_type") == "audio"]
        self.assertEqual(len(audio_streams), 1)
        self.assertEqual((audio_streams[0]["codec_name"], str(audio_streams[0]["sample_rate"]),
                          int(audio_streams[0]["channels"])), ("aac", "48000", 2))
        audit = json.loads((worker.artifact_root / "audit" / f"{result['artifactId']}.verifier.json").read_text())
        self.assertEqual(audit["sfxMixedCount"], result["metadata"]["sfxMixedCount"])


class McpStdioTest(WorkerTestCase, ServerMixin):
    def test_initialize_list_and_call_tools(self) -> None:
        worker = self.make_worker()
        base = self.start_server(worker)
        project = self.tmp / "mcp-project"
        project.mkdir()
        (project / "index.html").write_text(composition_html())
        (project / "app.css").write_text("h1{color:#fff}")
        (project / "node_modules").mkdir()
        (project / "node_modules" / "skip.js").write_text("ignored")
        output = self.tmp / "out" / "render.mp4"
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "mika"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "moti_worker_health", "arguments": {}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "moti_list_starters", "arguments": {}}},
            {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {
                "name": "moti_render_html_video",
                "arguments": {"projectDir": str(project), "fps": 15, "quality": "draft", "outputPath": str(output)}}},
            {"jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": {
                "name": "moti_verify_video", "arguments": {"videoPath": str(output), "auditRoot": str(self.tmp / "mcp")}}},
            {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {
                "name": "moti_worker_health", "arguments": {"workerUrl": "http://127.0.0.1:9"}}},
            {"jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": {"name": "nope", "arguments": {}}},
            {"jsonrpc": "2.0", "id": 9, "method": "resources/unknown"},
        ]
        env = dict(os.environ, MOTI_RENDER_WORKER_URL=base, MOTI_HTML_WORKER_ARTIFACT_ROOT=str(self.tmp / "mcp"))
        completed = subprocess.run([sys.executable, str(MCP_SCRIPT)], input="\n".join(json.dumps(m) for m in messages)
                                   + "\nnot json\n", capture_output=True, text=True, timeout=180, env=env)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        responses = [json.loads(line) for line in completed.stdout.splitlines() if line.strip()]
        by_id = {r.get("id"): r for r in responses}
        self.assertEqual(len(responses), 10, completed.stdout[-2000:])  # 9 replies + parse error, no notification
        self.assertEqual(by_id[1]["result"]["protocolVersion"], "2025-06-18")
        self.assertIn("tools", by_id[1]["result"]["capabilities"])
        names = [tool["name"] for tool in by_id[2]["result"]["tools"]]
        self.assertEqual(names, ["moti_worker_health", "moti_render_html_video", "moti_verify_video",
                                 "moti_list_starters"])
        for tool in by_id[2]["result"]["tools"]:
            self.assertEqual(tool["inputSchema"]["type"], "object")
        health = by_id[3]["result"]
        self.assertFalse(health["isError"])
        self.assertEqual(health["structuredContent"]["service"], "moti_hyperframes_worker")
        self.assertEqual(json.loads(health["content"][0]["text"])["ok"], True)
        starters = by_id[4]["result"]["structuredContent"]["starters"]
        self.assertEqual([s["id"] for s in starters[:3]], ["starter_launch_16x9", "starter_vertical_9x16",
                                                          "starter_canvas_draft"])
        self.assertIn("qa_hyperframes_poster", [s["id"] for s in starters])
        render = by_id[5]["result"]
        self.assertFalse(render["isError"], render["content"][0]["text"])
        rendered = render["structuredContent"]
        expected_files = {"index.html": composition_html(), "app.css": "h1{color:#fff}"}
        self.assertEqual(rendered["contentDigest"], digest_of(expected_files))
        self.assertTrue(rendered["verification"]["passed"])
        self.assertGreater(rendered["outputBytes"], 0)
        self.assertTrue(Path(rendered["keyframeStripPath"]).read_bytes().startswith(b"\x89PNG"))
        self.assertFalse(walk_keys(rendered) & FORBIDDEN)
        verified = by_id[6]["result"]["structuredContent"]
        self.assertEqual(set(verified["verification"]), set(verifier.PUBLIC_KEYS))
        self.assertTrue(verified["verification"]["passed"])
        self.assertTrue((self.tmp / "mcp" / "audit" / f"{verified['verificationId']}.verifier.json").is_file())
        offline = by_id[7]["result"]
        self.assertTrue(offline["isError"])
        self.assertEqual((offline["structuredContent"]["errorKind"], offline["structuredContent"]["status"]),
                         ("infrastructure_error", "unknown"))
        self.assertEqual(by_id[8]["error"]["code"], -32602)
        self.assertEqual(by_id[9]["error"]["code"], -32601)
        self.assertEqual(by_id[None]["error"]["code"], -32700)


def _real_hyperframes() -> Optional[list]:
    if os.environ.get("MOTI_SKIP_REAL_E2E") == "1":
        return None
    command = worker_mod.discover_hyperframes_bin(None, {k: v for k, v in os.environ.items()
                                                         if k not in ("MOTI_HYPERFRAMES_BIN",
                                                                      "MOBILECODE_HYPERFRAMES_BIN")})
    return command if command[0] != "npx" and worker_mod.hyperframes_available(command) else None


@unittest.skipIf(_real_hyperframes() is None, "HyperFrames CLI not installed (or MOTI_SKIP_REAL_E2E=1)")
class RealHyperFramesE2ETest(unittest.TestCase, ServerMixin):
    def test_poster_fixture_renders_verified_mp4(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="moti-real-e2e-")
        self.addCleanup(tmp.cleanup)
        worker = MotiRenderWorker(artifact_root=str(Path(tmp.name) / "artifacts"), hyperframes_bin=_real_hyperframes(),
                                  port=0)
        base = self.start_server(worker)
        files = {p.relative_to(FIXTURE).as_posix(): p.read_text("utf-8") for p in sorted(FIXTURE.rglob("*"))
                 if p.is_file() and ".hyperframes" not in p.relative_to(FIXTURE).parts}
        self.assertIn("index.html", files)
        digest = digest_of(files)
        started = time.monotonic()
        status, body, _ = self.http(f"{base}/v1/render/html", payload({
            "projectFiles": files, "contentDigest": digest, "fps": 15, "quality": "draft", "timeoutMs": 600000,
            "width": 1920, "height": 1080}), timeout=700)
        elapsed = time.monotonic() - started
        result = json.loads(body)
        self.assertEqual(status, 200, result)
        self.assertEqual(result["status"], "passed")
        self.assertTrue(result["verifiedCurrentRender"])
        self.assertEqual(result["contentDigest"], digest)
        self.assertEqual(result["verification"], {"passed": True, "status": "passed", "contentDigest": digest,
                                                  "defects": [], "keyframeStripUrl": result["keyframeStripUrl"]})
        status, video, _ = self.http(result["artifactUrl"], timeout=60)
        self.assertEqual(status, 200)
        self.assertGreater(len(video), 10_000)
        self.assertEqual(video[4:8], b"ftyp")
        status, strip, _ = self.http(result["keyframeStripUrl"], timeout=60)
        self.assertEqual(status, 200)
        self.assertTrue(strip.startswith(b"\x89PNG\r\n\x1a\n"))
        mp4_path = Path(tmp.name) / "poster.mp4"
        mp4_path.write_bytes(video)
        strip_path = Path(tmp.name) / "poster.keyframes.png"
        strip_path.write_bytes(strip)
        stream = verifier.probe(mp4_path)["streams"][0]
        strip_probe = verifier.probe(strip_path)["streams"][0]
        self.assertEqual((stream["codec_name"], stream["width"], stream["height"]), ("h264", 1920, 1080))
        self.assertEqual(strip_probe["width"], 1280)
        audit = json.loads((worker.artifact_root / "audit" / f"{result['artifactId']}.verifier.json").read_text())
        self.assertTrue(audit["verifier"]["passed"])
        self.assertEqual(audit["lint"]["version"], "0.9.61")
        keep = os.environ.get("MOTI_E2E_KEEP_DIR")
        if keep:
            Path(keep).mkdir(parents=True, exist_ok=True)
            shutil.copy2(mp4_path, Path(keep) / mp4_path.name)
            shutil.copy2(strip_path, Path(keep) / strip_path.name)
            shutil.copy2(worker.artifact_root / "audit" / f"{result['artifactId']}.verifier.json",
                         Path(keep) / "poster.verifier.json")
        sys.stderr.write(
            f"\n[real-e2e] hyperframes={audit['lint']['version']} mp4_bytes={len(video)} "
            f"mp4={stream['width']}x{stream['height']} {stream['codec_name']} {stream.get('avg_frame_rate')} "
            f"duration={audit['verifier']['streams']['duration']}s keyframes_png_bytes={len(strip)} "
            f"keyframes={strip_probe['width']}x{strip_probe['height']} verifier={result['verification']['status']} "
            f"defects={len(result['verification']['defects'])} digest={digest[:16]} elapsed={elapsed:.1f}s\n")


if __name__ == "__main__":
    unittest.main()
