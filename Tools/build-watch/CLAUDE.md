# build-watch

A Claude Code plugin, in TypeScript, run by Claude Code's plugin engine: not part of the Swift package, and not built by
`swift build`. `README.md` in this folder says what it does and what it changes on the Mac; keep it true.

- `hooks/register.tsx` is the whole plugin. `hooks/hooks.json` declares it. `types/` holds the engine's types.
- `tests/` runs with `claude plugin test Tools/build-watch` (from the repo root), using `claude-code/testing`. Every
  change to `register.tsx` comes with a test here. Samples are shaped like real tool output, with made-up names, ids
  and addresses.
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

The plugin keeps the last build's time per platform and a short history per kind of build in Claude Code's plugin
store. A guess that sorts a command into the wrong kind saves its time to the wrong history, and every later estimate
inherits the error. When you change how a command is classified, test commands that should *not* match as well as
those that should: quoted text, paths that contain a tool's name, and chained steps (`&&`, `;`, `|`).
