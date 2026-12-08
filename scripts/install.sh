#!/bin/bash
# Puts a built Niche.app in place of the installed one: copies it beside the installed copy and checks its signature
# there, quits the copy that is running, and only then swaps the two with renames, keeping the old copy until the new
# one is in place and verified. On any failure the old copy is put back. It does not open the app. Used by bundle.sh,
# and by update.sh once a build has succeeded.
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
# Beside the target, so both renames stay on one volume and are atomic. Hidden, so Finder and Spotlight skip them.
STAGED="$INSTALL_DIR/.$APP_NAME.app.new"
OLD="$INSTALL_DIR/.$APP_NAME.app.old"

[ -d "$APP" ] || { echo "error: $APP does not exist; build it first." >&2; exit 1; }
mkdir -p "$INSTALL_DIR"

# An install stopped between the two renames left the old copy aside and none in place: put it back first.
if [ ! -e "$TARGET" ] && [ -d "$OLD" ]; then mv "$OLD" "$TARGET"; fi
rm -rf "$STAGED" "$OLD"
codesign --verify --strict "$APP"

# The new copy, checked where it will live, before anything running is touched.
ditto "$APP" "$STAGED"
codesign --verify --strict "$STAGED" || { rm -rf "$STAGED"; echo "error: the copy beside $TARGET does not verify." >&2; exit 1; }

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

if [ -e "$TARGET" ]; then mv "$TARGET" "$OLD"; fi
if mv "$STAGED" "$TARGET" && codesign --verify --strict "$TARGET"; then
  rm -rf "$OLD"
  echo "==> Installed $TARGET"
else
  rm -rf "$TARGET" "$STAGED"
  if [ -d "$OLD" ]; then mv "$OLD" "$TARGET"; fi
  echo "error: the new copy could not be put in place; the old one was kept." >&2
  exit 1
fi
