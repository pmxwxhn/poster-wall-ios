#!/usr/bin/env python3
"""Preserve Xcode incremental builds across GitHub Actions cache restores.

Problem: a fresh `actions/checkout` gives every source file the current time,
which is newer than the DerivedData products restored from cache, so Xcode
recompiles everything even when nothing changed.

Fix: after restoring the cache, restore each *unchanged* file's previous
mtime (so Xcode's build database sees identical mtime+size and skips it).
Files whose content hash changed keep their fresh mtime and get recompiled.

Usage:
    python3 scripts/xcode_mtime_sync.py restore --manifest build/dd/source-manifest.json
    python3 scripts/xcode_mtime_sync.py record  --manifest build/dd/source-manifest.json
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys


def tracked_files(root: str):
    out = []
    app = os.path.join(root, "PosterWall")
    for base, dirs, files in os.walk(app):
        dirs[:] = [d for d in dirs if d not in (".git", "build", "xcuserdata")]
        for f in files:
            if f == ".DS_Store" or f.endswith(".xcuserstate"):
                continue
            out.append(os.path.join(base, f))
    pbx = os.path.join(root, "PosterWall.xcodeproj", "project.pbxproj")
    if os.path.exists(pbx):
        out.append(pbx)
    return sorted(out)


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def rel(root: str, path: str) -> str:
    return os.path.relpath(path, root).replace("\\", "/")


def do_restore(root: str, manifest_path: str) -> None:
    if not os.path.exists(manifest_path):
        print("[mtime] no manifest yet, first run will be a full build")
        return
    try:
        manifest = json.load(open(manifest_path, "r", encoding="utf-8"))
    except Exception as e:
        print(f"[mtime] manifest unreadable ({e}), skipping")
        return
    same = changed = 0
    for path in tracked_files(root):
        key = rel(root, path)
        old = manifest.get(key)
        if not old:
            changed += 1
            continue
        try:
            if sha256(path) == old.get("sha256"):
                mt = float(old.get("mtime", 0))
                if mt > 0:
                    os.utime(path, (mt, mt))
                same += 1
            else:
                changed += 1
        except OSError as e:
            print(f"[mtime] warn {key}: {e}")
    print(f"[mtime] restored {same} unchanged file mtimes; {changed} new/changed files")


def do_record(root: str, manifest_path: str) -> None:
    data = {}
    for path in tracked_files(root):
        st = os.stat(path)
        data[rel(root, path)] = {"sha256": sha256(path), "mtime": st.st_mtime}
    os.makedirs(os.path.dirname(manifest_path), exist_ok=True)
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=1, sort_keys=True)
    print(f"[mtime] recorded {len(data)} files -> {manifest_path}")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["restore", "record"])
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--root", default=".")
    args = ap.parse_args()
    root = os.path.abspath(args.root)
    if args.action == "restore":
        do_restore(root, args.manifest)
    else:
        do_record(root, args.manifest)


if __name__ == "__main__":
    main()
