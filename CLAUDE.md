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
| The notch window, its states, Home's grid | `Sources/NotchUI` | `Tests/NotchUITests` |
| Wiring, Settings window, launch at login | `Sources/NicheApp` | |
| A fake, a test root, off-screen rendering | `Sources/NotchCoreTesting` | |
| A file the app reads at runtime | `Resources/`, `Support/` or `Vendor/`, copied in by `scripts/bundle.sh` | Never SwiftPM `resources:` |
| The build-watch plugin | `Tools/build-watch` (has its own `CLAUDE.md`) | `Sources/PhonesModule/Contract.swift` when the file format changes |
| The session-events plugin | `Support/ClaudePlugin` | `Sources/ClaudeAgentsModule` (`HookEvents`, `HookInstaller`) |
| A build, install or update step | `scripts/` | The script's header comment, which documents its flags |
| A new package dependency | `Package.swift`, only after rule 10 in `CONTRIBUTING.md` | `THIRD_PARTY_NOTICES.md` |
| Anything a user can see or allow | The code | `README.md` (features, permissions, privacy and the layout table) |

Things that change together, in one pull request:

- `Sources/PhonesModule/Contract.swift` and `Tools/build-watch`: the file format between Niche and the plugin.
- `Support/ClaudePlugin` and `Sources/ClaudeAgentsModule`: the hook events the bridge plugin forwards.
- A new module or path and the "How it is put together" table in `README.md`.
- What Niche reads, writes or asks permission for, and the "Privacy" and "What macOS asks for" sections of `README.md`.

## Commands

    swift build
    swift test --filter <Target>Tests                                      # one target while working
    swift test -Xswiftc -warnings-as-errors --skip '^UpdatesTests\.'       # what CI runs, then:
    swift test -Xswiftc -warnings-as-errors --filter '^UpdatesTests\.'
    NICHE_SNAPSHOTS=1 swift test --filter <Target>Tests                    # also writes PNGs to $TMPDIR/niche-snapshots
    claude plugin test Tools/build-watch                                   # the build-watch plugin's tests
    swift run NotchPlayground --force-state expanded                     # the notch window alone, with fake modules

To look at a module's view, render it with `ViewSnapshot` (see rule 9 in `CONTRIBUTING.md`). To look at the notch
window itself, use `NotchPlayground`. Neither touches the installed app.

## Ask before running

These replace or restart the app the person is using, and `smoke.sh` takes over the screen. Run them only when asked:

- `scripts/bundle.sh` quits Niche and replaces `~/Applications/Niche.app` (`INSTALL=0 scripts/bundle.sh` only builds
  `build/Niche.app`, which is safe).
- `scripts/run.sh`, `scripts/install.sh`, `scripts/update.sh`, `scripts/smoke.sh`.

Never write under `~/.claude`, `~/Library/Application Support/Niche` or the pasteboard while developing or testing
(rule 8 in `CONTRIBUTING.md`); tests get their roots from `TestEnvironment`.

## Before a pull request

1. Zero warnings and green tests with the CI commands above. Run `claude plugin test Tools/build-watch` too if the
   plugin changed.
2. User-facing text follows the content rules in `CONTRIBUTING.md` (title-case buttons, sentence-case text, British
   spelling, no "we", "widget" not "module"). The `niche-ui-review` agent checks a diff against them.
3. `README.md` still tells the truth about what changed.
4. The description says what was checked by hand at the real notch, or that nothing was.

Commits have a one-line message: a plain-English sentence in the imperative that says what changes for the person
using Niche ("Mark a pull request unread with a blue dot until you open it"), not the code ("Refactor PRStore"). Pull
requests use the same style of title, and a body that lists the changes in bold-led bullets with their reasons.
Branch from `main`; never commit to it directly.

## Personal settings

`.claude/settings.json` and this file are shared. Put your own permissions in `.claude/settings.local.json` and your
own notes in `CLAUDE.local.md`; both are ignored by git.
