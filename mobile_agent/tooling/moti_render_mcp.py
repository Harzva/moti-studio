#!/usr/bin/env python3
"""Moti Render MCP server for Mika & BotStudio (stdlib only, stdio).

Newline-delimited JSON-RPC 2.0 over stdin/stdout implementing the MCP
``initialize`` / ``notifications/initialized`` / ``tools/list`` /
``tools/call`` subset. Tools:

  moti_worker_health      GET <worker>/v1/health
  moti_render_html_video  POST a local project (projectFiles + contentDigest)
  moti_verify_video       run the V4 decoded-media verifier on a local file
  moti_list_starters      list Moti Studio HyperFrames starter templates

Configuration: ``MOTI_RENDER_WORKER_URL`` (default http://127.0.0.1:8790),
``MOTI_HTML_WORKER_TOKEN`` (optional bearer token), and
``MOTI_HTML_WORKER_ARTIFACT_ROOT`` for local verifier audit reports.
Tool results only carry the Solver-safe verification summary.
"""

from __future__ import annotations

import json
import os
import sys
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).resolve().parent))
import moti_media_verifier as verifier  # noqa: E402
from moti_hyperframes_worker import (  # noqa: E402
    PROTOCOL_VERSION,
    compute_content_digest,
    default_artifact_root,
    parse_composition_contract,
)

SERVER_INFO = {"name": "moti-render", "version": "0.2.0"}
DEFAULT_MCP_PROTOCOL = "2024-11-05"
REPO_ROOT = Path(__file__).resolve().parents[2]
STARTER_DIR = REPO_ROOT / "mobile_agent" / "assets" / "moti_templates" / "starters"
FIXTURE_DIR = REPO_ROOT / "mobile_agent" / "qa-fixtures" / "hyperframes-poster"
# Must match collectHtmlProjectFiles() in html_render_provider.dart.
PROJECT_EXTENSIONS = (".html", ".htm", ".css", ".js", ".mjs", ".json", ".svg", ".vtt", ".txt")
SKIP_DIRS = {".git", "node_modules", "exports", "build", "tmp", "renders", ".hyperframes"}
MAX_PROJECT_BYTES = 4 * 1024 * 1024
MAX_PROJECT_FILES = 64
STARTER_CATALOG = [
    {"id": "starter_launch_16x9", "title": "Product launch (16:9)", "aspectRatio": "16:9",
     "width": 1920, "height": 1080, "durationSeconds": 6, "supportsWebCodecsDraft": False},
    {"id": "starter_vertical_9x16", "title": "Vertical promo (9:16)", "aspectRatio": "9:16",
     "width": 1080, "height": 1920, "durationSeconds": 6, "supportsWebCodecsDraft": False},
    {"id": "starter_canvas_draft", "title": "Canvas kinetic draft (16:9)", "aspectRatio": "16:9",
     "width": 1280, "height": 720, "durationSeconds": 4, "supportsWebCodecsDraft": True},
]
INFRA_RECOVERY = ["Start the worker: python3 mobile_agent/tooling/moti_hyperframes_worker.py",
                  "If the worker runs on another Mac, open the tunnel: ssh -N -L 8790:127.0.0.1:8790 <mac-host>"]


class ToolError(Exception):
    def __init__(self, message: str, payload: Optional[Dict[str, Any]] = None) -> None:
        super().__init__(message)
        self.payload = payload or {"success": False, "error": message}


def worker_url(arguments: Dict[str, Any]) -> str:
    url = str(arguments.get("workerUrl") or os.environ.get("MOTI_RENDER_WORKER_URL") or "http://127.0.0.1:8790")
    return url.rstrip("/")


def _headers(arguments: Dict[str, Any], json_body: bool = False) -> Dict[str, str]:
    headers = {"User-Agent": "Moti-Render-MCP/0.2"}
    token = arguments.get("token") or os.environ.get("MOTI_HTML_WORKER_TOKEN") or ""
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if json_body:
        headers["Content-Type"] = "application/json"
    return headers


def _infra(message: str) -> ToolError:
    return ToolError(message, {"success": False, "status": "unknown", "errorKind": "infrastructure_error",
                               "error": message, "recoveryActions": INFRA_RECOVERY})


def _http_json(url: str, arguments: Dict[str, Any], body: Optional[Dict[str, Any]] = None,
               timeout: float = 10.0) -> Dict[str, Any]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    request = Request(url, data=data, headers=_headers(arguments, body is not None),
                      method="POST" if body is not None else "GET")
    try:
        with urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode("utf-8"))
    except HTTPError as error:
        try:
            payload = json.loads(error.read().decode("utf-8"))
        except ValueError:
            payload = {"success": False, "error": f"HTTP {error.code}"}
        if error.code in (502, 503, 504):
            payload.setdefault("errorKind", "infrastructure_error")
            payload.setdefault("status", "unknown")
        payload["httpStatus"] = error.code
        raise ToolError(payload.get("error", f"HTTP {error.code}"), verifier.redact(payload))
    except (URLError, OSError, TimeoutError) as error:
        raise _infra(f"Moti Render Worker unreachable at {url}: {getattr(error, 'reason', error)}")


def collect_project_files(project_dir: Path) -> Dict[str, str]:
    """Mirror of the Dart collectHtmlProjectFiles() so digests agree."""
    root = Path(project_dir).expanduser().resolve()
    if not root.is_dir():
        raise ToolError(f"projectDir is not a directory: {project_dir}")
    files: Dict[str, str] = {}
    total = 0
    for directory, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames[:] = sorted(d for d in dirnames
                             if d not in SKIP_DIRS and not d.startswith(".mobilecode_")
                             and not (Path(directory) / d).is_symlink())
        for name in sorted(filenames):
            path = Path(directory) / name
            if path.is_symlink() or not name.lower().endswith(PROJECT_EXTENSIONS):
                continue
            text = path.read_text("utf-8", errors="replace")
            total += len(text.encode("utf-8"))
            if total > MAX_PROJECT_BYTES or len(files) >= MAX_PROJECT_FILES:
                raise ToolError("projectDir exceeds 4 MiB / 64 text files; use sourcePath for large projects")
            files[path.relative_to(root).as_posix()] = text
    if "index.html" not in files:
        raise ToolError("projectDir has no index.html")
    return files


def tool_worker_health(arguments: Dict[str, Any]) -> Dict[str, Any]:
    health = _http_json(f"{worker_url(arguments)}/v1/health", arguments, timeout=float(arguments.get("timeoutSec", 5)))
    return {"success": True, "workerUrl": worker_url(arguments), **health}


def _download(url: str, arguments: Dict[str, Any], target: Path) -> int:
    request = Request(url, headers=_headers(arguments))
    try:
        with urlopen(request, timeout=120) as response:
            data = response.read()
    except (HTTPError, URLError, OSError) as error:
        raise _infra(f"artifact download failed: {error}")
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    return len(data)


def tool_render_html_video(arguments: Dict[str, Any]) -> Dict[str, Any]:
    request: Dict[str, Any] = {"format": "mp4", "verify": arguments.get("verify", True) is not False}
    for key in ("fps", "quality", "composition", "expectAudio", "timeoutMs", "motionIntervals", "strictMotion"):
        if arguments.get(key) is not None:
            request[key] = arguments[key]
    if arguments.get("projectDir"):
        if arguments.get("useSourcePath"):
            request["sourcePath"] = str(Path(arguments["projectDir"]).expanduser().resolve())
        else:
            files = collect_project_files(Path(arguments["projectDir"]))
            request["projectFiles"] = files
            request["contentDigest"] = compute_content_digest({k: v.encode("utf-8") for k, v in files.items()})
    elif arguments.get("inlineHtml"):
        request["inlineHtml"] = str(arguments["inlineHtml"])
        request["contentDigest"] = compute_content_digest({"index.html": request["inlineHtml"].encode("utf-8")})
    elif arguments.get("sourcePath"):
        request["sourcePath"] = str(arguments["sourcePath"])
    elif arguments.get("url"):
        request["url"] = str(arguments["url"])
    else:
        raise ToolError("provide projectDir, inlineHtml, sourcePath or url")
    timeout = max(30.0, float(arguments.get("timeoutMs") or 300_000) / 1000 + 60)
    response = _http_json(f"{worker_url(arguments)}/v1/render/html", arguments,
                          {"protocolVersion": PROTOCOL_VERSION, "engine": "hyperframes", "request": request},
                          timeout=timeout)
    result = verifier.redact(response)
    output = arguments.get("outputPath")
    if output and result.get("artifactUrl"):
        target = Path(output).expanduser().resolve()
        result["outputPath"] = str(target)
        result["outputBytes"] = _download(result["artifactUrl"], arguments, target)
        if result.get("keyframeStripUrl"):
            strip = target.with_suffix(".keyframes.png")
            result["keyframeStripPath"] = str(strip)
            result["keyframeStripBytes"] = _download(result["keyframeStripUrl"], arguments, strip)
    return result


def tool_verify_video(arguments: Dict[str, Any]) -> Dict[str, Any]:
    video = Path(str(arguments.get("videoPath") or "")).expanduser()
    if not video.is_file():
        raise ToolError(f"videoPath does not exist: {video}")
    audit_root = Path(arguments.get("auditRoot") or default_artifact_root()).expanduser()
    verification_id = str(uuid.uuid4())
    keyframes = Path(arguments["keyframesPath"]).expanduser() if arguments.get("keyframesPath") else \
        audit_root / "audit" / f"{verification_id}.keyframes.png"
    intervals = [(float(a), float(b)) for a, b in (arguments.get("motionIntervals") or [])]
    contract: Dict[str, Any] = {}
    if arguments.get("compositionHtmlPath"):
        contract = parse_composition_contract(Path(arguments["compositionHtmlPath"]).read_text("utf-8", "replace"))
    try:
        report = verifier.inspect_media(video, expect_audio=arguments.get("expectAudio"),
                                        expected_width=contract.get("width"), expected_height=contract.get("height"),
                                        expected_duration=contract.get("duration"), motion_intervals=intervals,
                                        strict_motion=bool(arguments.get("strictMotion")), keyframes_path=keyframes)
    except verifier.VerifierInfrastructureError as error:
        raise ToolError(str(error), {"success": False, "status": "unknown", "errorKind": "infrastructure_error",
                                     "error": str(error)})
    strip = str(keyframes) if (report.get("keyframes") or {}).get("ok") else None
    digest = str(arguments.get("contentDigest") or "")
    public = verifier.public_verification(report, digest, strip)
    verifier.write_audit(audit_root, verification_id, {"verificationId": verification_id, "video": str(video),
                                                       "contentDigest": digest, "verifier": report,
                                                       "referenceSimilarity": verifier.reference_similarity_placeholder()})
    return {"success": True, "verificationId": verification_id, "verification": public}


def tool_list_starters(arguments: Dict[str, Any]) -> Dict[str, Any]:
    starters: List[Dict[str, Any]] = []
    for entry in STARTER_CATALOG:
        path = STARTER_DIR / f"{entry['id']}.html"
        item = dict(entry, path=str(path), available=path.is_file())
        if path.is_file():
            contract = parse_composition_contract(path.read_text("utf-8", errors="replace"))
            item.update({k: v for k, v in (("width", contract.get("width")), ("height", contract.get("height")),
                                           ("durationSeconds", contract.get("duration"))) if v})
        starters.append(item)
    fixture = FIXTURE_DIR / "index.html"
    if fixture.is_file():
        contract = parse_composition_contract(fixture.read_text("utf-8", errors="replace"))
        starters.append({"id": "qa_hyperframes_poster", "title": "Editable HTML poster (QA fixture)",
                         "aspectRatio": "16:9", "width": contract.get("width"), "height": contract.get("height"),
                         "durationSeconds": contract.get("duration"), "supportsWebCodecsDraft": False,
                         "path": str(fixture), "projectDir": str(FIXTURE_DIR), "available": True})
    return {"success": True, "starterDir": str(STARTER_DIR), "starters": starters}


_WORKER_ARGS = {
    "workerUrl": {"type": "string", "description": "Worker base URL (default MOTI_RENDER_WORKER_URL or http://127.0.0.1:8790)"},
    "token": {"type": "string", "description": "Optional bearer token (default MOTI_HTML_WORKER_TOKEN)"},
}
_INTERVALS = {"type": "array", "items": {"type": "array", "items": {"type": "number"}, "minItems": 2, "maxItems": 2},
              "description": "Seconds where motion is required, e.g. [[0, 6]]"}
TOOLS: List[Dict[str, Any]] = [
    {"name": "moti_worker_health",
     "description": "Check the Mac Moti Render Worker (HyperFrames 0.9.61 + V4 verifier): availability, render slots, capabilities.",
     "inputSchema": {"type": "object", "properties": dict(_WORKER_ARGS, timeoutSec={"type": "number"}),
                     "additionalProperties": False}},
    {"name": "moti_render_html_video",
     "description": "Render a HyperFrames HTML composition to a verified MP4. Sends projectDir text files with a canonical "
                    "contentDigest; returns artifact URLs and the Solver-safe verification summary.",
     "inputSchema": {"type": "object", "properties": dict(
         _WORKER_ARGS,
         projectDir={"type": "string", "description": "Local project folder containing index.html"},
         useSourcePath={"type": "boolean", "description": "Send projectDir as sourcePath (worker-local, keeps binary assets)"},
         inlineHtml={"type": "string"}, sourcePath={"type": "string"}, url={"type": "string"},
         fps={"type": "integer", "minimum": 1, "maximum": 60},
         quality={"type": "string", "enum": ["draft", "looks", "delivery", "standard", "high"]},
         composition={"type": "string", "description": "Relative .html composition (omit for index.html)"},
         verify={"type": "boolean", "default": True}, expectAudio={"type": "boolean"},
         strictMotion={"type": "boolean"}, motionIntervals=_INTERVALS,
         timeoutMs={"type": "integer", "minimum": 5000, "maximum": 900000},
         outputPath={"type": "string", "description": "Optional local path to download the MP4 (+ .keyframes.png)"}),
         "additionalProperties": False}},
    {"name": "moti_verify_video",
     "description": "Run the V4 decoded-media verifier (streams, blackout, frozen motion, single audio track) on a local "
                    "video and write a 4-frame keyframe strip. Raw metrics stay in the local audit file.",
     "inputSchema": {"type": "object", "required": ["videoPath"], "properties": {
         "videoPath": {"type": "string"}, "expectAudio": {"type": "boolean"}, "strictMotion": {"type": "boolean"},
         "motionIntervals": _INTERVALS, "keyframesPath": {"type": "string"}, "contentDigest": {"type": "string"},
         "compositionHtmlPath": {"type": "string", "description": "Check size/duration against this composition"},
         "auditRoot": {"type": "string"}}, "additionalProperties": False}},
    {"name": "moti_list_starters",
     "description": "List Moti Studio HyperFrames starter templates (16:9 launch, 9:16 vertical, canvas draft) and the QA poster.",
     "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False}},
]
HANDLERS = {
    "moti_worker_health": tool_worker_health,
    "moti_render_html_video": tool_render_html_video,
    "moti_verify_video": tool_verify_video,
    "moti_list_starters": tool_list_starters,
}


def _tool_result(payload: Dict[str, Any], is_error: bool) -> Dict[str, Any]:
    safe = verifier.redact(payload)
    return {"content": [{"type": "text", "text": json.dumps(safe, ensure_ascii=False, indent=2)}],
            "structuredContent": safe, "isError": is_error}


def handle(message: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Process one JSON-RPC message; returns a response or None for notifications."""
    method = message.get("method")
    msg_id = message.get("id")
    is_notification = "id" not in message
    params = message.get("params") or {}
    if method == "initialize":
        result: Any = {"protocolVersion": params.get("protocolVersion") or DEFAULT_MCP_PROTOCOL,
                       "capabilities": {"tools": {"listChanged": False}}, "serverInfo": SERVER_INFO,
                       "instructions": "Render HyperFrames HTML to verified MP4 on the Mac Moti Render Worker."}
    elif method in ("notifications/initialized", "initialized", "notifications/cancelled"):
        return None
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        name = params.get("name")
        handler = HANDLERS.get(name)
        if handler is None:
            return _rpc_error(msg_id, -32602, f"unknown tool: {name}")
        arguments = params.get("arguments") or {}
        try:
            result = _tool_result(handler(arguments), False)
        except ToolError as error:
            result = _tool_result(error.payload, True)
        except Exception as error:  # never crash the stdio loop
            result = _tool_result({"success": False, "error": f"{type(error).__name__}: {error}"}, True)
    else:
        return None if is_notification else _rpc_error(msg_id, -32601, f"method not found: {method}")
    return None if is_notification else {"jsonrpc": "2.0", "id": msg_id, "result": result}


def _rpc_error(msg_id: Any, code: int, message: str) -> Dict[str, Any]:
    return {"jsonrpc": "2.0", "id": msg_id, "error": {"code": code, "message": message}}


def serve(stdin: Any = None, stdout: Any = None) -> None:
    stdin = stdin or sys.stdin
    stdout = stdout or sys.stdout
    for line in stdin:
        line = line.strip()
        if not line:
            continue
        try:
            message = json.loads(line)
        except ValueError:
            response: Optional[Dict[str, Any]] = _rpc_error(None, -32700, "parse error")
        else:
            if isinstance(message, list):  # JSON-RPC batch
                responses = [r for r in (handle(m) if isinstance(m, dict) else
                                         _rpc_error(None, -32600, "invalid request") for m in message) if r]
                if responses:
                    stdout.write(json.dumps(responses, ensure_ascii=False) + "\n")
                    stdout.flush()
                continue
            response = handle(message) if isinstance(message, dict) else _rpc_error(None, -32600, "invalid request")
        if response is not None:
            stdout.write(json.dumps(response, ensure_ascii=False) + "\n")
            stdout.flush()


if __name__ == "__main__":
    serve()
