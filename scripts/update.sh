#!/bin/bash
# Updates Niche to the newest main: fetches it into the clone the app was built from, checks it out in a copy of the
# code kept for updating alone, builds it there, and only if the build succeeds puts the new app in place of the old one
# (install.sh, which quits it) and opens it. The app runs the copy in its bundle when Update is clicked; it can be run
# by hand too.
# A copy built from a branch (a commit main does not have) keeps it: the updater checks out the commit the installed
# copy was built from, adds the newest main to it with a merge, and builds that. When the two change the same lines it
# stops before building, and the installed copy stays as it was. The installed copy's Info.plist says which commit it
# was built from; one with nothing recorded there gets main.
#   NICHE_GIT_DIR=<clone>/.git scripts/update.sh
# Environment:
#   NICHE_GIT_DIR         the clone's shared git directory (the app passes the one bundle.sh recorded); required
#   NICHE_SOURCE_DIR      the updater's own copy of the code (default ~/Library/Caches/Niche/source); made when missing
#   NICHE_INSTALL_DIR     the folder whose Niche.app is replaced (default ~/Applications)
#   NICHE_UPDATE_LOG      what happened (default ~/Library/Caches/Niche/update.log)
#   NICHE_UPDATE_STATUS   one word: running, then installed or failed (default update.status beside the log)
#   NICHE_RELAUNCH=0      do not open the new app
#   NICHE_BUILD_COMMIT    the commit the installed copy was built from (default: what its Info.plist says)
# The new copy is signed as the installed one is: with the same identity when it was signed with one, and the build
# fails rather than sign ad-hoc when that identity is missing, since macOS would then ask for every permission again.
# It detaches first, into a session of its own that ignores hangups, so quitting Niche does not stop it. The clone
# gets only a fetch of main into origin/main: its branches, its checkout and its uncommitted work are never touched,
# so an update works whatever the clone is doing. The build records the clone, not the updater's copy, as where it came
# from, so the next check still asks the clone, and a deleted updater's copy is simply made again. On any failure the
# installed app is left as it was, and the log says why. It needs nothing on PATH beyond /usr/bin, /bin, /usr/sbin and
# /sbin.
set -uo pipefail

# The whole script is one function, read in full before anything runs: bash reads a script as it goes, and a checkout
# can rewrite the file it is reading when this is run by hand from the updater's copy.
main() {
  export PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
  export GIT_TERMINAL_PROMPT=0
  export GIT_SSH_COMMAND="ssh -o BatchMode=yes"
  local log="${NICHE_UPDATE_LOG:-$HOME/Library/Caches/Niche/update.log}"
  local status="${NICHE_UPDATE_STATUS:-$(dirname "$log")/update.status}"
  local install_dir="${NICHE_INSTALL_DIR:-$HOME/Applications}"
  local source="${NICHE_SOURCE_DIR:-$HOME/Library/Caches/Niche/source}"
  LOCK="$status.lock"
  # Whether the update that holds the lock is still alive. (A pid of 0 would ask about this whole process group.)
  lock_held() {
    local pid
    pid="$(cat "$LOCK/pid" 2>/dev/null)"
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null
  }

  if [ "${NICHE_UPDATE_DETACHED:-}" != "1" ]; then
    # A second update while one runs would wipe the first one's log and status: refuse before touching either.
    if lock_held; then
      echo "Another update is running; its log is $log." >&2
      return 1
    fi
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
  local git_dir
  git_dir="$(cd "$NICHE_GIT_DIR" && pwd -P)"

  # One update at a time; a lock left by an update that was killed is taken over.
  if ! mkdir "$LOCK" 2>/dev/null; then
    lock_held && fail "Another update is running."
    rm -rf "$LOCK"
    mkdir "$LOCK" 2>/dev/null || fail "Another update is running."
  fi
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT

  # The updater's copy is reset and cleaned below, so it must be a folder of its own: empty when it is made, marked
  # as the updater's, and neither the clone nor inside it.
  mkdir -p "$source" || fail "The folder for the updater's copy of the code could not be made."
  source="$(cd "$source" && pwd -P)"
  case "$source/" in
    "$(dirname "$git_dir")"/*) fail "The updater's copy of the code would be inside the clone." ;;
  esac
  case "$git_dir/" in
    "$source"/*) fail "The clone is inside the folder for the updater's copy of the code." ;;
  esac

  echo "==> Fetching main"
  git --git-dir="$git_dir" fetch --quiet --no-tags --no-recurse-submodules origin \
    "+refs/heads/main:refs/remotes/origin/main" || fail "Fetching main did not succeed."
  local main_commit
  main_commit="$(git --git-dir="$git_dir" rev-parse --verify --quiet "refs/remotes/origin/main^{commit}")" \
    || fail "Main could not be read."

  # What the installed copy was built from. A commit main does not have is a branch, which the update keeps.
  local plist="$install_dir/Niche.app/Contents/Info.plist"
  local built="${NICHE_BUILD_COMMIT:-$(plutil -extract NicheBuildCommit raw -o - "$plist" 2>/dev/null || true)}"
  [[ "$built" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]] || built=""
  local branch
  branch="$(plutil -extract NicheBuildBranch raw -o - "$plist" 2>/dev/null || true)"
  git check-ref-format --branch "$branch" > /dev/null 2>&1 || branch=""
  local combine=0
  if [ -n "$built" ]; then
    git --git-dir="$git_dir" cat-file -e "$built^{commit}" 2>/dev/null \
      || fail "The commit this copy was built from ($built) is no longer in the clone; update it from your copy of the code."
    git --git-dir="$git_dir" merge-base --is-ancestor "$built" "$main_commit" || combine=1
  fi

  if [ ! -d "$source/.git" ]; then
    [ -z "$(ls -A "$source")" ] || fail "$source is not empty and is not the updater's copy of the code."
    echo "==> Making the updater's copy of the code in $source (the first update builds everything, so it takes a while)"
    git clone --quiet --no-checkout "$git_dir" "$source" || fail "The updater's copy of the code could not be made."
    git -C "$source" config niche.updater true
  fi
  [ "$(git -C "$source" config --get niche.updater)" = "true" ] \
    || fail "$source is a copy of the code the updater did not make; it is left alone."
  git -C "$source" fetch --quiet --no-tags --no-recurse-submodules "$git_dir" \
    "+refs/remotes/origin/main:refs/remotes/origin/main" || fail "The updater's copy of the code could not take main."
  # Whatever an earlier update left half done, a merge that was stopped included, is put back first.
  git -C "$source" reset --quiet --hard 2>/dev/null || true
  if [ "$combine" = "0" ]; then
    # A branch named main, so the build records that it was made from main. Ignored files (the build folders) are
    # kept, so later builds are quick.
    git -C "$source" checkout --quiet --force -B main refs/remotes/origin/main || fail "Main could not be checked out."
    git -C "$source" clean -ffdq || fail "Main could not be checked out cleanly."
    unset NICHE_BUILD_COMMIT NICHE_BUILD_MAIN
  else
    # Always the commit the installed copy was built from, never an earlier update's merge: every update starts from
    # what the clone knows, so a deleted copy of the code is simply made again. The branch keeps its name, so the build
    # records it.
    echo "==> Adding main to the branch this copy was built from${branch:+ ($branch)}"
    git -C "$source" fetch --quiet --no-tags --no-recurse-submodules "$git_dir" "$built" \
      || fail "The updater's copy of the code could not take the commit this copy was built from."
    if [ -n "$branch" ]; then
      git -C "$source" checkout --quiet --force -B "$branch" "$built" || fail "The branch could not be checked out."
    else
      git -C "$source" checkout --quiet --force --detach "$built" || fail "The commit could not be checked out."
    fi
    git -C "$source" clean -ffdq || fail "The branch could not be checked out cleanly."
    # Who made the merge is the updater; the user's own git settings (signing, hooks) are not asked.
    if ! git -C "$source" -c user.name="Niche updater" -c user.email="updater@niche.invalid" \
      -c commit.gpgsign=false -c core.hooksPath=/dev/null \
      merge --quiet --no-edit --no-ff -m "Add main to ${branch:-the build}" "$main_commit"; then
      echo "Changed on both sides:"
      git -C "$source" diff --name-only --diff-filter=U | sed 's/^/  /'
      git -C "$source" merge --abort 2>/dev/null || git -C "$source" reset --quiet --hard 2>/dev/null || true
      fail "Your branch and main change the same lines, so they could not be put together; update it from your copy of the code."
    fi
    export NICHE_BUILD_COMMIT="$built" NICHE_BUILD_MAIN="$main_commit"
  fi
  echo "Now at $(git -C "$source" log -1 --format='%h %s')"

  mkdir -p "$install_dir"
  [ "$(cd "$install_dir" && pwd -P)" != "$source/build" ] || fail "Niche is installed in the updater's build folder."

  # Signed as the installed copy is. The app is started from Finder or at login, so it never has the shell's
  # NICHE_SIGN_IDENTITY: the installed copy's own signature says which identity to use.
  local identity
  identity="$(codesign -dvv "$install_dir/Niche.app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
  if [ -n "$identity" ]; then
    echo "Signing with: $identity, as the installed copy is"
    export NICHE_SIGN_IDENTITY="$identity" NICHE_SIGN_REQUIRED=1
  fi

  # The build names the clone as it was given, which is how the app recorded it.
  echo "==> Building"
  (cd "$source" && INSTALL=0 NICHE_BUILD_GIT_DIR="$NICHE_GIT_DIR" scripts/bundle.sh) || fail "The build did not succeed."

  echo "==> Installing in $install_dir"
  touched=1
  NICHE_INSTALL_DIR="$install_dir" "$source/scripts/install.sh" "$source/build/Niche.app" \
    || fail "The new copy could not be put in place."
  echo installed > "$status"

  if [ "${NICHE_RELAUNCH:-1}" != "0" ]; then
    open "$install_dir/Niche.app" || echo "Niche was updated but did not open; open it from $install_dir."
  fi
  echo "==> Done"
}

main "$@"
