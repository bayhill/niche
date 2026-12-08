#!/bin/bash
# Updates Niche to the newest main: fetches it into the clone the app was built from, checks it out in a copy of the
# code kept for updating alone, builds it there, and only if the build succeeds puts the new app in place of the old one
# (install.sh, which quits it) and opens it. The app runs the copy in its bundle when Update is clicked; it can be run
# by hand too.
# A copy built from a branch (a commit main does not have) keeps it: the updater checks out the commit the installed
# copy was built from, adds the newest main to it with a merge, and builds that. When the two change the same lines it
# stops before building, the installed copy stays as it was, and the status says "clashed", with the commit that
# clashed in a file beside it, so the app does not offer the same update again until that copy is built anew. The
# installed copy's Info.plist says which commit it was built from; one with nothing recorded there gets main.
# A copy built with uncommitted changes is refused, since the update would replace them with what was committed.
#   NICHE_GIT_DIR=<clone>/.git scripts/update.sh
# Environment:
#   NICHE_GIT_DIR         the clone's shared git directory (the app passes the one bundle.sh recorded); required
#   NICHE_SOURCE_DIR      the updater's own copy of the code (default ~/Library/Caches/Niche/source); made when missing
#   NICHE_INSTALL_DIR     the folder whose Niche.app is replaced (default ~/Applications)
#   NICHE_UPDATE_LOG      what happened (default ~/Library/Caches/Niche/update.log)
#   NICHE_UPDATE_STATUS   one word: running, then installed, failed or clashed (default update.status beside the log).
#                         After a clash, the same name with .clashed added holds the commit that clashed.
#   NICHE_RELAUNCH=0      do not open the new app
#   NICHE_BUILD_COMMIT    the commit the installed copy was built from (default: what its Info.plist says)
#   NICHE_BUILD_BRANCH    the name of the branch it was built from (default: what its Info.plist says)
#   NICHE_FORCE=1         replace a copy built with uncommitted changes, which are not in the new copy
# The new copy is signed as the installed one is: with the very certificate it was signed with, found by its SHA-1
# rather than its name, and the build fails rather than sign with another or ad-hoc when that certificate is not in the
# keychain, since macOS would then ask for every permission again. A copy that was signed ad-hoc has no certificate to
# keep: it is updated all the same, signed as bundle.sh signs by default (Niche Local Signing when the keychain has it,
# else ad-hoc), and the log says which.
# It detaches first, into a session of its own that ignores hangups, so quitting Niche does not stop it. The clone
# gets only a fetch of main into origin/main, by the clone's own remote and its own SSH settings: its branches, its
# checkout, its uncommitted work and its FETCH_HEAD are never touched, none of its hooks run and no tidying (gc,
# maintenance) is started in it, so an update works whatever the clone is doing. The build records the clone, not the updater's copy, as where it came
# from, so the next check still asks the clone, and a deleted updater's copy is simply made again. In its own copy it
# runs none of the user's git hooks and keeps no branches: it builds a commit, and tells the build the branch's name.
# On any failure the installed app is left as it was, and the log says why. It needs nothing on PATH beyond /usr/bin,
# /bin, /usr/sbin and /sbin.
set -uo pipefail

# The whole script is one function, read in full before anything runs: bash reads a script as it goes, and a checkout
# can rewrite the file it is reading when this is run by hand from the updater's copy.
main() {
  export PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
  export GIT_TERMINAL_PROMPT=0
  local log="${NICHE_UPDATE_LOG:-$HOME/Library/Caches/Niche/update.log}"
  local status="${NICHE_UPDATE_STATUS:-$(dirname "$log")/update.status}"
  local install_dir="${NICHE_INSTALL_DIR:-$HOME/Applications}"
  local source="${NICHE_SOURCE_DIR:-$HOME/Library/Caches/Niche/source}"
  local plist="$install_dir/Niche.app/Contents/Info.plist"
  # The commit whose branch last clashed with main: kept apart from the status, which every later update overwrites.
  local clashed="$status.clashed"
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
    # Uncommitted changes are in the installed copy and nowhere the updater can see: the new copy would not have
    # them. The app offers no Update for such a copy, so this is a hand run, and is told here rather than in the log.
    if [ "$(plutil -extract NicheBuildDirty raw -o - "$plist" 2>/dev/null)" = "true" ] && [ "${NICHE_FORCE:-}" != "1" ]; then
      echo "The installed Niche was built with uncommitted changes, which an update would replace." >&2
      echo "Build it again from your copy of the code, or run this with NICHE_FORCE=1 to update it anyway." >&2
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
  # Stops with a reason for the log. The status is "failed" unless another word is given.
  fail() {
    echo "==> Update failed: $1"
    if [ "$touched" = "0" ]; then
      echo "The installed Niche was not changed."
    elif [ "${NICHE_RELAUNCH:-1}" != "0" ]; then
      open "$install_dir/Niche.app" 2>/dev/null || true
    fi
    echo "${2:-failed}" > "$status"
    exit 1
  }

  echo "==> Updating Niche, $(date '+%Y-%m-%d %H:%M:%S')"
  [ -n "${NICHE_GIT_DIR:-}" ] || fail "NICHE_GIT_DIR does not say where the copy of the code Niche was built from is."
  # The clone as a person knows it: the folder its .git is in.
  local clone="$NICHE_GIT_DIR"
  [ "$(basename "$clone")" != ".git" ] || clone="$(dirname "$clone")"
  [ -d "$NICHE_GIT_DIR" ] && git --git-dir="$NICHE_GIT_DIR" rev-parse --git-dir > /dev/null 2>&1 \
    || fail "The copy of the code Niche was built from is no longer at $clone; build Niche again from your clone."
  git --git-dir="$NICHE_GIT_DIR" config --get remote.origin.url > /dev/null 2>&1 \
    || fail "The copy of the code Niche was built from, at $clone, has no origin; build Niche again from a clone that has one."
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

  # Git in the updater's copy. The user's own hooks (core.hooksPath) are for their work, not for this copy.
  sgit() { git -C "$source" -c core.hooksPath=/dev/null "$@"; }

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

  # SSH must not wait for a passphrase nobody is there to type. A person who chose their own ssh command (a key, an
  # agent) keeps it whole: batch mode is asked for only where nothing else is.
  local batch=()
  if [ -z "${GIT_SSH_COMMAND:-}" ] && [ -z "${GIT_SSH:-}" ] \
    && ! git --git-dir="$git_dir" config --get core.sshCommand > /dev/null 2>&1; then
    batch=(-c "core.sshCommand=ssh -o BatchMode=yes")
  fi

  # The one thing done to the clone, and it is the user's, perhaps in use right now: only origin/main moves. Their
  # FETCH_HEAD is not overwritten, their hooks are not run and no gc or maintenance is started behind their back. When
  # their own git holds origin/main at this moment the fetch fails, and the update with it; nothing is tried twice.
  echo "==> Fetching main"
  git --git-dir="$git_dir" ${batch[@]+"${batch[@]}"} -c gc.auto=0 -c maintenance.auto=false -c core.hooksPath=/dev/null \
    fetch --quiet --no-tags --no-recurse-submodules --no-write-fetch-head origin \
    "+refs/heads/main:refs/remotes/origin/main" || fail "Fetching main did not succeed."
  local main_commit
  main_commit="$(git --git-dir="$git_dir" rev-parse --verify --quiet "refs/remotes/origin/main^{commit}")" \
    || fail "Main could not be read."

  # What the installed copy was built from. A commit main does not have is a branch, which the update keeps.
  local built="${NICHE_BUILD_COMMIT:-$(plutil -extract NicheBuildCommit raw -o - "$plist" 2>/dev/null || true)}"
  [[ "$built" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]] || built=""
  local branch="${NICHE_BUILD_BRANCH-$(plutil -extract NicheBuildBranch raw -o - "$plist" 2>/dev/null || true)}"
  git check-ref-format --branch "$branch" > /dev/null 2>&1 || branch=""
  local combine=0
  if [ -n "$built" ]; then
    git --git-dir="$git_dir" cat-file -e "$built^{commit}" 2>/dev/null \
      || fail "The commit this copy was built from ($built) is no longer in your clone; build it again."
    git --git-dir="$git_dir" merge-base --is-ancestor "$built" "$main_commit"
    case $? in
      0) ;;
      1) combine=1 ;;
      *) fail "Whether main has the commit this copy was built from could not be worked out." ;;
    esac
  fi

  if [ ! -d "$source/.git" ]; then
    [ -z "$(ls -A "$source")" ] || fail "$source is not empty and is not the updater's copy of the code."
    echo "==> Making the updater's copy of the code in $source (the first update builds everything, so it takes a while)"
    # No template: the hooks a template folder (init.templateDir) holds are not copied in.
    git -c core.hooksPath=/dev/null clone --quiet --no-checkout --template= "$git_dir" "$source" \
      || fail "The updater's copy of the code could not be made."
    sgit config niche.updater true
  fi
  [ "$(sgit config --get niche.updater)" = "true" ] \
    || fail "$source is a copy of the code the updater did not make; it is left alone."
  # The build's own git calls run no hooks of the user's either.
  sgit config core.hooksPath /dev/null
  sgit fetch --quiet --no-tags --no-recurse-submodules "$git_dir" \
    "+refs/remotes/origin/main:refs/remotes/origin/main" || fail "The updater's copy of the code could not take main."
  # Whatever an earlier update left half done, a merge that was stopped included, is put back first. An update that
  # was killed can leave git's own lock behind, which would stop every later one; this update holds the updater's
  # lock, so no git of the updater's is running and the lock is nobody's.
  rm -f "$source/.git/index.lock"
  sgit reset --quiet --hard || fail "The updater's copy of the code could not be put back as it was."
  # Always a commit and never a branch: the updater's copy keeps no branches of its own, so none can be in the way of
  # one named differently later (fix, then fix/notch). The build is told the branch's name instead. Ignored files (the
  # build folders) are kept, so later builds are quick.
  if [ "$combine" = "0" ]; then
    sgit checkout --quiet --force --detach refs/remotes/origin/main || fail "Main could not be checked out."
    sgit clean -ffdq || fail "Main could not be checked out cleanly."
    unset NICHE_BUILD_COMMIT NICHE_BUILD_MAIN
    export NICHE_BUILD_BRANCH=main
  else
    # Always the commit the installed copy was built from, never an earlier update's merge: every update starts from
    # what the clone knows, so a deleted copy of the code is simply made again.
    echo "==> Adding main to the branch this copy was built from${branch:+ ($branch)}"
    # Asked for by its hash, which only protocol 2 answers for a commit no branch points at any more.
    sgit -c protocol.version=2 fetch --quiet --no-tags --no-recurse-submodules "$git_dir" "$built" \
      || fail "The updater's copy of the code could not take the commit this copy was built from."
    sgit checkout --quiet --force --detach "$built" || fail "The commit this copy was built from could not be checked out."
    sgit clean -ffdq || fail "The commit this copy was built from could not be checked out cleanly."
    # Who made the merge is the updater; the user's own git settings (signing, and asking that what is merged be
    # signed) are not asked.
    if ! sgit -c user.name="Niche updater" -c user.email="updater@niche.invalid" \
      -c commit.gpgsign=false -c merge.verifySignatures=false \
      merge --quiet --no-edit --no-ff -m "Add main to ${branch:-the build}" "$main_commit"; then
      # Only files left unmerged mean the two changed the same lines; a merge can fail for other reasons.
      local unmerged
      unmerged="$(sgit diff --name-only --diff-filter=U 2>/dev/null)"
      sgit merge --abort 2>/dev/null || sgit reset --quiet --hard 2>/dev/null || true
      [ -n "$unmerged" ] || fail "Main could not be added to your branch."
      echo "Changed on both sides:"
      echo "$unmerged" | sed 's/^/  /'
      echo "$built" > "$clashed"
      fail "Your branch and main change the same lines; merge main into your branch in your clone, then build again." clashed
    fi
    rm -f "$clashed"
    export NICHE_BUILD_COMMIT="$built" NICHE_BUILD_MAIN="$main_commit" NICHE_BUILD_BRANCH="$branch"
  fi
  # Branches an earlier updater made here, or the clone's when the copy was made: nothing reads them.
  sgit for-each-ref --format='delete %(refname)' refs/heads | sgit update-ref --stdin \
    || fail "The updater's copy of the code could not be tidied."
  echo "Now at $(sgit log -1 --format='%h %s')"

  mkdir -p "$install_dir"
  [ "$(cd "$install_dir" && pwd -P)" != "$source/build" ] || fail "Niche is installed in the updater's build folder."

  # Signed as the installed copy is. The app is started from Finder or at login, so it never has the shell's
  # NICHE_SIGN_IDENTITY: the installed copy's own signature says which certificate to use, by its SHA-1. A name would
  # not do: two certificates can share one, and one made again under the old name is not the one macOS remembers.
  if [ -d "$install_dir/Niche.app" ]; then
    local identity
    identity="$("$source/scripts/sign-identity.sh" leaf "$install_dir/Niche.app")" \
      || fail "Which certificate the installed copy is signed with could not be read."
    if [ -n "$identity" ]; then
      echo "Signing with the certificate the installed copy is signed with (SHA-1 $identity)"
      export NICHE_SIGN_IDENTITY="$identity" NICHE_SIGN_REQUIRED=1
    else
      echo "The installed copy is signed ad-hoc, with no certificate to keep: after this update macOS will ask for"
      echo "Niche's permissions again. With 'Niche Local Signing' in the keychain this update is signed with it, and"
      echo "later ones keep it; without it, each update is signed ad-hoc and macOS asks again every time."
    fi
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
