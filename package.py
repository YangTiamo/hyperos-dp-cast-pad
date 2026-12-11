#!/usr/bin/env python3
"""Package dp_cast_helper into a clean SukiSU / KernelSU / Magisk flashable zip."""

from __future__ import annotations

import hashlib
import os
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent

# Files/directories included in the flashable module zip
INCLUDE_FILES = [
    "META-INF/com/google/android/update-binary",
    "META-INF/com/google/android/updater-script",
    "module.prop",
    "config.prop",
    "customize.sh",
    "service.sh",
    "action.sh",
    "uninstall.sh",
    "scripts/common.sh",
    "scripts/ctl.sh",
    "scripts/daemon.sh",
    "scripts/hotkey.sh",
    "webroot/index.html",
    "bin/dp_trackpad",
    "bin/dp_layout_sync",
]

TEXT_EXTS = {".sh", ".prop", ".html"}
TEXT_NAMES = {"update-binary", "updater-script"}
EXEC_PREFIXES = ("scripts/", "bin/")
EXEC_NAMES = {"service.sh", "action.sh", "uninstall.sh", "customize.sh", "update-binary"}


def read_version() -> str:
    prop = (ROOT / "module.prop").read_text(encoding="utf-8")
    m = re.search(r"^version=(.+)$", prop, re.MULTILINE)
    if not m:
        raise RuntimeError("version not found in module.prop")
    return m.group(1).strip()


def is_text(rel: str) -> bool:
    p = Path(rel)
    return p.suffix in TEXT_EXTS or p.name in TEXT_NAMES


def is_exec(rel: str) -> bool:
    p = Path(rel)
    return rel.startswith(EXEC_PREFIXES) or p.name in EXEC_NAMES


def build_zip(out_path: Path | None = None) -> Path:
    version = read_version()
    if out_path is None:
        dist_dir = ROOT / "dist"
        dist_dir.mkdir(exist_ok=True)
        out_path = dist_dir / f"dp_cast_helper_{version}.zip"
    else:
        out_path.parent.mkdir(parents=True, exist_ok=True)

    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for rel in INCLUDE_FILES:
            src = ROOT / rel
            if not src.is_file():
                raise FileNotFoundError(f"Missing required module file: {rel}")

            data = src.read_bytes()
            if is_text(rel):
                data = data.replace(b"\r\n", b"\n")

            zi = zipfile.ZipInfo(rel)
            zi.date_time = (2026, 1, 1, 0, 0, 0)
            zi.compress_type = zipfile.ZIP_DEFLATED
            mode = 0o755 if is_exec(rel) else 0o644
            zi.external_attr = (0o100000 | mode) << 16
            zf.writestr(zi, data)

    sha256 = hashlib.sha256(out_path.read_bytes()).hexdigest()
    print(f"Built : {out_path}")
    print(f"Size  : {out_path.stat().st_size:,} bytes")
    print(f"SHA256: {sha256}")
    return out_path


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    build_zip(target)
