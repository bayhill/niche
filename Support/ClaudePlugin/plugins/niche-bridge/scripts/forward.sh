#!/bin/bash
# Niche bridge: hands one Claude Code hook event (JSON on stdin) to the Niche app.
#
# Privacy: only the fields Niche reads are written to disk, each cut to 200 characters:
#   every event:                                  session_id, hook_event_name, cwd, session_title, agent_id
#   PermissionRequest, PostToolUse(Failure):      tool_name
#   Notification:                                 notification_type, message
#   SessionStart: source    SessionEnd: reason    StopFailure: error
#   Stop, SubagentStop:                           background_tasks still in flight, each entry cut to its id, type
#                                                 and status (at most 20; never its description, command or prompt),
#                                                 and for shell and monitor tasks a `kind` (build, tests or ci)
#                                                 read from the command in memory; the command is never written
# Prompts, tool input and tool output are never written (a failed tool call's `error` can hold its output, so `error`
# is kept for StopFailure alone). The JSON is read with /usr/bin/plutil (ships with macOS), held in memory, and the
# reduced event is built as a property list and converted to JSON by plutil, so escaping is always valid.
#
# The event's time is when this script started, kept as the spool file's modification time: a Stop with many tasks
# takes a while to write, and must not land after an event that happened later.
#
# Prints nothing, always exits 0, never interprets stdin as code. Does nothing unless Niche's spool folder exists
# (Niche running with alerts on), and nothing when the folder already holds more than 50 events (not drained).
exec >/dev/null 2>&1
export LC_ALL=en_US.UTF-8
spool="$HOME/Library/Application Support/Niche/claude-events"
plutil=/usr/bin/plutil
if [ ! -d "$spool" ] || [ ! -x "$plutil" ]; then
  cat >/dev/null
  exit 0
fi
shopt -s nullglob
pending=("$spool"/*.json)
if [ "${#pending[@]}" -gt 50 ]; then
  cat >/dev/null
  exit 0
fi

umask 077
# The event's time, taken now: the finished file gets this one's modification time.
stamp="$(mktemp "$spool/.event.XXXXXX")" || { cat >/dev/null; exit 0; }
trap 'rm -f "$stamp"' EXIT
input="$(cat)"
field() { printf '%s' "$input" | "$plutil" -extract "$1" raw -o - - 2>/dev/null; }

session="$(field session_id)"
event="$(field hook_event_name)"
[ -n "$session" ] && [ -n "$event" ] || exit 0

tmp="$(mktemp "$spool/.event.XXXXXX")" || exit 0
"$plutil" -create xml1 "$tmp" || { rm -f "$tmp"; exit 0; }
keys="session_id hook_event_name cwd session_title"
tasks=
case "$event" in
  PermissionRequest | PostToolUse | PostToolUseFailure) keys="$keys tool_name" ;;
  Notification) keys="$keys notification_type message" ;;
  SessionStart) keys="$keys source" ;;
  SessionEnd) keys="$keys reason" ;;
  StopFailure) keys="$keys error" ;;
  Stop | SubagentStop) tasks=yes ;;
esac
keys="$keys agent_id"
for key in $keys; do
  value="$(field "$key")"
  [ -n "$value" ] || continue
  value="${value:0:200}"
  "$plutil" -insert "$key" -string "$value" "$tmp" || { rm -f "$tmp"; exit 0; }
done
# What a shell or monitor task runs, as one word: build, tests or ci; nothing when it is none of those. Matches the
# program and its subcommand as whole words (a program may follow a path, `&&`, `;` or `|`), so an argument that
# merely contains "build" does not count. Tests are checked before builds, as `xcodebuild test` is both. `make` is a
# build only bare, with flags, or with a build-like target (`make clean` or `make lint` is not), and only in lower
# case, so a description such as "Make sure the server is up" is none; a task Gradle is told to skip (`-x test`)
# does not count.
kind_of() {
  local s="$1" b='(^|[[:space:];&|(/])' e='([[:space:];&|)]|$)' js='(npm|pnpm|yarn|bun)[[:space:]]+(run[[:space:]]+)?'
  local gradle='(gradlew|gradle)[[:space:]]+([^;&|]*[[:space:]])?([^[:space:];&|]*:)?'
  local skip='(^|[[:space:]])(-x|--exclude-task)[[:space:]]+[^[:space:];&|]+'
  while [[ $s =~ $skip ]]; do s="${s/"${BASH_REMATCH[0]}"/ }"; done
  local make="${b}make([[:space:]]+-[^[:space:];&|]+)*([[:space:]]+(all|build|release|debug|dist|install|archive|app))?[[:space:]]*([;&|)]|$)"
  local made= made_tests=
  if [[ $s =~ ${b}make[[:space:]]+(test|check)${e} ]]; then made_tests=yes; fi
  if [[ $s =~ $make ]]; then made=yes; fi
  shopt -s nocasematch
  local ci="${b}gh[[:space:]]+run[[:space:]]+watch${e}|${b}gh[[:space:]]+pr[[:space:]]+checks[[:space:]][^;&|]*--watch${e}"
  local tests="${b}swift[[:space:]]+test${e}|${b}${js}test${e}|${b}(pytest|py\.test|jest|vitest)${e}"
  tests="$tests|${b}python3?[[:space:]]+-m[[:space:]]+pytest${e}|${b}cargo[[:space:]]+(test|nextest)${e}|${b}go[[:space:]]+test${e}"
  tests="$tests|${b}xcodebuild[[:space:]]([^;&|]*[[:space:]])?test(-without-building)?${e}|${b}${gradle}(test|check)${e}"
  local build="${b}swift[[:space:]]+build${e}|${b}xcodebuild${e}|${b}[[:alnum:]_.-]*bundle\.sh${e}|${b}${js}build${e}"
  build="$build|${b}${gradle}(assemble[[:alnum:]]*|build|bundle[[:alnum:]]*)${e}|${b}(cargo|go|dotnet)[[:space:]]+build${e}"
  build="$build|${b}docker[[:space:]]+(compose[[:space:]]+)?build${e}|${b}(bazel|bazelisk)[[:space:]]+build${e}"
  if [[ $s =~ $ci ]]; then echo ci
  elif [[ $s =~ $tests ]] || [ -n "$made_tests" ]; then echo tests
  elif [[ $s =~ $build ]] || [ -n "$made" ]; then echo build
  fi
  shopt -u nocasematch
}

# Background work still in flight when the turn ended. Older Claude Code sends no `background_tasks`: then the key is
# left out, which Niche reads as "nothing known", unlike an empty list ("nothing in flight").
if [ -n "$tasks" ] && [ "$(printf '%s' "$input" | "$plutil" -type background_tasks - 2>/dev/null)" = array ]; then
  count="$(field background_tasks)"
  case "$count" in '' | *[!0-9]*) count=0 ;; esac
  [ "$count" -gt 50 ] && count=50
  "$plutil" -insert background_tasks -array "$tmp" || { rm -f "$tmp"; exit 0; }
  # Ended tasks are left out here, before anything is written for them (the same statuses as
  # BackgroundTask.endedStatuses in the app). Each field is read once.
  ended=" completed complete done finished succeeded success failed failure error errored killed stopped cancelled canceled terminated exited timed_out timeout "
  i=0
  n=0
  while [ "$i" -lt "$count" ] && [ "$n" -lt 20 ]; do
    status="$(field "background_tasks.$i.status")"
    status="${status:0:200}"
    lower="$(printf '%s' "$status" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    if [ -n "$lower" ] && [[ "$ended" == *" $lower "* ]]; then
      i=$((i + 1))
      continue
    fi
    id="$(field "background_tasks.$i.id")"
    type="$(field "background_tasks.$i.type")"
    "$plutil" -insert "background_tasks.$n" -dictionary "$tmp" || { rm -f "$tmp"; exit 0; }
    for key in id type status; do
      value="${!key}"
      [ -n "$value" ] || continue
      value="${value:0:200}"
      "$plutil" -insert "background_tasks.$n.$key" -string "$value" "$tmp" || { rm -f "$tmp"; exit 0; }
    done
    case "$type" in
      shell | monitor)
        what="$(field "background_tasks.$i.command")"
        [ -n "$what" ] || what="$(field "background_tasks.$i.description")"
        kind="$(kind_of "$what")"
        if [ -n "$kind" ]; then
          "$plutil" -insert "background_tasks.$n.kind" -string "$kind" "$tmp" || { rm -f "$tmp"; exit 0; }
        fi
        ;;
    esac
    i=$((i + 1))
    n=$((n + 1))
  done
fi
"$plutil" -convert json "$tmp" || { rm -f "$tmp"; exit 0; }
touch -r "$stamp" "$tmp"
mv -f "$tmp" "$spool/$(date +%s)-$$-$RANDOM$RANDOM.json" || rm -f "$tmp"
exit 0
