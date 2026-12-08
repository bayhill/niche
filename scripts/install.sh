#!/bin/bash
# Puts a built Niche.app in place of the installed one: copies it beside the installed copy and checks its signature
# there, quits the copy that is running, and only then swaps the two in one step, so there is a Niche.app in place at
# every moment. On any failure the old copy is put back, and nothing is left beside it. It does not open the app. Used
# by bundle.sh, and by update.sh once a build has succeeded.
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
# Beside the target, so every rename stays on one volume. Hidden, so Finder and Spotlight skip them.
STAGED="$INSTALL_DIR/.$APP_NAME.app.new"
OLD="$INSTALL_DIR/.$APP_NAME.app.old"

[ -d "$APP" ] || { echo "error: $APP does not exist; build it first." >&2; exit 1; }
mkdir -p "$INSTALL_DIR"

# An install stopped between two renames (see below) left the old copy aside and none in place: put it back first.
if [ ! -e "$TARGET" ] && [ -d "$OLD" ]; then mv "$OLD" "$TARGET"; fi
rm -rf "$STAGED" "$OLD"
codesign --verify --strict "$APP"

# Whatever stops this from here on (a copy that failed half way, say), nothing is left beside the installed copy:
# what is in the staging place is the unfinished new copy, or after the swap the old one.
trap 'rm -rf "$STAGED"' EXIT

# The new copy, checked where it will live, before anything running is touched.
ditto "$APP" "$STAGED" || { echo "error: $APP could not be copied beside $TARGET." >&2; exit 1; }
codesign --verify --strict "$STAGED" || { echo "error: the copy beside $TARGET does not verify." >&2; exit 1; }

# A folder as it really is, whatever symlinks it is reached through; nothing when it cannot be reached.
resolved() { (cd "$1" 2> /dev/null && pwd -P) || true; }

# The processes to quit: by name, or only the one whose executable is the installed copy's. ps names the executable
# by the path it was started with and the target is named as it was given, so a symlink in either (~/Applications kept
# on another disk) would tell the same file apart: both are resolved first. A path that cannot be resolved matches
# nothing.
TARGET_BIN="$(resolved "$TARGET/Contents/MacOS")"
PIDS=()
for pid in $(pgrep -x "$APP_NAME" || true); do
  if [ -z "${NICHE_INSTALL_DIR:-}" ]; then
    PIDS+=("$pid")
    continue
  fi
  exe="$(ps -p "$pid" -o comm= 2> /dev/null || true)"
  [ "$(basename "$exe")" = "$APP_NAME" ] || continue
  dir="$(resolved "$(dirname "$exe")")"
  if [ -n "$dir" ] && [ "$dir" = "$TARGET_BIN" ]; then PIDS+=("$pid"); fi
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

# Swaps two folders in one step: renameatx_np(2) with RENAME_SWAP, which APFS and HFS+ have. rename(2) cannot put one
# folder in place of another that has files in it, and mv has no such option, so it is called through perl, which
# macOS ships: system call 488, AT_FDCWD (-2) for both paths, RENAME_SWAP (2). NICHE_INSTALL_PERL stands in for perl
# in tests, to make the swap fail.
PERL="${NICHE_INSTALL_PERL:-/usr/bin/perl}"
swap() {
  "$PERL" -e 'exit(syscall(488, -2, $ARGV[0], -2, $ARGV[1], 2) == 0 ? 0 : 1)' "$1" "$2" 2> /dev/null
}

if [ -e "$TARGET" ] && swap "$STAGED" "$TARGET"; then
  # The new copy is in place, and the old one is where the new one was.
  if codesign --verify --strict "$TARGET"; then
    echo "==> Installed $TARGET"
  else
    swap "$STAGED" "$TARGET" || { rm -rf "$TARGET"; mv "$STAGED" "$TARGET"; }
    echo "error: the new copy could not be put in place; the old one was kept." >&2
    exit 1
  fi
else
  # Nothing installed yet, or a volume (or a Mac without perl) that cannot swap: two renames, the old copy kept until
  # the new one is in place and verified. Stopped between them there is no Niche.app until the next run, which puts
  # the old one back. Said when there was a copy to swap with, so a swap that never works (a wrong system call number,
  # say) shows in the update log rather than passing for one.
  if [ -e "$TARGET" ]; then
    echo "note: the one-step swap did not work here; putting the new copy in place with two renames"
    mv "$TARGET" "$OLD"
  fi
  if mv "$STAGED" "$TARGET" && codesign --verify --strict "$TARGET"; then
    rm -rf "$OLD"
    echo "==> Installed $TARGET"
  else
    rm -rf "$TARGET"
    if [ -d "$OLD" ]; then mv "$OLD" "$TARGET"; fi
    echo "error: the new copy could not be put in place; the old one was kept." >&2
    exit 1
  fi
fi
