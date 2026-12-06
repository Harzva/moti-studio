#!/usr/bin/env python3
"""Backward-compatible MobileCode entry point for the Moti Render Worker.

All behaviour lives in ``moti_hyperframes_worker.py``. This wrapper keeps the
original module name, CLI flags, ``MOBILECODE_*`` environment variables and the
``mobilecode.html-render.v1`` protocol working for existing clients; the worker
also accepts ``moti.html-render.v1`` and echoes whichever version was sent.
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from moti_hyperframes_worker import (  # noqa: E402,F401
    ACCEPTED_PROTOCOLS,
    LEGACY_PROTOCOL_VERSION,
    Handler,
    HyperFramesWorker,
    MotiRenderWorker,
    WorkerConfig,
    WorkerError,
    WorkerServer,
    build_parser,
    compute_content_digest,
    discover_hyperframes_bin,
)
from moti_hyperframes_worker import main as _moti_main  # noqa: E402

# The legacy constant always named the MobileCode protocol.
PROTOCOL_VERSION = LEGACY_PROTOCOL_VERSION

__all__ = [
    "ACCEPTED_PROTOCOLS",
    "PROTOCOL_VERSION",
    "Handler",
    "HyperFramesWorker",
    "MotiRenderWorker",
    "WorkerConfig",
    "WorkerError",
    "WorkerServer",
    "build_parser",
    "compute_content_digest",
    "discover_hyperframes_bin",
    "main",
]


def main() -> None:
    _moti_main(banner="MobileCode HyperFrames worker (Moti Render Worker)")


if __name__ == "__main__":
    main()
