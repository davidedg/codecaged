#!/bin/bash
# Assemble the static site published on GitHub Pages around an already built,
# signed OSTree repo:  SITE/repo/  +  .flatpakrepo / .flatpakref / public key / index.html
# + published.json (state of this build, see ci/publish-state.py)
#
#   make-site.sh SITE_DIR BASE_URL GPG_KEY
#     SITE_DIR  directory that already contains repo/ (built by build.sh with REPO=SITE_DIR/repo)
#     BASE_URL  public URL of SITE_DIR, e.g. https://davidedg.github.io/codecaged
#     GPG_KEY   signing key id (its PUBLIC part is embedded in the descriptor files)
# Env: GNUPGHOME is honoured by gpg.
set -euo pipefail
SITE=$(cd "$1" && pwd); BASE=${2%/}; KEY=$3
HERE=$(cd "$(dirname "$0")/.." && pwd)
APP_ID=io.github.davidedg.CodeCaged
[[ -f $SITE/repo/summary ]] || { echo "make-site: $SITE/repo is not a built repo" >&2; exit 1; }

gpg --batch --export "$KEY" > "$SITE/codecaged.gpg"
[[ -s $SITE/codecaged.gpg ]] || { echo "make-site: public key $KEY not found" >&2; exit 1; }
gpg --batch --armor --export "$KEY" > "$SITE/codecaged.asc"
KEY_B64=$(base64 -w0 < "$SITE/codecaged.gpg")
FPR=$(gpg --batch --with-colons --fingerprint "$KEY" | awk -F: '/^fpr/{print $10; exit}')
cp "$HERE/icons/$APP_ID.svg" "$SITE/icon.svg"

cat > "$SITE/codecaged.flatpakrepo" <<EOF
[Flatpak Repo]
Title=Code Caged
Comment=Visual Studio Code in a hardened Flatpak sandbox
Url=$BASE/repo/
Homepage=https://github.com/davidedg/codecaged
Icon=$BASE/icon.svg
GPGKey=$KEY_B64
EOF

cat > "$SITE/$APP_ID.flatpakref" <<EOF
[Flatpak Ref]
Name=$APP_ID
Branch=stable
Title=Code Caged
Url=$BASE/repo/
SuggestRemoteName=codecaged
RuntimeRepo=https://dl.flathub.org/repo/flathub.flatpakrepo
IsRuntime=false
GPGKey=$KEY_B64
EOF

COMMIT=$(ostree --repo="$SITE/repo" rev-parse "app/$APP_ID/x86_64/stable")
VERSION=$(grep -oE 'code-[0-9]+\.[0-9]+\.[0-9]+' "$HERE/$APP_ID.yaml" | head -1 | cut -d- -f2)
cat > "$SITE/index.html" <<EOF
<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Code Caged</title>
<style>body{font:16px/1.5 system-ui,sans-serif;max-width:46rem;margin:2rem auto;padding:0 1rem}code,pre{background:#f2f2f2;padding:.1em .3em}pre{padding:.8em;overflow-x:auto}@media(prefers-color-scheme:dark){body{background:#111;color:#ddd}code,pre{background:#222}}</style>
<h1><img src="icon.svg" alt="" width="48" style="vertical-align:middle"> Code Caged</h1>
<p>Visual Studio Code in a hardened Flatpak sandbox. Source and details:
<a href="https://github.com/davidedg/codecaged">github.com/davidedg/codecaged</a>.</p>
<h2>Install</h2>
<pre>flatpak remote-add --if-not-exists codecaged $BASE/codecaged.flatpakrepo
flatpak install codecaged $APP_ID</pre>
<p>Current build: VSCode $VERSION, commit <code>${COMMIT:0:12}</code>.<br>
Repository signing key fingerprint: <code>$FPR</code>
(<a href="codecaged.asc">codecaged.asc</a>). Check it before adding the remote.</p>
<p><small>Build state: <a href="published.json">published.json</a>.
Not affiliated with or endorsed by Microsoft. VSCode is downloaded from Microsoft at install time.</small></p>
</html>
EOF

# Machine-readable state of this build: the workflow's check job compares it with
# Microsoft's latest release and the packaging files, so it must describe exactly this site.
"$HERE/ci/publish-state.py" write "$SITE/published.json" --ostree-commit "$COMMIT"
# Self-check: reading it back must say "current" (exit 2). If writer and checker ever
# disagreed, every scheduled run would rebuild: fail here instead.
rc=0; "$HERE/ci/publish-state.py" check --against manifest --published-url "file://$SITE/published.json" || rc=$?
[[ $rc == 2 ]] || { echo "make-site: published.json self-check failed (rc=$rc)" >&2; exit 1; }
echo "make-site: site ready in $SITE (VSCode $VERSION, key $FPR)"
