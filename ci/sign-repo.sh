#!/bin/bash
# Sign an OSTree repo built with `build.sh --no-sign`, then verify it as a client would,
# using ONLY the public key: CI runs this as the one step that sees the private key, after
# flatpak-builder, so third-party build tooling never runs while the key is present.
#
#   sign-repo.sh REPO GPG_KEY
#     REPO     repo built by build.sh --no-sign
#     GPG_KEY  signing key fingerprint (its secret part must be in the keyring)
# Env: GPG_HOMEDIR (optional) is passed to ostree/flatpak/gpg as the keyring directory.
#
# Signs every ref (the app, its .Debug extension and the appstream branches that
# flatpak-builder already exported), then regenerates appstream, summary and static
# deltas signed (deltas embed the commit signatures, so they come after signing).
# Fails unless every ref and the summary verify against the public key alone.
set -euo pipefail
REPO=$1; KEY=$2
HOMEDIR_OPT=(); GPG_ARGS=()
if [[ -n ${GPG_HOMEDIR:-} ]]; then
  HOMEDIR_OPT=(--gpg-homedir="$GPG_HOMEDIR"); GPG_ARGS=(--homedir "$GPG_HOMEDIR")
fi
[[ -d $REPO/refs/heads ]] || { echo "sign-repo: $REPO is not an OSTree repo" >&2; exit 1; }

mapfile -t refs < <(ostree --repo="$REPO" refs)
[[ " ${refs[*]} " == *" app/"* ]] || { echo "sign-repo: no app ref in $REPO" >&2; exit 1; }
for ref in "${refs[@]}"; do
  echo "sign-repo: signing $ref"
  ostree --repo="$REPO" gpg-sign "${HOMEDIR_OPT[@]}" "$ref" "$KEY"
done
flatpak build-update-repo --gpg-sign="$KEY" "${HOMEDIR_OPT[@]}" --generate-static-deltas --prune "$REPO"

# Verify with the public key only, in throwaway client state.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
gpg --batch "${GPG_ARGS[@]}" --export "$KEY" > "$tmp/pub.gpg"
[[ -s $tmp/pub.gpg ]] || { echo "sign-repo: public key $KEY not found" >&2; exit 1; }

ostree --repo="$tmp/ostree" init --mode=archive
ostree --repo="$tmp/ostree" remote add --set=gpg-verify=true --set=gpg-verify-summary=true \
  --gpg-import="$tmp/pub.gpg" check "file://$(cd "$REPO" && pwd)"
ostree --repo="$tmp/ostree" remote summary check >/dev/null
mapfile -t all_refs < <(ostree --repo="$REPO" refs)
for ref in "${all_refs[@]}"; do
  ostree --repo="$tmp/ostree" pull --commit-metadata-only check "$ref" >/dev/null
  echo "sign-repo: verified $ref"
done

# The way Flatpak clients read the repo (summary index + its signature).
export FLATPAK_USER_DIR=$tmp/flatpak
flatpak --user remote-add --gpg-import="$tmp/pub.gpg" check "file://$(cd "$REPO" && pwd)"
flatpak --user remote-ls check >/dev/null
echo "sign-repo: $REPO signed with $KEY and verified (${#all_refs[@]} refs, summary)"
