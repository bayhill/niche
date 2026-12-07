#!/bin/bash
# Puts a built Niche.app in place of the installed one: quits the copy that is running and copies the new one over
# it. It does not open the app. Used by bundle.sh, and by update.sh once a build has succeeded.
#   scripts/install.sh [path/to/Niche.app]          default build/Niche.app
#   NICHE_INSTALL_DIR=<dir> scripts/install.sh      install there instead of ~/Applications
# With the default folder every running Niche is quit, as bundle.sh always has. With NICHE_INSTALL_DIR only the copy
# running from that folder is, so an install somewhere else never quits the one in ~/Applications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Niche"
APP="${1:-$ROOT/build/$APP_NAME.app}"
INSTALL_DIR="${NICHE_INSTALL_DIR:-$HOME/Applications}"
TARGET="$INSTALL_DIR/$APP_NAME.app"

[ -d "$APP" ] || { echo "error: $APP does not exist; build it first." >&2; exit 1; }
codesign --verify --strict "$APP"
mkdir -p "$INSTALL_DIR"

# The processes to quit: by name, or only the one whose executable is the installed copy's.
PIDS=()
for pid in $(pgrep -x "$APP_NAME" || true); do
  if [ -z "${NICHE_INSTALL_DIR:-}" ] || [ "$(ps -p "$pid" -o comm= 2>/dev/null)" = "$TARGET/Contents/MacOS/$APP_NAME" ]; then
    PIDS+=("$pid")
  fi
done
if [ "${#PIDS[@]}" -gt 0 ]; then
  kill "${PIDS[@]}" 2>/dev/null || true
  # Wait for them to be gone: a copy opened while the old one is still quitting steps aside for it.
  alive() { for pid in "${PIDS[@]}"; do kill -0 "$pid" 2>/dev/null && return 0; done; return 1; }
  for _ in $(seq 1 50); do
    alive || break
    sleep 0.2
  done
fi

rsync -a --delete "$APP/" "$TARGET/"
codesign --verify --strict "$TARGET"
echo "==> Installed $TARGET"
