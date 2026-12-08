# Niche bridge

Installed by the Niche app when Claude alerts are turned on. Each hook writes a few short fields of the event to
`~/Library/Application Support/Niche/claude-events/`, where Niche reads and deletes them to show which sessions
need permission or input, wait on background work, or have just finished. These are the only fields written, each cut
to 200 characters:

| Event | Fields |
| --- | --- |
| every event | `session_id`, `hook_event_name`, `cwd` (the session's working folder), `session_title`, `agent_id` (only when the event comes from inside a subagent) |
| `PermissionRequest`, `PostToolUse`, `PostToolUseFailure` | `tool_name` |
| `Notification` | `notification_type`, `message` |
| `SessionStart` | `source` |
| `SessionEnd` | `reason` |
| `StopFailure` | `error` |
| `Stop`, `SubagentStop` | `background_tasks` still in flight (an ended status leaves an entry out), at most 20, each cut to its `id`, `type` (such as `subagent` or `shell`) and `status`, plus for `shell` and `monitor` tasks a `kind`: `build`, `tests` or `ci` |

`session_title` is the session's title when it has one, which can be a summary of the first prompt. `message` is
Claude Code's notification text, such as which tool needs permission or what input is wanted. Prompts, tool input,
tool output and the transcript are never written, nor what background work does (its description, command or
prompt) or `session_crons`, and `error` is kept only for `StopFailure` (the API error that ended a turn), because
for a failed tool call it can hold the command's output.

A background task's `kind` is worked out in memory from its command (or its description when there is no command):
the script matches the program and its subcommand as whole words, such as `swift build`, `xcodebuild`, `npm run
build` or a bare `make` for `build` (not `make clean` or `make lint`, and a task Gradle skips with `-x` is ignored), `swift test`, `pytest` or `cargo test` for `tests`, and `gh run watch` or `gh pr checks
--watch` for `ci`. Only that one word is written; the command and description are not.

The script prints nothing, never blocks a session, and does nothing while that folder is missing (Niche not running,
or alerts off) or already holds more than 50 unread events.
