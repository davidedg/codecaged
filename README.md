# Code Caged

<img src="icons/io.github.davidedg.CodeCaged.svg" alt="" width="96" align="right">

The official Microsoft build of **Visual Studio Code**, packaged as a Flatpak with a
**minimal, fixed set of permissions**.

The point is to limit the blast radius of a compromised extension. When you develop
on a remote machine with Remote-SSH, "workspace" extensions run on the remote host,
but **UI extensions still run locally**, in VSCode's extension host: a plain Node.js
process with the same rights as the editor. Installed natively (or as the stock
Flathub package, which grants `--filesystem=host` and host command execution),
that means your whole home directory, your SSH/GPG agents, your keyring, X11 and
your microphone. Code Caged takes those away.

> Not affiliated with or endorsed by Microsoft. "Visual Studio Code" is a trademark
> of Microsoft Corporation. VSCode is downloaded from Microsoft at install time; this
> repository does not redistribute it.

## What the sandbox allows

| Granted | Why |
|---|---|
| `--share=network` | Remote-SSH, extension marketplace |
| `--socket=wayland` | display (native Wayland) |
| `--device=dri` | GPU rendering |
| `--persist=.vscode`, `.vscode-shared`, `.copilot`, `.ssh` | VSCode's own dotfolders (extensions, shared state such as workspace trust, Copilot sessions) and a **dedicated** SSH config/keys, all kept in `~/.var/app/io.github.davidedg.CodeCaged/` instead of your real home |

Everything else is denied, in particular: your home directory and other host files,
X11/Xwayland, audio and microphone (PulseAudio/PipeWire), `/dev` beyond the GPU
(no webcam, `/dev/snd`, input devices), the SSH and GPG agents, the Secret Service /
KWallet keyring, host command execution (`org.freedesktop.Flatpak`), and any D-Bus
name except the desktop portals. Files you pick in the (host-side) file chooser are
passed in one by one through the document portal.

Consequences you should know about:

- Secrets (e.g. GitHub sign-in tokens) are stored with `--password-store=basic`, i.e.
  inside the app's data directory, not in your desktop keyring.
- SSH uses only what you put in `~/.var/app/io.github.davidedg.CodeCaged/.ssh/`.
  Use a key dedicated to your development host(s).
- The integrated terminal is a shell **inside** the sandbox (Freedesktop runtime),
  not your host shell. With Remote-SSH, terminals open on the remote host as usual.
- It is still a shared-kernel sandbox (bubblewrap + seccomp + namespaces), not a VM.
- The network namespace is shared with the host (Flatpak's `--share=network`), so
  host abstract UNIX sockets are reachable. Xwayland's abstract X11 socket refuses
  clients without its auth cookie, which the sandbox cannot read.

## Install

```sh
flatpak remote-add --if-not-exists codecaged https://davidedg.github.io/codecaged/codecaged.flatpakrepo
flatpak install codecaged io.github.davidedg.CodeCaged
```

Before adding the remote, compare the signing key fingerprint shown on
<https://davidedg.github.io/codecaged/> with the one published in this README's
*Signing key* section. Runtimes come from Flathub.

To make it the handler for `vscode://` links (sign-in callbacks, "Open in VS Code"):

```sh
xdg-mime default io.github.davidedg.CodeCaged-url-handler.desktop x-scheme-handler/vscode
```

## How it is built and updated

- The manifest does **not** contain VSCode. It declares Microsoft's RPM as
  `extra-data` (URL + sha256 + size); Flatpak downloads it from Microsoft when you
  install or update, verifies it, and `apply_extra` unpacks it into `/app/extra`.
- [`update-manifest.py`](update-manifest.py) asks Microsoft's update API for the latest
  release, downloads the RPM, checks its sha256 against the API **and its OpenPGP
  signature against Microsoft's release key** ([`microsoft.asc`](microsoft.asc),
  fingerprint `BC52 8686 B50D 79E3 39D3 721C EB3E 94AD BE12 29CF`, checked in an
  isolated keyring), and only then bumps the manifest.
- [`build.sh`](build.sh) builds the Flatpak and publishes it into a GPG-signed OSTree repo.
- [`.github/workflows/publish.yml`](.github/workflows/publish.yml) checks every 8 hours
  whether the published build (described by
  [`published.json`](https://davidedg.github.io/codecaged/published.json), see
  [`ci/publish-state.py`](ci/publish-state.py)) still matches Microsoft's latest release
  and the packaging in this repository. If not, it verifies the new release, builds,
  signs and deploys the repo to GitHub Pages ([`ci/make-site.sh`](ci/make-site.sh)), and
  only then commits the manifest bump. A run that fails half-way is retried at the next
  check. Nothing is republished otherwise, so you are never offered empty updates.
- Microsoft's binaries reach the update API about a day before the GitHub release tag,
  so the API, not GitHub releases, is the trigger. This follows Microsoft's releases
  in real time, instead of waiting for someone to repackage them.

Because the permissions are defined here and not by a third party, letting your
software center auto-update this app does not silently widen its access.

## Build locally

Requires `flatpak`, `flatpak-builder`, `rpm` (for `rpmkeys`) and `python3`.

```sh
GPG_KEY=<your key id> REPO=$PWD/repo ./build.sh --force
flatpak remote-add --user --gpg-import=<your public key> codecaged-local "file://$PWD/repo"
flatpak install --user codecaged-local io.github.davidedg.CodeCaged
```

## Development tools

[`tools/`](tools/) contains helpers for development and self-hosted builds only; they
are not part of the app and not needed to install or use it:

- [`tools/systemd/`](tools/systemd/): example service + timer that run `build.sh`
  periodically on your own build machine, publishing to a local repo.

## Signing key

The Flatpak repository (commits and summary) is signed with:

```
Code Caged Flatpak repository <5574554+davidedg@users.noreply.github.com>
ed25519  18E6 0CA9 D582 188F 8254  614D 7907 58E0 B15C FDFD
```

The same key is embedded in `codecaged.flatpakrepo` / `.flatpakref` and published as
[`codecaged.asc`](https://davidedg.github.io/codecaged/codecaged.asc).
