#!/usr/bin/env python3
"""Moti Studio V4 decoded-media verifier (stdlib only, Python 3.9+).

Adapted from the OpenMotion V4 ``media.py`` gate: it inspects the decoded
pixels and stream layout of a rendered MP4 and reports observable defects.

Two views of the same verification exist on purpose:

* ``inspect_media()`` returns the full raw audit report (frame metrics,
  stream metadata, hashes). It is written only to the worker-side audit
  directory ``<artifact_root>/audit/<artifact_id>.verifier.json``.
* ``public_verification()`` projects that report into the strict
  Solver-facing summary ``{passed, status, contentDigest, defects,
  keyframeStripUrl}``. Raw metrics, similarity scores, verifier weights and
  pixel diff maps never leave the worker.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

VISUAL_HZ = 8
WIDTH, HEIGHT = 128, 72
MIN_ANALYZED_FRAMES = VISUAL_HZ  # at least one second of decoded picture
MAX_ANALYZED_SECONDS = 120
FROZEN_MIN_SECONDS = 1.75
BLACKOUT_MIN_FRAMES = 5
EXTRA_PATH = ("/Users/mac/.local/bin", "/opt/homebrew/bin", "/usr/local/bin")
PUBLIC_KEYS = ("passed", "status", "contentDigest", "defects", "keyframeStripUrl")
FORBIDDEN_PUBLIC_KEYS = frozenset(
    {
        "rawScore",
        "dinoScore",
        "verifierWeights",
        "pixelDiff",
        "pixelDiffMap",
        "reward",
        "img_diff",
        "similarity",
        "referenceSimilarity",
        "frameMetrics",
        "visual",
    }
)

DEFECT_SUMMARIES = {
    "NO_VIDEO_STREAM": "The file has no decodable video stream.",
    "UNDECODABLE_MEDIA": "The rendered file could not be probed or decoded.",
    "ZERO_DURATION": "The video stream has no playable duration.",
    "VIDEO_CONTRACT": "Rendered size or duration differs from the composition contract.",
    "MULTIPLE_AUDIO_TRACKS": "More than one audio track is present; deliver a single clean track.",
    "AUDIO_MISSING": "An audio track was expected but the file is silent.",
    "PICTURE_INSUFFICIENT": "Too few decoded frames to judge the picture.",
    "BLACKOUT": "The stage goes black in this time range.",
    "FROZEN_MOTION": "Motion was expected here but the picture is frozen.",
    "NO_MOTION": "Nothing moves in the whole video; check that the timeline drives the scene.",
}


class VerifierInfrastructureError(RuntimeError):
    """ffmpeg/ffprobe are unavailable or crashed: the verdict is unknown."""


def tool_env(base: Optional[Dict[str, str]] = None) -> Dict[str, str]:
    env = dict(os.environ if base is None else base)
    parts = [p for p in env.get("PATH", "").split(os.pathsep) if p]
    env["PATH"] = os.pathsep.join([*EXTRA_PATH, *[p for p in parts if p not in EXTRA_PATH]])
    return env


def find_tool(name: str) -> str:
    found = shutil.which(name, path=tool_env()["PATH"])
    if not found:
        raise VerifierInfrastructureError(f"{name} is not installed or not on PATH")
    return found


def _run(argv: Sequence[str], timeout: float = 180) -> bytes:
    try:
        completed = subprocess.run(
            list(argv), capture_output=True, timeout=timeout, env=tool_env(), check=False
        )
    except FileNotFoundError as error:
        raise VerifierInfrastructureError(f"{argv[0]} is unavailable") from error
    except subprocess.TimeoutExpired as error:
        raise VerifierInfrastructureError(f"{Path(argv[0]).name} timed out") from error
    if completed.returncode != 0:
        detail = completed.stderr.decode("utf-8", "replace").strip()[-600:]
        raise subprocess.CalledProcessError(completed.returncode, argv, completed.stdout, detail)
    return completed.stdout


def fmt(seconds: float) -> float:
    return round(float(seconds), 3)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def spans(mask: Sequence[bool]) -> List[Tuple[int, int]]:
    """Half-open [start, end) index runs where ``mask`` is true."""
    result: List[Tuple[int, int]] = []
    start: Optional[int] = None
    for index, value in enumerate(mask):
        if value and start is None:
            start = index
        elif not value and start is not None:
            result.append((start, index))
            start = None
    if start is not None:
        result.append((start, len(mask)))
    return result


def membership(times: Sequence[float], intervals: Iterable[Tuple[float, float]]) -> List[bool]:
    ranges = list(intervals)
    return [any(a <= t < b for a, b in ranges) for t in times]


def probe(movie: Path) -> Dict[str, Any]:
    raw = _run([find_tool("ffprobe"), "-v", "error", "-show_streams", "-show_format", "-of", "json", str(movie)], 60)
    return json.loads(raw.decode("utf-8", "replace") or "{}")


def decode_gray_frames(movie: Path, duration: float) -> List[bytes]:
    limit = min(MAX_ANALYZED_SECONDS, max(duration, 0.0) + 1.0)
    raw = _run(
        [
            find_tool("ffmpeg"), "-nostdin", "-v", "error", "-threads", "2", "-t", f"{limit:.3f}",
            "-i", str(movie), "-map", "0:v:0",
            "-vf", f"fps={VISUAL_HZ},scale={WIDTH}:{HEIGHT}:flags=area,format=gray",
            "-an", "-pix_fmt", "gray", "-f", "rawvideo", "-",
        ],
        300,
    )
    size = WIDTH * HEIGHT
    return [raw[i * size:(i + 1) * size] for i in range(len(raw) // size)]


def _crop(frame: bytes, rows: Tuple[int, int], cols: Tuple[int, int]) -> bytes:
    return b"".join(frame[r * WIDTH + cols[0]:r * WIDTH + cols[1]] for r in range(*rows))


_LIT_TABLE = bytes(0 if value <= 16 else 1 for value in range(256))


def _lit_fraction(pixels: bytes) -> float:
    return pixels.translate(_LIT_TABLE).count(1) / max(1, len(pixels))


def _delta_stats(a: bytes, b: bytes) -> Tuple[float, float]:
    total = 0
    large = 0
    for x, y in zip(a, b):
        d = x - y if x >= y else y - x
        total += d
        if d > 3:
            large += 1
    n = max(1, len(a))
    return total / n, large / n


def _abs_diff(a: bytes, b: bytes) -> List[int]:
    return [x - y if x >= y else y - x for x, y in zip(a, b)]


def _tile_peak(diff: List[int], width: int, height: int, tile_h: int = 8, tile_w: int = 14) -> float:
    peak = 0.0
    for top in range(0, height - tile_h + 1, tile_h):
        for left in range(0, width - tile_w + 1, tile_w):
            acc = 0
            for row in range(top, top + tile_h):
                base = row * width + left
                acc += sum(diff[base:base + tile_w])
            peak = max(peak, acc / (tile_h * tile_w))
    return peak


def analyze_visual(
    frames: List[bytes],
    motion_intervals: Sequence[Tuple[float, float]] = (),
    still_intervals: Sequence[Tuple[float, float]] = (),
) -> Dict[str, Any]:
    """Blackout and frozen-motion windows on an 8 Hz 128x72 luma proxy."""
    count = len(frames)
    if count < MIN_ANALYZED_FRAMES:
        return {"analyzedFrames": count, "sampleFps": VISUAL_HZ, "blackouts": [], "frozenWindows": [],
                "motionPairs": 0, "tooShort": True}
    region = "center" if motion_intervals else "stage"
    rows, cols = ((17, 50), (39, 89)) if region == "center" else ((12, 60), (8, 120))
    region_w, region_h = cols[1] - cols[0], rows[1] - rows[0]
    seconds = [i / VISUAL_HZ for i in range(count)]
    lit = [_lit_fraction(f) for f in frames]
    center_lit = [_lit_fraction(_crop(f, (17, 50), (39, 89))) for f in frames]
    dark = [c < 0.018 and l < 0.032 for c, l in zip(center_lit, lit)]
    blackouts = []
    for a, b in spans(dark):
        if b - a >= BLACKOUT_MIN_FRAMES:
            window = sorted(lit[a:b])
            blackouts.append({"start": fmt(a / VISUAL_HZ), "end": fmt(b / VISUAL_HZ),
                              "medianLitFraction": fmt(window[len(window) // 2])})

    content = [_crop(f, rows, cols) for f in frames]
    quiet: List[bool] = []
    pair_means: List[float] = []
    for i in range(count - 1):
        mean_delta, large_fraction = _delta_stats(content[i], content[i + 1])
        pair_means.append(fmt(mean_delta))
        quiet.append(mean_delta <= 0.45 and large_fraction <= 0.025)
    active = membership(seconds, motion_intervals) if motion_intervals else [True] * count
    still = membership(seconds, still_intervals)
    active = [a and not s for a, s in zip(active, still)]
    flat = [quiet[i] and active[i] and active[i + 1] and not dark[i] and not dark[i + 1] for i in range(count - 1)]
    frozen = []
    for a, b in spans(flat):
        if (b - a) / VISUAL_HZ < FROZEN_MIN_SECONDS:
            continue
        # A slow camera move has small per-frame deltas but accumulates change.
        samples = list(range(a, b + 1, VISUAL_HZ)) + [b]
        drift = 0.0
        local = 0.0
        for index in samples:
            diff = _abs_diff(content[index], content[a])
            drift = max(drift, sum(diff) / max(1, len(diff)))
            if region == "stage":
                local = max(local, _tile_peak(diff, region_w, region_h))
        if drift <= 1.25 and local <= 0.8:
            entry = {"start": fmt(a / VISUAL_HZ), "end": fmt(b / VISUAL_HZ), "accumulatedLumaDelta": fmt(drift)}
            if region == "stage":
                entry["peakTileDelta"] = fmt(local)
            frozen.append(entry)
    total_drift = max(sum(_abs_diff(content[i], content[0])) / max(1, len(content[0]))
                      for i in range(0, count, max(1, VISUAL_HZ // 2)))
    return {
        "analyzedFrames": count,
        "sampleFps": VISUAL_HZ,
        "region": region,
        "blackouts": blackouts,
        "frozenWindows": frozen,
        "motionPairs": sum(1 for q in quiet if not q),
        "maxAccumulatedLumaDelta": fmt(total_drift),
        "litFraction": [fmt(v) for v in lit],
        "pairMeanDelta": pair_means,
        "motionWindows": [list(w) for w in motion_intervals],
        "intentionalStills": [list(w) for w in still_intervals],
    }


def _defect(code: str, time_range: Optional[Tuple[float, float]] = None, summary: Optional[str] = None) -> Dict[str, Any]:
    return {
        "code": code,
        "timeRangeSec": [fmt(time_range[0]), fmt(time_range[1])] if time_range else None,
        "summary": summary or DEFECT_SUMMARIES.get(code, code.replace("_", " ").lower()),
    }


def generate_keyframe_strip(movie: Path, output: Path, duration: float, tiles: int = 4) -> Dict[str, Any]:
    """Write a compact ``tiles``x1 PNG contact sheet sampled across the clip."""
    duration = max(float(duration), 0.25)
    marks = [duration * (2 * k + 1) / (2 * tiles) for k in range(tiles)]
    # Pick the first decoded frame at/after each mark (robust to EOF rounding).
    select = "+".join(f"gte(t,{m:.4f})*(isnan(prev_selected_t)+lt(prev_selected_t,{m:.4f}))" for m in marks)
    output.parent.mkdir(parents=True, exist_ok=True)
    try:
        _run(
            [
                find_tool("ffmpeg"), "-nostdin", "-v", "error", "-y", "-i", str(movie),
                "-vf", f"select='{select}',scale=320:-2:flags=bicubic,tile={tiles}x1",
                "-fps_mode", "passthrough", "-frames:v", "1", str(output),
            ],
            120,
        )
    except subprocess.CalledProcessError as error:
        return {"ok": False, "error": str(error.stderr)[-400:]}
    data = output.read_bytes() if output.is_file() else b""
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return {"ok": False, "error": "contact sheet is not a PNG"}
    return {"ok": True, "path": str(output), "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
            "tiles": tiles}


def inspect_media(
    movie: Path,
    *,
    expect_audio: Optional[bool] = None,
    expected_width: Optional[int] = None,
    expected_height: Optional[int] = None,
    expected_duration: Optional[float] = None,
    motion_intervals: Sequence[Tuple[float, float]] = (),
    still_intervals: Sequence[Tuple[float, float]] = (),
    strict_motion: bool = False,
    keyframes_path: Optional[Path] = None,
) -> Dict[str, Any]:
    """Full raw audit report. Raises ``VerifierInfrastructureError`` only for tool failures."""
    movie = Path(movie)
    report: Dict[str, Any] = {"schema": "moti.v4-media-verifier.v1", "movie": str(movie), "defects": []}
    defects: List[Dict[str, Any]] = report["defects"]
    if not movie.is_file() or movie.stat().st_size == 0:
        defects.append(_defect("UNDECODABLE_MEDIA", summary="The rendered file is missing or empty."))
        return _finish(report)
    report["bytes"] = movie.stat().st_size
    report["sha256"] = sha256_file(movie)
    try:
        meta = probe(movie)
    except (subprocess.CalledProcessError, ValueError):
        defects.append(_defect("UNDECODABLE_MEDIA"))
        return _finish(report)
    streams = meta.get("streams") or []
    video = next((s for s in streams if s.get("codec_type") == "video"), None)
    audio_streams = [s for s in streams if s.get("codec_type") == "audio"]
    if video is None:
        defects.append(_defect("NO_VIDEO_STREAM"))
        return _finish(report)
    try:
        duration = float(video.get("duration") or (meta.get("format") or {}).get("duration") or 0)
    except (TypeError, ValueError):
        duration = 0.0
    report["streams"] = {
        "video": {k: video.get(k) for k in ("codec_name", "width", "height", "avg_frame_rate", "nb_frames", "pix_fmt")},
        "audioStreams": len(audio_streams),
        "audioCodecs": [s.get("codec_name") for s in audio_streams],
        "duration": fmt(duration),
        "format": (meta.get("format") or {}).get("format_name"),
    }
    if duration <= 0:
        defects.append(_defect("ZERO_DURATION"))
    mismatches = []
    if expected_width and int(video.get("width") or 0) != int(expected_width):
        mismatches.append(f"width {video.get('width')} != {expected_width}")
    if expected_height and int(video.get("height") or 0) != int(expected_height):
        mismatches.append(f"height {video.get('height')} != {expected_height}")
    if expected_duration and abs(duration - float(expected_duration)) > max(0.35, 0.05 * float(expected_duration)):
        mismatches.append(f"duration {fmt(duration)}s != {fmt(expected_duration)}s")
    if mismatches:
        defects.append(_defect("VIDEO_CONTRACT", summary="Render differs from the composition: " + "; ".join(mismatches)))
    if len(audio_streams) > 1:
        defects.append(_defect("MULTIPLE_AUDIO_TRACKS"))
    if expect_audio and not audio_streams:
        defects.append(_defect("AUDIO_MISSING"))
    try:
        frames = decode_gray_frames(movie, duration)
    except subprocess.CalledProcessError:
        defects.append(_defect("UNDECODABLE_MEDIA", summary="Video frames could not be decoded."))
        return _finish(report)
    picture = analyze_visual(frames, motion_intervals, still_intervals)
    report["visual"] = picture
    _picture_defects(picture, defects, bool(motion_intervals) or strict_motion, duration)
    if keyframes_path is not None:
        report["keyframes"] = generate_keyframe_strip(movie, Path(keyframes_path), duration)
    return _finish(report)


def _picture_defects(picture: Dict[str, Any], defects: List[Dict[str, Any]], gate_frozen: bool, duration: float) -> None:
    if picture.get("tooShort"):
        defects.append(_defect("PICTURE_INSUFFICIENT"))
        return
    for window in picture["blackouts"]:
        defects.append(_defect("BLACKOUT", (window["start"], window["end"])))
    if gate_frozen:
        for window in picture["frozenWindows"]:
            defects.append(_defect("FROZEN_MOTION", (window["start"], window["end"])))
    # Static holds are legitimate in HTML posters/compositions unless motion was
    # declared, but a clip where nothing ever moves means the timeline is dead.
    fully_dark = any(w["start"] <= 0.0 and w["end"] >= picture["analyzedFrames"] / VISUAL_HZ - 0.01
                     for w in picture["blackouts"])
    if picture["motionPairs"] == 0 and picture["maxAccumulatedLumaDelta"] <= 1.25 and not fully_dark:
        defects.append(_defect("NO_MOTION", (0.0, duration or picture["analyzedFrames"] / VISUAL_HZ)))


def _finish(report: Dict[str, Any]) -> Dict[str, Any]:
    report["passed"] = not report["defects"]
    report["status"] = "passed" if report["passed"] else "failed"
    report["issues"] = sorted({d["code"] for d in report["defects"]})
    return report


def public_verification(
    report: Optional[Dict[str, Any]],
    content_digest: str = "",
    keyframe_strip_url: Optional[str] = None,
    status_override: Optional[str] = None,
) -> Dict[str, Any]:
    """Strict Solver-facing projection: exactly the five whitelisted keys."""
    if report is None:
        status = status_override or "unknown"
        return {"passed": False, "status": status, "contentDigest": content_digest, "defects": [],
                "keyframeStripUrl": keyframe_strip_url}
    defects = []
    for item in report.get("defects") or []:
        time_range = item.get("timeRangeSec")
        defects.append({
            "code": str(item.get("code", "UNKNOWN")),
            "timeRangeSec": [float(time_range[0]), float(time_range[1])] if time_range else None,
            "summary": str(item.get("summary", ""))[:400],
        })
    passed = bool(report.get("passed")) and not defects
    status = status_override or ("passed" if passed else "failed")
    return {"passed": passed, "status": status, "contentDigest": content_digest, "defects": defects,
            "keyframeStripUrl": keyframe_strip_url}


def redact(value: Any) -> Any:
    """Recursively drop verifier internals from anything sent to the Solver."""
    if isinstance(value, dict):
        return {k: redact(v) for k, v in value.items() if k not in FORBIDDEN_PUBLIC_KEYS}
    if isinstance(value, list):
        return [redact(v) for v in value]
    return value


def write_audit(audit_root: Path, artifact_id: str, payload: Dict[str, Any]) -> Path:
    """Persist the complete raw report worker-side only."""
    audit_dir = Path(audit_root) / "audit"
    audit_dir.mkdir(parents=True, exist_ok=True)
    target = audit_dir / f"{artifact_id}.verifier.json"
    temporary = target.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(payload, indent=2, ensure_ascii=False, default=str) + "\n", encoding="utf-8")
    os.replace(temporary, target)
    return target


def reference_similarity_placeholder() -> Dict[str, Any]:
    """Reserved slot for a reference-visual similarity verifier (audit only)."""
    return {"status": "not_configured", "score": None, "weights": None, "reference": None}


def _interval(text: str) -> Tuple[float, float]:
    start, end = map(float, text.split(":"))
    if not (math.isfinite(start) and math.isfinite(end) and 0 <= start < end):
        raise argparse.ArgumentTypeError("Use START:END in seconds")
    return start, end


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("movie", type=Path)
    parser.add_argument("--expect-audio", action="store_true")
    parser.add_argument("--motion", type=_interval, action="append", default=[])
    parser.add_argument("--still", type=_interval, action="append", default=[])
    parser.add_argument("--strict-motion", action="store_true")
    parser.add_argument("--keyframes", type=Path)
    parser.add_argument("--audit", action="store_true", help="print the raw audit report instead of the public summary")
    parser.add_argument("--gate", action="store_true", help="exit 1 when the verifier fails")
    args = parser.parse_args(argv)
    try:
        report = inspect_media(args.movie, expect_audio=args.expect_audio or None, motion_intervals=args.motion,
                               still_intervals=args.still, strict_motion=args.strict_motion,
                               keyframes_path=args.keyframes)
    except VerifierInfrastructureError as error:
        print(json.dumps({"passed": False, "status": "unknown", "errorKind": "infrastructure_error",
                          "error": str(error)}))
        return 3
    output = report if args.audit else public_verification(report, "", str(args.keyframes) if args.keyframes else None)
    print(json.dumps(output, indent=2, ensure_ascii=False))
    return 1 if args.gate and not report["passed"] else 0


if __name__ == "__main__":
    sys.exit(main())
