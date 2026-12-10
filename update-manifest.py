#!/usr/bin/env python3
"""Bump the VSCode extra-data source in the Flatpak manifest to Microsoft's latest RPM.

Trust chain, checked before the manifest is touched:
  1. URL / sha256 / version come from Microsoft's update API (HTTPS).
  2. The RPM is downloaded and its sha256 must match the API's sha256hash.
  3. The RPM's OpenPGP signature must verify against ONLY the pinned Microsoft
     key shipped next to this script (isolated rpm root, the system keyring is not used),
     and the signing key fingerprint must be the pinned one.
Only then are url/sha256/size rewritten. Flatpak later re-checks sha256/size on install.

Exit codes: 0 = manifest updated (or, with --check, a newer release exists),
            2 = already up to date, 1 = error/verification failure.
Stdlib only; needs `rpmkeys` (rpm) on the build host.
"""
import argparse
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

API = "https://update.code.visualstudio.com/api/update/linux-rpm-x64/stable/latest"
MS_FINGERPRINT = "bc528686b50d79e339d3721ceb3e94adbe1229cf"  # Microsoft (Release signing)
HERE = os.path.dirname(os.path.abspath(__file__))

# The extra-data block we own: from "filename: code.rpm" up to the "size:" line.
BLOCK_RE = re.compile(
    r"(?P<head>-\s+type:\s*extra-data\s*\n\s+filename:\s*code\.rpm\s*\n(?:\s+only-arches:.*\n)?)"
    r"(?P<i1>\s+)url:\s*(?P<url>\S+)\s*\n"
    r"(?P<i2>\s+)sha256:\s*(?P<sha>[0-9a-f]{64})\s*\n"
    r"(?P<i3>\s+)size:\s*(?P<size>\d+)\s*\n"
)


def log(msg):
    print(f"update-manifest: {msg}", file=sys.stderr)


RETRY_DELAYS = (5, 15)  # seconds to wait before the 2nd and 3rd attempt


def retry(fn, *args):
    """Call fn(*args), retrying transient network errors (5xx/429, timeouts, resets,
    truncated responses).
    Other HTTP errors (e.g. 404) are raised at once."""
    for attempt, delay in enumerate((*RETRY_DELAYS, None), 1):
        try:
            return fn(*args)
        except urllib.error.HTTPError as e:  # subclass of URLError: must come first
            if delay is None or not (e.code >= 500 or e.code == 429):
                raise
            err = e
        except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException) as e:
            if delay is None:
                raise
            err = e
        log(f"attempt {attempt} failed ({err}), retrying in {delay}s")
        time.sleep(delay)


def _fetch_json(url):
    with urllib.request.urlopen(url, timeout=30) as r:
        return json.load(r)


def fetch_json(url):
    return retry(_fetch_json, url)


def _download(url, dest):
    tmp = dest + ".part"
    h = hashlib.sha256()
    size = 0
    with urllib.request.urlopen(url, timeout=60) as r, open(tmp, "wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)
            h.update(chunk)
            size += len(chunk)
    os.replace(tmp, dest)
    return h.hexdigest(), size


def download(url, dest):
    return retry(_download, url, dest)  # each attempt restarts from scratch (.part is truncated)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest(), os.path.getsize(path)


def verify_rpm_signature(rpm_path, key_path):
    with tempfile.TemporaryDirectory(prefix="rpmroot-") as root:
        subprocess.run(["rpmkeys", "--root", root, "--import", key_path], check=True)
        p = subprocess.run(["rpmkeys", "--root", root, "--checksig", "-v", rpm_path],
                           capture_output=True, text=True)
    out = p.stdout + p.stderr
    sig_ok = [l for l in out.splitlines() if "signature" in l.lower() and l.rstrip().endswith(": OK")]
    if p.returncode != 0 or "NOT OK" in out or not sig_ok:
        raise SystemExit(f"signature verification FAILED for {rpm_path}:\n{out}")
    if not all(MS_FINGERPRINT in l.lower() for l in sig_ok):
        raise SystemExit(f"RPM signed by an unexpected key:\n{out}")
    log(f"signature OK (key {MS_FINGERPRINT})")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("manifest")
    ap.add_argument("--cache", default=os.path.expanduser("~/.cache/codecaged/downloads"))
    ap.add_argument("--key", default=os.path.join(HERE, "microsoft.asc"))
    ap.add_argument("--force", action="store_true", help="re-verify and rewrite even if the URL is unchanged")
    ap.add_argument("--check", action="store_true",
                    help="only report whether a newer release exists (exit 0) or not (exit 2); no download, no changes")
    args = ap.parse_args()

    text = open(args.manifest).read()
    m = BLOCK_RE.search(text)
    if not m:
        sys.exit("extra-data block for code.rpm not found in manifest")

    api = fetch_json(API)
    url, version, api_sha = api["url"], api["productVersion"], api["sha256hash"].lower()
    log(f"manifest: {m['url']}")
    log(f"latest  : {version} {url}")
    if url == m["url"] and not args.force:
        log("already up to date")
        return 2
    if args.check:
        print(version)
        log("newer release available")
        return 0

    os.makedirs(args.cache, exist_ok=True)
    rpm_path = os.path.join(args.cache, os.path.basename(url))
    if os.path.exists(rpm_path) and sha256_file(rpm_path)[0] == api_sha:
        sha, size = sha256_file(rpm_path)
        log(f"using cached {rpm_path}")
    else:
        log(f"downloading {url}")
        sha, size = download(url, rpm_path)
    if sha != api_sha:
        sys.exit(f"sha256 mismatch: downloaded {sha} != API {api_sha}")
    verify_rpm_signature(rpm_path, args.key)

    new_block = (f"{m['head']}{m['i1']}url: {url}\n"
                 f"{m['i2']}sha256: {sha}\n"
                 f"{m['i3']}size: {size}\n")
    text = text[:m.start()] + new_block + text[m.end():]
    tmp = args.manifest + ".tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, args.manifest)
    print(version)  # stdout: the new version, for callers
    log(f"manifest updated to {version} (sha256 {sha}, {size} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
