#!/bin/bash
# Updates Niche from the clone it was built from: pulls main, builds it, and only if the build succeeds puts the new
# app in place of the old one (install.sh, which quits it) and opens it. The app runs the copy in its bundle when
# Update is clicked; it can be run by hand too.
#   NICHE_GIT_DIR=<clone>/.git scripts/update.sh
# Environment:
#   NICHE_GIT_DIR         the clone's shared git directory (the app passes the one bundle.sh recorded); required
#   NICHE_INSTALL_DIR     the folder whose Niche.app is replaced (default ~/Applications)
#   NICHE_UPDATE_LOG      what happened (default ~/Library/Caches/Niche/update.log)
#   NICHE_UPDATE_STATUS   one word: running, then installed or failed (default update.status beside the log)
#   NICHE_RELAUNCH=0      do not open the new app
# It detaches first, into a session of its own that ignores hangups, so quitting Niche does not stop it. Then it
# refuses unless the clone's main checkout is on main with nothing uncommitted, pulls with --ff-only, and builds with
# INSTALL=0. On any failure the installed app is left as it was, and the log says why. It needs nothing on PATH
# beyond /usr/bin, /bin, /usr/sbin and /sbin.
set -uo pipefail

# The whole script is one function, read in full before anything runs: the pull below can rewrite files in the clone,
# and bash reads a script as it goes.
main() {
  export PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
  export GIT_TERMINAL_PROMPT=0
  export GIT_SSH_COMMAND="ssh -o BatchMode=yes"
  local log="${NICHE_UPDATE_LOG:-$HOME/Library/Caches/Niche/update.log}"
  local status="${NICHE_UPDATE_STATUS:-$(dirname "$log")/update.status}"
  local install_dir="${NICHE_INSTALL_DIR:-$HOME/Applications}"

  if [ "${NICHE_UPDATE_DETACHED:-}" != "1" ]; then
    mkdir -p "$(dirname "$log")" "$(dirname "$status")"
    : > "$log"
    echo running > "$status"
    # setsid(2) by way of perl, which macOS ships (there is no setsid command): a new session, so the update outlives
    # Niche and the terminal or process that started it.
    NICHE_UPDATE_DETACHED=1 nohup /usr/bin/perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' /bin/bash "$0" "$@" \
      < /dev/null >> "$log" 2>&1 &
    return 0
  fi

  local touched=0
  fail() {
    echo "==> Update failed: $1"
    if [ "$touched" = "0" ]; then
      echo "The installed Niche was not changed."
    elif [ "${NICHE_RELAUNCH:-1}" != "0" ]; then
      open "$install_dir/Niche.app" 2>/dev/null || true
    fi
    echo failed > "$status"
    exit 1
  }

  echo "==> Updating Niche, $(date '+%Y-%m-%d %H:%M:%S')"
  [ -n "${NICHE_GIT_DIR:-}" ] && [ -d "$NICHE_GIT_DIR" ] || fail "The copy of the code it was built from was not found."

  # The clone's main checkout: the shared git directory's own worktree, never a linked one.
  local worktree
  worktree="$(git --git-dir="$NICHE_GIT_DIR" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
  [ -n "$worktree" ] && [ -d "$worktree" ] || fail "The copy of the code has no main checkout."
  echo "Code: $worktree"

  local branch
  branch="$(git -C "$worktree" symbolic-ref --quiet --short HEAD 2>/dev/null)"
  [ "$branch" = "main" ] || fail "The copy of the code is on ${branch:-a detached HEAD}, not main."
  [ -z "$(git -C "$worktree" status --porcelain)" ] || fail "The copy of the code has uncommitted changes."

  mkdir -p "$install_dir"
  [ "$(cd "$install_dir" && pwd -P)" != "$(cd "$worktree" && pwd -P)/build" ] \
    || fail "Niche is installed in the build folder of the code it is built from."

  # One update at a time; a lock left by an update that was killed is taken over.
  LOCK="$status.lock"
  if ! mkdir "$LOCK" 2>/dev/null; then
    kill -0 "$(cat "$LOCK/pid" 2>/dev/null || echo 0)" 2>/dev/null && fail "Another update is running."
    rm -rf "$LOCK"
    mkdir "$LOCK" 2>/dev/null || fail "Another update is running."
  fi
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT

  echo "==> Pulling main"
  git -C "$worktree" pull --ff-only --no-rebase origin main || fail "Pulling main did not succeed."
  echo "Now at $(git -C "$worktree" log -1 --format='%h %s')"

  echo "==> Building"
  (cd "$worktree" && INSTALL=0 scripts/bundle.sh) || fail "The build did not succeed."

  echo "==> Installing in $install_dir"
  touched=1
  NICHE_INSTALL_DIR="$install_dir" "$worktree/scripts/install.sh" "$worktree/build/Niche.app" \
    || fail "The new copy could not be put in place."
  echo installed > "$status"

  if [ "${NICHE_RELAUNCH:-1}" != "0" ]; then
    open "$install_dir/Niche.app" || echo "Niche was updated but did not open; open it from $install_dir."
  fi
  echo "==> Done"
}

main "$@"
