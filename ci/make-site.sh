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
# Fingerprint as gpg --fingerprint prints it (groups of 4, wider gap in the middle), so it
# can be compared by eye with the README's Signing key section.
FPR_SPACED=$(sed -E 's/(.{4})/\1 /g; s/ $//; s/^(([^ ]+ ){4}[^ ]+) /\1  /' <<<"$FPR")
# The page is a template (ci/site/index.html, plus its own CSS and JS: the page's CSP
# allows nothing inline). Placeholders are @NAME@; values never contain "|" or "&".
sed -e "s|@BASE@|$BASE|g" -e "s|@APP_ID@|$APP_ID|g" -e "s|@VERSION@|$VERSION|g" \
    -e "s|@COMMIT@|${COMMIT:0:12}|g" -e "s|@FPR@|$FPR_SPACED|g" \
    "$HERE/ci/site/index.html" > "$SITE/index.html"
if grep -q '@[A-Z_]\+@' "$SITE/index.html"; then
  echo "make-site: unreplaced placeholder in index.html" >&2; exit 1
fi
cp "$HERE/ci/site/site.css" "$HERE/ci/site/copy.js" "$SITE/"

# Machine-readable state of this build: the workflow's check job compares it with
# Microsoft's latest release and the packaging files, so it must describe exactly this site.
"$HERE/ci/publish-state.py" write "$SITE/published.json" --ostree-commit "$COMMIT"
# Self-check: reading it back must say "current" (exit 2). If writer and checker ever
# disagreed, every scheduled run would rebuild: fail here instead.
rc=0; "$HERE/ci/publish-state.py" check --against manifest --published-url "file://$SITE/published.json" || rc=$?
[[ $rc == 2 ]] || { echo "make-site: published.json self-check failed (rc=$rc)" >&2; exit 1; }
echo "make-site: site ready in $SITE (VSCode $VERSION, key $FPR)"
