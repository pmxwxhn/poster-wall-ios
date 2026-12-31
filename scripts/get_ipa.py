#!/usr/bin/env python3
"""Download the latest PosterWall IPA from the rolling GitHub Release.

The workflow publishes every successful build to the `ios-latest` release
(public repo -> no login needed). Usage:

    python scripts/get_ipa.py              # download latest to build/latest/
    python scripts/get_ipa.py --wait       # wait for the in-progress/main run, then download
    python scripts/get_ipa.py --wait --timeout 540
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import urllib.request
import urllib.error

REPO = "pmxwxhn/poster-wall-ios"
API = f"https://api.github.com/repos/{REPO}"
RELEASE_ASSET = f"https://github.com/{REPO}/releases/download/ios-latest/PosterWall.ipa"
UA = {"User-Agent": "poster-wall-get-ipa"}


def api_json(url: str):
    req = urllib.request.Request(url, headers={**UA, "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def latest_run():
    data = api_json(f"{API}/actions/runs?branch=main&per_page=1")
    runs = data.get("workflow_runs") or []
    return runs[0] if runs else None


def wait_for_run(timeout: int):
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        try:
            run = latest_run()
        except Exception as e:  # transient network / rate limit
            print(f"[wait] query failed: {e}", file=sys.stderr)
            time.sleep(6)
            continue
        if run:
            key = (run["id"], run["status"], run.get("conclusion"))
            if key != last:
                print(f"[wait] run {run['run_number']} ({run['head_sha'][:7]}): "
                      f"{run['status']} {run.get('conclusion') or ''}", flush=True)
                last = key
            if run["status"] == "completed":
                if run.get("conclusion") == "success":
                    return run
                if run.get("conclusion") in ("failure", "cancelled", "timed_out"):
                    raise SystemExit(f"build {run['conclusion']}: "
                                     f"https://github.com/{REPO}/actions/runs/{run['id']}")
        time.sleep(6)
    raise SystemExit("timeout waiting for GitHub Actions run")


def fetch_release_info():
    """Return (version, build, title, download_url) or None if release not found."""
    for _ in range(10):
        try:
            rel = api_json(f"{API}/releases/tags/ios-latest")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                time.sleep(3)
                continue
            raise
        title = rel.get("name") or ""
        body = rel.get("body") or ""
        m = re.search(r"v?(\d+\.\d+\.\d+)\s*\((\d+)\)", title) or \
            re.search(r"PosterWall\s+v?(\d+\.\d+\.\d+)\s*\((\d+)\)", body)
        version, build = (m.group(1), m.group(2)) if m else ("unknown", "0")
        asset = next((a for a in rel.get("assets", []) if a["name"] == "PosterWall.ipa"), None)
        url = asset["browser_download_url"] if asset else RELEASE_ASSET
        return version, build, title, url
    raise SystemExit("release ios-latest not found")


def download(url: str, dest: str) -> int:
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    tmp = dest + ".part"
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=120) as r, open(tmp, "wb") as f:
        total = 0
        while True:
            chunk = r.read(256 * 1024)
            if not chunk:
                break
            f.write(chunk)
            total += len(chunk)
    os.replace(tmp, dest)
    return total


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wait", action="store_true", help="wait for the latest main run to finish")
    ap.add_argument("--timeout", type=int, default=480)
    ap.add_argument("--out", default=None, help="output .ipa path")
    args = ap.parse_args()

    if args.wait:
        run = wait_for_run(args.timeout)
        print(f"[wait] success: https://github.com/{REPO}/actions/runs/{run['id']}")

    version, build, title, url = fetch_release_info()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "build", "latest")
    dest = args.out or os.path.join(out_dir, f"PosterWall-{version}-{build}.ipa")
    if not dest.lower().endswith(".ipa"):
        dest = os.path.join(dest, f"PosterWall-{version}-{build}.ipa")
    size = download(url, dest)
    latest = os.path.join(out_dir, "PosterWall.ipa")
    if os.path.abspath(dest) != os.path.abspath(latest):
        os.makedirs(out_dir, exist_ok=True)
        with open(dest, "rb") as src, open(latest + ".part", "wb") as dst:
            while True:
                b = src.read(1024 * 1024)
                if not b:
                    break
                dst.write(b)
        os.replace(latest + ".part", latest)
    print(f"version: {version} ({build})")
    print(f"release: {title}")
    print(f"saved:   {dest} ({size/1024/1024:.2f} MB)")
    print(f"latest:  {latest}")


if __name__ == "__main__":
    main()
