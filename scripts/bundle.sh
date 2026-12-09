#!/bin/bash
# Builds Niche, assembles Niche.app by hand (no Xcode project), signs it and installs it.
#   scripts/bundle.sh            release build, install to ~/Applications (quits a running Niche and replaces the installed
#                                copy; see install.sh, which also takes NICHE_INSTALL_DIR)
#   CONFIG=debug scripts/bundle.sh
#   INSTALL=0 scripts/bundle.sh  build/Niche.app only
#   NICHE_SIGN_IDENTITY="My Identity" scripts/bundle.sh   or a certificate's SHA-1, which names exactly one
#   NICHE_SIGN_REQUIRED=1 scripts/bundle.sh   fail instead of signing ad-hoc when the identity is missing (update.sh)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
INSTALL="${INSTALL:-1}"
APP_NAME="Niche"
# The bundle identifier has one source: Resources/Info.plist.
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ROOT/Resources/Info.plist")"
# Code-signing identity, by name or by its certificate's SHA-1. Override with NICHE_SIGN_IDENTITY; falls back to ad-hoc
# signing when it is not in the keychain, or is there but has expired or been revoked, and says which.
IDENTITY="${NICHE_SIGN_IDENTITY:-Niche Local Signing}"
APP="$ROOT/build/$APP_NAME.app"

cd "$ROOT"
# Chosen before building, so a missing required identity fails at once. Whatever it was asked for by, the app is
# signed with one certificate's SHA-1 (sign-identity.sh): a name can belong to several, and codesign then refuses.
SIGN_STATUS=0
SIGN="$("$ROOT/scripts/sign-identity.sh" resolve "$IDENTITY")" || SIGN_STATUS=$?
if [ "$SIGN_STATUS" = "0" ]; then
  :
elif [ "$SIGN_STATUS" != "1" ] && [ "$SIGN_STATUS" != "3" ]; then
  exit 1
elif [ "$SIGN_STATUS" = "3" ] && [ "${NICHE_SIGN_REQUIRED:-0}" = "1" ]; then
  echo "error: the certificate the installed copy is signed with ($IDENTITY) is in the keychain, but it has expired," >&2
  echo "       been revoked or is not valid yet, so it can no longer sign. Make a new certificate and build Niche again" >&2
  echo "       from your clone with it; macOS will then ask for Calendar, Automation and folder access once more." >&2
  exit 1
elif [ "$SIGN_STATUS" = "3" ]; then
  SIGN="-"
  echo "warning: '$IDENTITY' is in the keychain, but it has expired, been revoked or is not valid yet; ad-hoc signing"
  echo "         (permissions will not persist across rebuilds). Make a new certificate to sign with again."
elif [ "${NICHE_SIGN_REQUIRED:-0}" = "1" ]; then
  echo "error: the certificate the installed copy is signed with ($IDENTITY) is not in the keychain with its private" >&2
  echo "       key. A copy signed with another certificate, even one of the same name, or ad-hoc would make macOS ask" >&2
  echo "       for Calendar, Automation and folder access again. Build Niche again from your clone to sign it with a" >&2
  echo "       certificate that is there." >&2
  exit 1
else
  SIGN="-"; echo "warning: '$IDENTITY' not found; ad-hoc signing (permissions will not persist across rebuilds)"
fi
echo "==> Building ($CONFIG)"
swift build -c "$CONFIG" --product "$APP_NAME"
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

# SwiftPM resource bundles resolve through Bundle.module, which does not work in a hand-assembled app.
if compgen -G "$BIN/Niche_*.bundle" > /dev/null; then
  echo "error: a Niche target declares SwiftPM resources ($(basename "$(compgen -G "$BIN/Niche_*.bundle" | head -1)"))." >&2
  echo "       Put files in Resources/ or Support/ and load them via Bundle.main instead." >&2
  exit 1
fi

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
sed "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"

# Where this copy was built from, so the app can tell when main has moved on (Sources/Updates). The git directory is
# the clone's shared one, not this worktree's, which may be removed once its branch is merged; update.sh, which builds
# in a copy of its own, names the clone it took main from with NICHE_BUILD_GIT_DIR. When it updates a copy built from
# a branch, it builds that branch's commit with main added, a commit only its own copy has: it names the branch commit
# with NICHE_BUILD_COMMIT and the main it added with NICHE_BUILD_MAIN, both of which the clone knows. It builds a
# commit with no branch checked out, so it names the branch too, with NICHE_BUILD_BRANCH (which may be empty: a copy
# built from no branch). Outside a checkout the keys are left out and the app says nothing about updates; nothing here
# fails the build.
if BUILT_COMMIT="$(git rev-parse --verify --quiet HEAD 2>/dev/null)"; then
  BUILT_COMMIT="${NICHE_BUILD_COMMIT:-$BUILT_COMMIT}"
  GIT_COMMON_DIR="${NICHE_BUILD_GIT_DIR:-$(git rev-parse --path-format=absolute --git-common-dir)}"
  BUILT_BRANCH="${NICHE_BUILD_BRANCH-$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)}"
  if [ -n "$(git status --porcelain 2>/dev/null)" ]; then BUILT_DIRTY=true; else BUILT_DIRTY=false; fi
  plutil -insert NicheBuildCommit -string "$BUILT_COMMIT" "$APP/Contents/Info.plist"
  plutil -insert NicheGitDir -string "$GIT_COMMON_DIR" "$APP/Contents/Info.plist"
  plutil -insert NicheBuildBranch -string "$BUILT_BRANCH" "$APP/Contents/Info.plist"
  plutil -insert NicheBuildDirty -bool "$BUILT_DIRTY" "$APP/Contents/Info.plist"
  if [ -n "${NICHE_BUILD_MAIN:-}" ]; then
    plutil -insert NicheBuildMain -string "$NICHE_BUILD_MAIN" "$APP/Contents/Info.plist"
  fi
fi
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# App icon: macOS 26 .icon (Icon Composer) if present, else a plain .icns.
if [ -d Resources/AppIcon.icon ]; then
  xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --app-icon AppIcon \
    --platform macosx --minimum-deployment-target 26.0 --output-partial-info-plist "$ROOT/build/icon.plist" > /dev/null
elif [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

# Licence and third-party notices travel with the binary.
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"

# The updater the app runs when Update is clicked (scripts/update.sh).
cp scripts/update.sh "$APP/Contents/Resources/update.sh"

# Claude Code plugin (installed into the user's Claude config only on explicit opt-in inside the app).
if [ -n "$(ls -A Support/ClaudePlugin 2>/dev/null)" ]; then
  cp -R Support/ClaudePlugin "$APP/Contents/Resources/ClaudePlugin"
fi

# The build-watch plugin (Tools/build-watch, its tests left out), in a marketplace of its own. Installed into Claude
# Code only when the user sets it up in Test devices; from then on Niche refreshes that copy from this one at start
# (BuildWatchPlugin.swift).
BW="$APP/Contents/Resources/BuildWatchPlugin"
cp -R Support/BuildWatchPlugin "$BW"
mkdir -p "$BW/plugins"
cp -R Tools/build-watch "$BW/plugins/build-watch"
rm -rf "$BW/plugins/build-watch/tests" "$BW/plugins/build-watch/.gitignore" "$BW/plugins/build-watch/.claude-plugin/types"
# Each build's plugin is a version of its own ("0.1.0-build.812.h1a2b3c4d": the build number, then a hash of the plugin's
# files), so Claude Code can tell it from the last should it run a cached copy rather than the folder
# (ClaudePluginInstaller.prepare). The hash tells apart a rebuild with uncommitted changes, and branches at the same
# commit count.
PLUGIN_HASH=$(cd "$BW/plugins/build-watch" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum | shasum | cut -c1-8)
sed -i '' -E "s/(\"version\": *\"[^\"+-]+)[^\"]*\"/\1-build.$BUILD_NUMBER.h$PLUGIN_HASH\"/" "$BW/plugins/build-watch/.claude-plugin/plugin.json"

# Now Playing adapter: build.sh <outdir> must produce MediaRemoteAdapter.framework and mediaremote-adapter.pl.
if [ -x Vendor/MediaRemoteAdapter/build.sh ]; then
  echo "==> Building MediaRemoteAdapter"
  OUT="$ROOT/build/adapter"
  rm -rf "$OUT" && mkdir -p "$OUT"
  Vendor/MediaRemoteAdapter/build.sh "$OUT"
  cp -R "$OUT/MediaRemoteAdapter.framework" "$APP/Contents/Frameworks/"
  cp "$OUT/mediaremote-adapter.pl" "$APP/Contents/Resources/"
  # Ours, not upstream's: ends the stream when Niche is killed or crashes.
  cp Support/adapter-watchdog.pl "$APP/Contents/Resources/"
fi

echo "==> Signing with: $SIGN"
find "$APP/Contents/Frameworks" -maxdepth 1 -mindepth 1 -print0 | while IFS= read -r -d '' nested; do
  codesign --force --sign "$SIGN" "$nested"
done
# Hardened runtime: another process cannot load code into the app to borrow its Calendar, folder or Automation access.
codesign --force --sign "$SIGN" --identifier "$BUNDLE_ID" --options runtime --entitlements Resources/Niche.entitlements "$APP"
codesign --verify --strict "$APP"

if [ "$INSTALL" = "1" ]; then
  "$ROOT/scripts/install.sh" "$APP"
fi
