# CLAUDE.md

Guidance for working on this repository. Read [README.md](README.md) first: it is the
user-facing description (permissions, install, how publishing works, signing key).

## What this is

Code Caged = Microsoft's official VSCode build in a Flatpak with a **minimal, fixed
permission set**, to limit what a compromised *local* (UI) extension can reach when
VSCode is used as a Remote-SSH client. The repo never contains VSCode: the manifest
declares Microsoft's RPM as `extra-data`, downloaded and verified on the user's machine.
Published as a GPG-signed OSTree repo on GitHub Pages; **not** on Flathub (IDE /
duplicate / trademark rules make it ineligible — don't propose it).

## Layout

| Path | Role |
|---|---|
| `io.github.davidedg.CodeCaged.yaml` | Flatpak manifest: finish-args (the whole permission set), extra-data RPM, `apply_extra` |
| `code.sh` | launcher, installed as `/app/bin/code` (zypak + Electron flags) |
| `*.desktop`, `*.metainfo.xml`, `icons/` | desktop integration / AppStream |
| `update-manifest.py` | queries Microsoft's update API, downloads RPM, verifies sha256 + OpenPGP signature, bumps url/sha256/size |
| `microsoft.asc` | pinned Microsoft release key (fingerprint hardcoded in `update-manifest.py`) |
| `build.sh` | update (if needed) → `flatpak-builder` → signed OSTree repo (`--no-sign`: unsigned, for `ci/sign-repo.sh`) |
| `ci/sign-repo.sh` | signs every ref + summary + static deltas of an unsigned repo, then verifies it with the public key only |
| `ci/make-site.sh` | builds the Pages site (`.flatpakrepo`, `.flatpakref`, key, `index.html`, `published.json`) |
| `ci/publish-state.py` | writes `published.json` (state of the published build) and compares it with Microsoft's latest release and the packaging files: decides whether CI publishes |
| `.github/workflows/publish.yml` | 8-hourly check → build → deploy to Pages → commit bump / verify |
| `.github/dependabot.yml` | monthly updates of the SHA-pinned actions |
| `tools/` | dev / self-hosting helpers only, not part of the app |

## Invariants — do not break

- **Permissions stay minimal.** Never add `--filesystem=*`, `--socket=x11|fallback-x11|pulseaudio|ssh-auth|gpg-agent`,
  `--talk-name=*`, `--system-talk-name=*`, `--device=all`, `--allow=devel`, `--share=ipc`
  or `org.freedesktop.Flatpak` access. Any change to `finish-args` must be justified in
  a manifest comment and reflected in the README permissions table, the metainfo **and** the
  "What it can use / can't reach" lists of the Pages index.html (`ci/make-site.sh`).
- **No empty republishes.** The live site's `published.json` is the state of truth, not
  the manifest in git. The workflow rebuilds only when Microsoft's latest release differs
  from the published one, when the packaging files differ from the published build
  (hash with the manifest's url/sha256/size blanked), when `published.json` is missing,
  or on `gh workflow run publish -f force=true`. Docs/tools/CI-only changes must not
  trigger a publish. If you add a new file that is installed into the app, add it to
  **both** the `paths:` filter and `PACKAGING_FILES` in `ci/publish-state.py`.
  Changing what `published.json` contains or how the hash is computed republishes once
  (the live state no longer matches); bump `FORMAT` if the meaning changes.
- **Trust chain in `update-manifest.py`**: sha256 must match the API, the RPM signature
  must verify against *only* `microsoft.asc` in an isolated `rpmkeys --root`, and the
  signer fingerprint must equal `MS_FINGERPRINT`. Never weaken or skip this. Exit codes
  `0` updated / `2` up to date / `1` error are relied on by `build.sh` and the workflow.
- `update-manifest.py` is stdlib-only Python; keep it that way.
- The `BLOCK_RE` regex depends on the exact shape of the extra-data block
  (`filename: code.rpm`, optional `only-arches`, then `url`, `sha256`, `size`). Keep that order.
- App-id `io.github.davidedg.CodeCaged` is fixed (renaming breaks every install). The
  Wayland app_id comes from `desktopName` in VSCode's `package.json`, rewritten by the
  `sed` in `apply_extra`; `StartupWMClass` in the `.desktop` file must match it.
- Metainfo must keep saying it follows Microsoft's releases in real time (it does: the
  update API is the trigger, not GitHub release tags, which lag ~1 day).
- Code, comments, docs and commit messages in English.

## Why things are the way they are (learned the hard way)

- **Runtime is `org.freedesktop.Sdk`, not Platform.** With Platform, VSCode's built-in
  tooling is missing and e.g. the Remote-SSH "Open a Remote Window" quick pick comes up empty.
- **`--persist` vs XDG dirs.** Flatpak points `XDG_CONFIG_HOME`/`XDG_DATA_HOME`/`XDG_CACHE_HOME`
  to `~/.var/app/<id>/{config,data,cache}`, which VSCode honours (`config/Code`). But VSCode
  hardcodes `~/.vscode` (extensions, argv.json), `~/.vscode-shared` (shared state DB:
  **workspace trust** lives here) and `~/.copilot`, and ssh hardcodes `~/.ssh`; those need
  `--persist`, otherwise they are recreated empty at each start. If a new VSCode release
  adds another hardcoded `$HOME/.something`, it needs a `--persist` too (check
  `product.json` `dataFolderName` / `sharedDataFolderName`).
- **`SSH_AUTH_SOCK` is unset** on purpose: the agent socket is not exposed, ssh uses only
  the app-private `~/.ssh`.
- **`--password-store=basic`**: no keyring access, secrets live in the app data dir.
- **Wayland only** (`--ozone-platform=wayland`), no X11 fallback.
- `package.json` is not in VSCode's integrity-checked file list (`product.json`
  `checksums`), so patching `desktopName` does not trigger the "installation is corrupt" warning.
- File access works only via the document portal (file chooser). Portal grants persist
  per app; inspect/reset with `flatpak permission-show` / `flatpak permission-reset <app-id>`.

## Development environment

The repo can be edited anywhere, but building and testing need a **Linux machine with
`flatpak`, `flatpak-builder`, `rpm` (for `rpmkeys`), `python3`, `gnupg` and `ostree`**, and
for GUI tests a **Wayland desktop session**. Prefer a disposable VM (e.g. Fedora
Workstation/KDE) over your daily machine: tests install apps and leave portal grants and
app data behind. Keep a log of what you change on it.

Quick checks that need no build:

```sh
./update-manifest.py --check io.github.davidedg.CodeCaged.yaml; echo $?   # 0 = newer release, 2 = current
ci/publish-state.py check --published-url https://davidedg.github.io/codecaged/published.json; echo $?
                                                    # 0 = CI would publish, 2 = live site is current
bash -n build.sh ci/make-site.sh code.sh
```

Local build with a throwaway signing key (never use the production key locally):

```sh
gpg --quick-gen-key --batch --passphrase '' "Code Caged test" ed25519 sign never
GPG_KEY=<test key fpr> REPO=$PWD/repo ./build.sh --force
gpg --export <test key fpr> > /tmp/test.gpg
flatpak remote-add --user --gpg-import=/tmp/test.gpg codecaged-local "file://$PWD/repo"
flatpak install --user codecaged-local io.github.davidedg.CodeCaged
```

Verifying the sandbox after a change:

```sh
flatpak info --show-permissions io.github.davidedg.CodeCaged
flatpak run --command=sh io.github.davidedg.CodeCaged -c 'ls ~; echo $SSH_AUTH_SOCK'
ls ~/.var/app/io.github.davidedg.CodeCaged/
```

Testing pitfalls:

- To test persistence (e.g. workspace trust), **quit VSCode normally** (File > Exit).
  `flatpak kill` / SIGTERM skips the state flush and gives false negatives.
- When "wiping" VSCode state for a clean test, remember `~/.vscode-shared` and `~/.copilot`,
  not just `~/.config/Code` and `~/.vscode`.
- `flatpak-builder` inside a privileged container on an **SELinux-enforcing** host fails
  with `fsetxattr(security.selinux)`; that is a host artifact, it works on GitHub's
  Ubuntu runners. Build natively on SELinux hosts.
- On SELinux hosts systemd cannot exec scripts labelled `user_home_t`; run them via
  `/usr/bin/bash script` (see `tools/systemd/`).

## Publishing (CI)

`.github/workflows/publish.yml` needs, in the repository settings:

- Pages source: **GitHub Actions**
- Environment **`signing`**, deployment branches limited to `main`, holding the secret
  `GPG_PRIVATE_KEY` (armored private signing key, no passphrase). Not a repository
  secret: workflows on other branches must not be able to read it.
- Repository variable `GPG_KEY_ID`: its fingerprint (public; must match the README
  *Signing key* section)

**Signing-key exposure is kept minimal**: the `build` job uses `environment: signing`
with `deployment: false` (no deployment record), builds with `build.sh --no-sign`, and
only the "Sign and verify repository" step gets the secret, after flatpak-builder and
all downloads. It imports the key, runs `ci/sign-repo.sh` (fails unless everything
verifies with the public key alone) and deletes the secret key even on failure. Keep
it that way: never put the secret in job-level `env:`, in a `${{ }}` inside `run:`,
or in any other step, and never print anything derived from it.

Jobs: `check` (compare with the live `published.json`) → `build` (Fedora container,
read-only token: update-manifest + build + sign + site) → `deploy` (Pages, one retry)
→ `commit` and `verify`. The manifest bump is committed to `main` as
`github-actions[bot]` **only after a successful deploy**, so **`git pull --rebase`
before pushing**. Those bot commits also keep the scheduled workflow alive (GitHub
disables schedules after 60 days without repo activity).

- Manual run: `gh workflow run publish` (publishes only if something changed);
  `gh workflow run publish -f force=true` rebuilds anyway;
  `gh workflow run publish -f force=true -f dry_run=true` builds, signs with the real
  key and verifies, but does not deploy or commit (test CI changes without publishing).
- A failed build or deploy needs no action: the next check sees the old state and
  retries. "Re-run failed jobs" on `deploy` redeploys the same signed artifact (kept 7 days).
- Pages is behind a CDN (`max-age=600`): `published.json` can be up to 10 minutes old.
  `verify` waits for the new build, and the concurrency group keeps the next run waiting.
- If `commit` fails after a deploy, the site is ahead of git: `check` warns, and the next
  bump realigns it.
- Actions are pinned to commit SHAs (`# vX.Y.Z` comments); update them via the
  Dependabot PRs.

If the signing key ever changes, every user must re-add the remote: treat it as a
breaking event, update README, and announce it.

## Commits

Commit only when asked. Don't commit build outputs (`repo/`, `site/`, `.flatpak-builder/`,
see `.gitignore`), private keys, or anything machine/person-specific (hostnames, user
names, home paths, private email addresses).
