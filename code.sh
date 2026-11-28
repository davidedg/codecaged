#!/bin/sh
# Launcher inside the sandbox. Same invocation as Flathub's com.visualstudio.code:
# zypak redirects Chromium's sandbox to Flatpak sub-sandboxes; cli.js then
# re-execs Electron with ELECTRON_RUN_AS_NODE removed.
#   --ozone-platform=wayland : native Wayland (no X11 socket is granted)
#   --password-store=basic   : no keyring access is granted; secrets stay in the app dir
exec env ELECTRON_RUN_AS_NODE=1 \
  /app/bin/zypak-wrapper.sh /app/extra/vscode/code /app/extra/vscode/resources/app/out/cli.js \
  --ozone-platform=wayland --password-store=basic \
  "$@"
