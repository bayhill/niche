# Niche

A macOS 26 app that lives in the MacBook notch: a SwiftPM package (Swift 6, no Xcode project) of one target per
feature, plus a Claude Code plugin in TypeScript (`Tools/build-watch`). `README.md` says what each feature does for
the person using it; `CONTRIBUTING.md`, below, has the rules the code follows. Read both before a change of any size.

@CONTRIBUTING.md

## Where things go

| You are adding or changing | Put it in | Also touch |
|---|---|---|
| A feature's behaviour or view | `Sources/<Name>Module/` | `Tests/<Name>ModuleTests/` |
| A new feature | A new `Sources/<Name>Module` target (use the `add-module` skill) | `Package.swift`, `ModuleID`, `Sources/NicheApp`, README |
| Something two modules both need | `Sources/NotchCore` (a service protocol, a type, a kit component), never a module-to-module import | `Tests/NotchCoreTests` |
| A colour, font, spacing, motion or reusable control | `Sources/NotchCore/Design` (`Tokens`, `Motion`, a component) | Never a literal in module code |
| Finding and running `gh`, GitHub dates | `Sources/GitHubSupport` | |
| The notch window, its states, arranging Home | `Sources/NotchUI` | `Tests/NotchUITests` |
| Home's grid and how a widget fits it (`HomeGrid`, `HomeFit`, `PanelLayout`) | `Sources/NotchCore` | `Tests/NotchCoreTests` |
| Wiring, Settings window, launch at login | `Sources/NicheApp` | |
| A fake, a test root, off-screen rendering | `Sources/NotchCoreTesting` | |
| A file the app reads at runtime | `Resources/`, `Support/` or `Vendor/` | `scripts/bundle.sh`, which copies files by name, so a new one needs its own line; never SwiftPM `resources:` |
| The build-watch plugin | `Tools/build-watch` (its guide is `.claude/rules/build-watch.md`) | `Sources/PhonesModule/Contract.swift` when the file format changes |
| How Niche ships and sets up build-watch | `Sources/PhonesModule/BuildWatchPlugin.swift`; its marketplace manifest in `Support/BuildWatchPlugin` | `scripts/bundle.sh`, which copies the plugin in and stamps its version |
| The session-events (bridge) plugin | `Support/ClaudePlugin` | `Sources/ClaudeAgentsModule` (`HookEvents`, `BridgePlugin.swift`) |
| Installing a Claude Code plugin from Niche | `Sources/NotchCore/ClaudePluginInstaller.swift`, shared by both plugins | Its tests for both plugins: `Tests/ClaudeAgentsModuleTests/InstallerTests.swift` and `Tests/PhonesModuleTests/BuildWatchPluginTests.swift` |
| A permission a feature asks macOS for | `requirements: [PermissionRequirement]` on the module (as `CalendarModule` does) | Its usage string in `Resources/Info.plist`, and README's "What macOS asks for" |
| A build, install or update step | `scripts/` | The script's header comment, which documents its flags |
| A new package dependency | `Package.swift`, only after rule 10 in `CONTRIBUTING.md` | `THIRD_PARTY_NOTICES.md` |
| Anything a user can see or allow | The code | `README.md` (features, permissions, privacy and the layout table) |

Things that change together, in one pull request:

- `Sources/PhonesModule/Contract.swift` and `Tools/build-watch`: the file format between Niche and the plugin.
- `Tools/build-watch`'s layout and how `scripts/bundle.sh` packages it into `Niche.app/Contents/Resources/BuildWatchPlugin`.
- `Support/ClaudePlugin` and `Sources/ClaudeAgentsModule`: the hook events the bridge plugin forwards.
- A new module or path and the "How it is put together" table in `README.md`.
- What Niche reads, writes or asks permission for, and the "Privacy" and "What macOS asks for" sections of `README.md`.

The build-watch plugin people run is the copy inside Niche.app, which Niche refreshes in Claude Code at each start. A
change to `Tools/build-watch` therefore reaches people with their next Niche update, not before; to try it sooner, load
it with `claude --plugin-dir Tools/build-watch`.

## Commands

    swift build
    swift test --filter <Target>Tests                                      # one target while working
    swift test -Xswiftc -warnings-as-errors --skip '^UpdatesTests\.'       # what CI runs, then:
    swift test -Xswiftc -warnings-as-errors --filter '^UpdatesTests\.'
    NICHE_SNAPSHOTS=1 swift test --filter <Target>Tests                    # also writes PNGs to $TMPDIR/niche-snapshots
    claude plugin test Tools/build-watch                                   # the build-watch plugin's tests
    swift run NotchPlayground --force-state expanded --quit-after 30     # the notch window alone, with fake modules

To look at a module's view, render it with `ViewSnapshot` (see rule 9 in `CONTRIBUTING.md`). To look at the notch
window itself, use `NotchPlayground`; it runs until quit, so pass `--quit-after <seconds>` when nobody will close it.
Neither touches the installed app.

## Ask before running

These replace or restart the app the person is using, and `smoke.sh` takes over the screen. Run them only when asked:

- `scripts/bundle.sh` quits Niche and replaces `~/Applications/Niche.app` (`INSTALL=0 scripts/bundle.sh` only builds
  `build/Niche.app`, which is safe, though the shared permission rules still ask first).
- `scripts/run.sh`, `scripts/install.sh`, `scripts/update.sh`, `scripts/smoke.sh`.

Niche's code, its tests and the commands you run to check them never write under `~/.claude`,
`~/Library/Application Support/Niche` or the pasteboard (rule 8 in `CONTRIBUTING.md`); tests get their roots from
`TestEnvironment`. That is about the code under test: Claude Code's own files (its memory and settings) are not meant,
nor setting up a plugin when the person asks for it.

## Before a pull request

1. Zero warnings and green tests with the CI commands above. Run `claude plugin test Tools/build-watch` too if the
   plugin changed.
2. User-facing text follows the content rules in `CONTRIBUTING.md` (title-case buttons, sentence-case text, British
   spelling, no "we", "widget" not "module"). The `niche-ui-review` agent checks a diff against them.
3. `README.md` still tells the truth about what changed.
4. The description says what was checked by hand at the real notch, or that nothing was.

A commit's subject is one plain-English sentence in the imperative that says what changes for the person using Niche
("Mark a pull request unread with a blue dot until you open it"), not the code ("Refactor PRStore"). Below it, a body
says why, whenever that isn't obvious from the subject. Pull requests use the same style of title, and a body that
lists the changes in bold-led bullets with their reasons.

Branch from `main`, or from the branch of the pull request yours builds on (a stacked pull request, which then targets
that branch). Never commit to `main` directly.

## Guidance for Claude Code

This file is loaded in every session. Guidance for one part of the code goes in `.claude/rules/<name>.md`, with a
`paths:` list at the top, and loads when Claude reads or edits a matching file (`.claude/rules/notchcore.md`,
`.claude/rules/build-watch.md`). Never put a `CLAUDE.md` inside `Sources/`, `Tests/` or `Tools/`: SwiftPM warns about
any file in a target it does not know, and `scripts/bundle.sh` ships everything in `Tools/build-watch`. A task
someone repeats goes in `.claude/skills/`, a reviewer with its own brief in `.claude/agents/`.

## Personal settings

`CLAUDE.md`, `.claude/settings.json`, `.claude/rules/`, `.claude/skills/` and `.claude/agents/` are shared. Everything
else in a `.claude/` folder, at the root or below it, stays on your Mac (`.gitignore` lets only those through). Put your own permissions in
`.claude/settings.local.json` and your own notes in `CLAUDE.local.md`.

The permission rules in `.claude/settings.json` save prompts and catch the usual ways of running a script
(`scripts/…`, `./scripts/…`, a full path, `bash` or `sh`), but not every way (`cd scripts && ./bundle.sh`); they are
not a boundary. Whatever the rules say, the "Ask before running" list above still holds.
