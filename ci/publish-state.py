#!/usr/bin/env python3
"""Record and compare the state of the published Code Caged build.

The source of truth for "what users get" is the live site, not the manifest in git:
make-site.sh writes SITE/published.json next to the repo, and the workflow's check job
compares it with Microsoft's latest release and with the packaging files in HEAD.
So a build or deploy that failed half-way is simply retried at the next check.

  publish-state.py write OUT --ostree-commit COMMIT
      write published.json for the manifest in this checkout
  publish-state.py check --published-url URL [--against api|manifest]
      exit 0 = something to publish, 2 = published build is current, 1 = error
      --against api       compare with Microsoft's latest release (default, workflow check)
      --against manifest  compare with the local manifest, no network (self-check after write)

Stdlib only. Reuses API, BLOCK_RE and the retrying fetch_json of update-manifest.py.
"""
import argparse
import datetime
import glob
import hashlib
import importlib.util
import json
import os
import re
import sys
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_ID = "io.github.davidedg.CodeCaged"
MANIFEST = f"{APP_ID}.yaml"
FORMAT = 1

# Files that end up in the app. MUST match the `paths:` filter of .github/workflows/publish.yml.
PACKAGING_FILES = [
    MANIFEST,
    "code.sh",
    "*.desktop",
    f"{APP_ID}.metainfo.xml",
    f"icons/{APP_ID}.svg",
]

_spec = importlib.util.spec_from_file_location("update_manifest", os.path.join(ROOT, "update-manifest.py"))
um = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(um)


def log(msg, level=None):
    if level and os.environ.get("GITHUB_ACTIONS") == "true":
        print(f"::{level}::{msg}", file=sys.stderr)
    else:
        print(f"publish-state: {msg}", file=sys.stderr)


def manifest_source(root):
    """(match, text) of the code.rpm extra-data block in the manifest."""
    text = open(os.path.join(root, MANIFEST)).read()
    m = um.BLOCK_RE.search(text)
    if not m:
        sys.exit("publish-state: extra-data block for code.rpm not found in manifest")
    return m, text


def normalized_manifest(root):
    """The manifest with only the url/sha256/size values blanked: a version bump does not
    change it, any other edit (including type/filename/only-arches) does."""
    m, text = manifest_source(root)
    out, pos = [], 0
    for group in ("url", "sha", "size"):
        start, end = m.span(group)
        out += [text[pos:start], f"<{group}>"]
        pos = end
    out.append(text[pos:])
    return "".join(out).encode()


def packaging_hash(root):
    files = []
    for pattern in PACKAGING_FILES:
        found = sorted(os.path.relpath(p, root) for p in glob.glob(os.path.join(root, pattern)))
        if not found:
            sys.exit(f"publish-state: packaging file {pattern} not found")
        files += found
    h = hashlib.sha256()
    for name in files:
        data = normalized_manifest(root) if name == MANIFEST else open(os.path.join(root, name), "rb").read()
        h.update(f"{name}\0{hashlib.sha256(data).hexdigest()}\n".encode())
    return h.hexdigest()


def cmd_write(args):
    m, _ = manifest_source(ROOT)
    v = re.search(r"code-(\d+\.\d+\.\d+)", m["url"])
    if not v:
        sys.exit(f"publish-state: no version in {m['url']}")
    state = {
        "format": FORMAT,
        "version": v[1],
        "url": m["url"],
        "sha256": m["sha"],
        "size": int(m["size"]),
        "packaging": packaging_hash(ROOT),
        "ostree_commit": args.ostree_commit,
        "built_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    tmp = args.out + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f, indent=2)
        f.write("\n")
    os.replace(tmp, args.out)
    log(f"wrote {args.out}: VSCode {state['version']}, packaging {state['packaging'][:12]}")
    return 0


def read_json(url):
    with urllib.request.urlopen(url, timeout=30) as r:
        return json.loads(r.read())


def cmd_check(args):
    try:
        published = um.retry(read_json, args.published_url)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            log(f"{args.published_url} not found: not published yet", "notice")
            return 0
        log(f"cannot read {args.published_url}: {e}", "error")
        return 1
    except (urllib.error.URLError, OSError) as e:
        log(f"cannot read {args.published_url}: {e}", "error")
        return 1
    except ValueError as e:
        log(f"published state is not valid JSON ({e}): republishing", "warning")
        return 0
    if not isinstance(published, dict) or published.get("format") != FORMAT:
        log("published state has an unknown format: republishing", "warning")
        return 0

    m, _ = manifest_source(ROOT)
    if args.against == "api":
        try:
            api = um.fetch_json(um.API)
        except (urllib.error.URLError, OSError, ValueError) as e:
            log(f"cannot query Microsoft's update API: {e}", "error")
            return 1
        latest, version = api["url"], api["productVersion"]
    else:
        latest, version = m["url"], "in manifest"
    log(f"published: VSCode {published.get('version')} ({published.get('url')})")
    log(f"latest   : VSCode {version} ({latest})")
    if latest != published.get("url"):
        log("VSCode release differs from the published one: publishing", "notice")
        return 0
    local = packaging_hash(ROOT)
    if local != published.get("packaging"):
        log(f"packaging changed ({published.get('packaging', '')[:12]} -> {local[:12]}): publishing", "notice")
        return 0
    if args.against == "api" and m["url"] != published.get("url"):
        log("the manifest in git lags behind the published build; the next bump realigns it", "warning")
    log("published build is current")
    return 2


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    w = sub.add_parser("write")
    w.add_argument("out")
    w.add_argument("--ostree-commit", required=True)
    c = sub.add_parser("check")
    c.add_argument("--published-url", required=True)
    c.add_argument("--against", choices=["api", "manifest"], default="api")
    args = ap.parse_args()
    return cmd_write(args) if args.cmd == "write" else cmd_check(args)


if __name__ == "__main__":
    sys.exit(main())
