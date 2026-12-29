#!/usr/bin/env bash
# Adds Taire to the desktop's application menu (per user, no sudo).
# Run `make release` first; `--uninstall` removes the launcher.
# macOS: moves Taire.app into ~/Applications (Launchpad, Spotlight, Dock).
set -euo pipefail

if [[ "$(uname -s)" == Darwin ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  SRC="$ROOT/app/build/macos/Build/Products/Release/Taire.app"
  DEST="$HOME/Applications/Taire.app"
  if [[ "${1:-}" == "--uninstall" ]]; then
    rm -rf "$DEST"
    echo "removed $DEST"
    exit 0
  fi
  if [[ ! -x "$SRC/Contents/MacOS/termexd" ]]; then
    echo "release bundle not found: run 'make release' first" >&2
    exit 1
  fi
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  # Moved, not copied: a second Taire.app in the build folder would also show
  # up in Spotlight and Launchpad.
  mv "$SRC" "$DEST"
  echo "installed: $DEST (open it from Spotlight or Launchpad)"
  exit 0
fi

APP_ID="dev.termex.terminal_ex" # must match APPLICATION_ID in app/linux/CMakeLists.txt
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="$ROOT/app/build/linux/x64/release/bundle"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
DESKTOP="$DATA/applications/$APP_ID.desktop"
ICON="$DATA/icons/hicolor/scalable/apps/$APP_ID.svg"

refresh() {
  update-desktop-database "$DATA/applications" 2>/dev/null || true
  gtk-update-icon-cache -q -t "$DATA/icons/hicolor" 2>/dev/null || true
}

if [[ "${1:-}" == "--uninstall" ]]; then
  rm -f "$DESKTOP" "$ICON"
  refresh
  echo "launcher removed"
  exit 0
fi

if [[ ! -x "$BUNDLE/terminal_ex" || ! -x "$BUNDLE/termexd" ]]; then
  echo "release bundle not found: run 'make release' first" >&2
  exit 1
fi

install -Dm644 "$ROOT/packaging/taire.svg" "$ICON"
mkdir -p "$(dirname "$DESKTOP")"
cat > "$DESKTOP" <<DESK
[Desktop Entry]
Type=Application
Version=1.5
Name=Taire
GenericName=Terminal con voz
Comment=Terminal con splits, workspaces, historial y voz offline
Exec="$BUNDLE/terminal_ex"
Path=$BUNDLE
Icon=$APP_ID
Terminal=false
Categories=System;TerminalEmulator;
Keywords=terminal;shell;voz;voice;tmux;split;whisper;piper;
StartupNotify=true
StartupWMClass=$APP_ID
DESK
chmod 644 "$DESKTOP"
command -v desktop-file-validate >/dev/null && desktop-file-validate "$DESKTOP"
refresh
echo "launcher installed: $DESKTOP"
