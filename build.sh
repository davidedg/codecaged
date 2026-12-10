#!/bin/bash
# Update (if needed), build and publish Code Caged into a GPG-signed OSTree repo
# that clients consume as a normal Flatpak remote. Used both locally (tools/systemd
# timer) and in CI (.github/workflows/publish.yml).
#
#   build.sh [--force] [--no-sign]
#     --force    rebuild even if VSCode is already current
#     --no-sign  leave the repo unsigned, without summary signature nor static deltas;
#                sign it afterwards with ci/sign-repo.sh (CI does this, so the private
#                key is not on the machine while flatpak-builder runs)
#
# Env:
#   REPO      OSTree repo to publish into  (default: /srv/codecaged/repo)
#   GPG_KEY   key id/fingerprint used to sign commits and summary (required unless --no-sign)
#   WORKDIR   flatpak-builder state/build dirs (default: ~/.cache/codecaged/work)
#   GPG_HOMEDIR  optional, passed to flatpak as --gpg-homedir
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
APP_ID=io.github.davidedg.CodeCaged
MANIFEST="$HERE/$APP_ID.yaml"
REPO=${REPO:-/srv/codecaged/repo}
WORKDIR=${WORKDIR:-$HOME/.cache/codecaged/work}
FORCE=0; SIGN=1; UPD_ARGS=()
for arg in "$@"; do
  case $arg in
    --force) FORCE=1; UPD_ARGS+=(--force) ;;
    --no-sign) SIGN=0 ;;
    *) echo "usage: build.sh [--force] [--no-sign]" >&2; exit 1 ;;
  esac
done
GPG_OPTS=()
if [[ $SIGN == 1 ]]; then
  : "${GPG_KEY:?set GPG_KEY to the signing key id (or use --no-sign)}"
  GPG_OPTS=(--gpg-sign="$GPG_KEY")
  [[ -n ${GPG_HOMEDIR:-} ]] && GPG_OPTS+=(--gpg-homedir="$GPG_HOMEDIR")
fi

rc=0; "$HERE/update-manifest.py" "$MANIFEST" "${UPD_ARGS[@]}" || rc=$?
case $rc in
  0) echo "build.sh: manifest updated, building" ;;
  2) if [[ $FORCE == 0 && -d "$REPO/refs" ]]; then echo "build.sh: nothing to do"; exit 0; fi
     echo "build.sh: VSCode unchanged, building anyway" ;;
  *) echo "build.sh: update-manifest failed (rc=$rc), NOT building" >&2; exit 1 ;;
esac

mkdir -p "$WORKDIR" "$REPO"
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak-builder --user --install-deps-from=flathub --force-clean --disable-rofiles-fuse \
  --state-dir="$WORKDIR/state" --default-branch=stable \
  --repo="$REPO" "${GPG_OPTS[@]}" \
  "$WORKDIR/build" "$MANIFEST"
if [[ $SIGN == 0 ]]; then
  echo "build.sh: built UNSIGNED into $REPO; sign it with ci/sign-repo.sh"; exit 0
fi
flatpak build-update-repo "${GPG_OPTS[@]}" --generate-static-deltas --prune "$REPO"
echo "build.sh: published to $REPO"
