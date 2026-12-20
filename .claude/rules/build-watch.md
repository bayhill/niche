---
paths:
  - "Tools/build-watch/**"
  - "Support/BuildWatchPlugin/**"
  - "Sources/PhonesModule/Contract.swift"
  - "Sources/PhonesModule/BuildWatchPlugin.swift"
---

# build-watch

`Tools/build-watch` is a Claude Code plugin, in TypeScript, run by Claude Code's plugin engine: not part of the Swift
package, and not built by `swift build`. `Tools/build-watch/README.md` says what it does and what it changes on the
Mac; keep it true. No `CLAUDE.md` goes in that folder: `scripts/bundle.sh` would ship it inside the app.

## How it reaches people

Niche ships the folder inside the app. `scripts/bundle.sh` copies `Support/BuildWatchPlugin` (the marketplace manifest)
to `Niche.app/Contents/Resources/BuildWatchPlugin`, copies `Tools/build-watch` to its `plugins/build-watch`, removes
`tests/`, `.gitignore` and `.claude-plugin/types` from that copy, and stamps a version of its own on each build (the
build number and a hash of the files that remain).
`Sources/PhonesModule/BuildWatchPlugin.swift` sets it up in Claude Code from Test devices' settings, through
`Sources/NotchCore/ClaudePluginInstaller.swift`, and refreshes that copy from the app at each start.

So a change to the plugin reaches people with their next Niche update. To try it before that, load the folder for one
session with `claude --plugin-dir Tools/build-watch`. Every other file in the folder ships, so a file the plugin does not
need at runtime either goes under `tests/` or gets its own line in `bundle.sh`'s `rm -rf`.

## Files and tests

- `Tools/build-watch/hooks/register.tsx` is the whole plugin. `hooks/hooks.json` beside it declares it. `types/` holds
  the engine's types.
- `Tools/build-watch/tests/` runs with `claude plugin test Tools/build-watch` (from the repo root), using `claude-code/testing`, and
  needs Claude Code 2.1.335 or later. CI does not run these, so run them yourself. Every change to `register.tsx` comes
  with a test here. Samples are shaped like real tool output, with made-up names, ids and addresses.
- The `ipconfig` stand-in is a shell script these tests cannot run: Niche's suite runs it
  (`swift test --filter StandInScriptTests`).

## The contract with Niche

The plugin and Niche's Test devices talk through files under `~/Library/Application Support/Niche/build-watch/`, in
the format `Sources/PhonesModule/Contract.swift` describes. Its header says which version it is frozen at and which
additions it has had.

- A change to that format changes `Contract.swift`, this plugin and both sides' tests in one pull request.
- Prefer an optional addition, which either side may ignore, to a new version. Note each addition in the header of
  `Contract.swift`.
- Requests from Niche become prompts in the plugin's own words. Never pass free text from a request into a prompt.

## Build estimates

The plugin keeps, in Claude Code's plugin store, a short history of builds per project, platform, kind and place (a
phone, or a Simulator or emulator), each with whether its target was built before (`historyKeyV3`); the older times
without places, read only where the new history has none (`historyKey`); and the last whole build's time per platform
as a new project's first guess (`lastBuildKey`). The kinds
are an assemble-only build, a build that also installs and opens the app (each in debug or release), and an install of
an app already built (`--binary-path`), which never feeds a whole build's guess. A guess that sorts a command into the
wrong kind saves its time to the wrong history, and every later estimate inherits the error. When stored times become
wrong, bump the version in the keys (`historyKeyV3`, currently v3, and `lastBuildKey`, currently v2, in `register.tsx`)
rather than trying to clean the old ones, and drop the read of the history before it (`historyKey`), or its times come
back.

When you change how a command is classified, test commands that should *not* match as well as those that should:
quoted text and heredocs, comments, paths that contain a tool's name, chained steps (`&&`, `;`, `|`), groups
(`( … ) &`), line continuations, and steps sent off with `&` or waited for with `wait`. Find a build's own step with
`buildStep`, never by searching the whole command.
