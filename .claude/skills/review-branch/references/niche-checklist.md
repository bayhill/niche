# What the session checks itself in a Niche change

Shared by `review-branch` and `review-pr`, for anyone who works on Niche. The rules live in `CONTRIBUTING.md` and
`CLAUDE.md`; where this file and they differ, they win. What is here is what those rules miss in practice: things
reviews of this repo have caught (the pull request each came from is in brackets), and how to check each.

- Section 1 is cheap and static: every review does it.
- Section 2 is for a change to documents or guidance.
- Section 3 is about the pull request as a whole: `review-pr` always; `review-branch` only for "one change" and
  the overlap with other open pull requests.

Reading the code itself is in `lens-code.md` and `lens-plugin.md`, beside this file. Open those only if you are the
one reading the code (the skill says when); a reviewer agent reads its own.

Three places are named below:

- **Head**: the change as reviewed. The working tree for `review-branch`, the pull request's head commit for
  `review-pr`.
- **Merge base**: where the change left the branch it builds on. The diff is taken from here.
- **Base tip**: that branch as it is now (`origin/<base>`). This is what the change will land on, so facts and
  packaging are checked here. A branch cut a while ago can be right at its merge base and wrong at the base tip.
  For a stacked branch, check `origin/main` as well: that is where it ends up.

Where a tree is on disk (the working tree, a worktree of a pull request), read, search and list it with the file
tools (Read, Grep, Glob). Only for a commit that is not on disk: `git show <sha>:<path>` to read,
`git grep -n <pattern> <sha> -- <folder>` to search, `git ls-tree -r --name-only <sha> -- <folder>` to list. To see head and base tip as one tree without touching anything:
`git merge-tree --write-tree origin/<base> <head sha>` prints a tree to read the same way. In zsh write
`"${VAR}:path"`, with the braces: `$VAR:path` is read as a modifier, quoted or not, and fails or silently names
another file. `git grep -E` on macOS has no `\b` or `\s`: search for plain names.

## 1. Mechanical checks (always)

Start from the list of changed files (`--name-status`), untracked ones included.

1. **A non-Swift file inside a target's folder.** Any added file under `Sources/<Target>/` or `Tests/<Target>/`
   that is not `.swift` (a `.md`, a `.json`, a script) makes SwiftPM warn on a clean build: "found 1 file(s) which
   are unhandled". CI's `-Xswiftc -warnings-as-errors` covers compiler warnings only, so CI stays green while the
   zero-warnings rule is broken. The check is static: the file is fine only if that target has it in `exclude:` in
   `Package.swift`, at head and at the base tip. Otherwise the fix is an `exclude:` or moving the file out. To quote
   the warning, a throwaway package in the scratchpad reproduces it in seconds; no build of Niche is needed. (#33)
2. **A new or renamed file under `Tools/build-watch`.** `scripts/bundle.sh` copies the whole folder into the app and
   then removes a short list of paths (the `rm -rf` line under its BuildWatchPlugin block; read it at head, and at
   the base tip if the head was cut before that block existed; do not trust a list written elsewhere). Some of those
   paths are generated and not in git. Everything else ships to users and feeds the hash in the plugin's version. A file
   that is for developers only (notes, fixtures) belongs on that `rm -rf` line. A `CLAUDE.md` never goes in that
   folder at all: its guidance belongs in `.claude/rules/build-watch.md` ("Guidance for Claude Code" in `CLAUDE.md`).
   (#33)
3. **A new file the app reads at runtime** (`Resources/`, `Support/`, `Vendor/`). `bundle.sh` copies files by name:
   look for the `cp` line that takes this one. No SwiftPM `resources:` and no `Bundle.module` anywhere (rule 7).
4. **Pairs that change together** (the list in `CLAUDE.md`, "Things that change together", and two more that
   reviews have caught). For each side the change touches, open the other side and say whether it needed to change:
   - `Sources/PhonesModule/Contract.swift` and `Tools/build-watch`: a new field is optional, both sides and both
     sides' tests change, and the header comment of `Contract.swift` lists the addition. (#27, #35)
   - `Tools/build-watch`'s layout and `scripts/bundle.sh`.
   - `Support/ClaudePlugin` and `Sources/ClaudeAgentsModule`. A changed plugin needs a new version in its
     `plugins/niche-bridge/.claude-plugin/plugin.json`: Niche refreshes the installed folder at each start, but
     Claude Code before 2.1.339 keeps running its cached copy until the version differs
     (`ClaudePluginInstaller.prepare`). (#21)
   - `Sources/NotchCore/ClaudePluginInstaller.swift` and its tests for both plugins.
   - A protocol in `NotchCore` and its fake in `Sources/NotchCoreTesting`.
5. **README and the other documents still tell the truth.** Search them for every feature, button, setting, file,
   tool and permission the change adds, renames or removes: `README.md` (features, "What macOS asks for, and why",
   "How it is put together", "Privacy"), `Tools/build-watch/README.md`, `SECURITY.md` (the tools Niche starts),
   `CONTRIBUTING.md` (the kit list in rule 2, the Layout section), `THIRD_PARTY_NOTICES.md` for a new dependency
   (rule 10). A removed feature that the README still describes is the commonest miss. (#5, #6, #14, #15, #17, #21, #35)
6. **A permission.** `requirements:` on the module, the usage string in `Resources/Info.plist`, README's "What macOS
   asks for, and why"; and nothing in `start` that prompts unless `context.mayPrompt` (rule 4).
7. **Rule 8 in tests.** In the lines the change adds under `Tests/`, `Sources/NotchCoreTesting` and
   `Tools/build-watch/tests`, search for `NSPasteboard.general`, `NSHomeDirectory`, `homeDirectory`, `~/`, `.claude`,
   `Application Support`, `UserDefaults.standard`, `/tmp`. Roots and fakes come from `TestEnvironment`; anything real
   is a finding. `review-pr` runs no test of a pull request until this search is clean at its head.
8. **Rule 6 escapes.** Each added `@unchecked Sendable` or `nonisolated(unsafe)` has a one-line comment saying why
   it is safe.
9. **A new module or target.** `Package.swift`, `ModuleID`, `Sources/NicheApp`, README's table: follow the
   `add-module` skill's steps as a checklist. A module still depends on `NotchCore` only (plus `ImageEngine` or
   `GitHubSupport`), and never imports another module.
10. **Scripts.** A changed flag or behaviour is in the script's header comment. No test or check added by the change
    runs `bundle.sh`, `run.sh`, `install.sh`, `update.sh` or `smoke.sh` against the installed app.

## 2. Documents and guidance that state facts

`CLAUDE.md` files, skills, agents, READMEs, `CONTRIBUTING.md`, script headers, a pull request's own description.
Claude Code follows these literally, so a wrong fact becomes wrong behaviour. (#33)

- **Check every fact against the base tip** (not the merge base), one by one: each path exists
  (`git ls-tree --name-only origin/<base> -- <paths>` prints each one that does), each type, function, flag and key is found where the text says
  (`git grep -n <name> origin/<base> -- <folder>`), each command is the one CI or the tool's `--help` has (read it;
  a documents-only review builds nothing), each rule number is that rule, each "X does Y" matches the code. A fact
  that only the change itself makes true (a file it adds) is checked at head. Say in the review that you did, and
  against which commit.
- **For a stacked branch**, `origin/main` is a third place to check: `git log --oneline origin/<base>..origin/main`
  shows how far ahead it is, and a fact may hold on only one of the two.
- **Is it still true after the last merges?** `git log --oneline --merges <merge base>..origin/<base>` lists what
  landed since the branch was cut; a fact true at the merge base and false at the base tip is a finding.
- **Facts about Claude Code itself** (how a permission rule matches, what a setting does) cannot be checked in the
  repo. Check them in Claude Code's documentation, or report them as unverified.
- **Read each instruction literally.** What would Claude do that the author did not mean ("one-line message" drops
  the body; "never write under `~/.claude`" forbids its own memory)? What does a pattern match that it should not,
  and miss that it should (`.gitignore` globs: test in a throwaway repository in the scratchpad holding the head's `.gitignore`, with
  `git check-ignore -v --no-index` and `git add -n .`, since an allow-list can pass the first and fail the second; permission rules: the command text
  as written, `cd scripts && ./bundle.sh`)?
- **Where the file lands**: items 1 and 2 of section 1 apply to a `.md` too.
- **A step that only declares.** An instruction whose result does not build or run until a later step ("this
  creates the test target": not until both folders have a source file).

## 3. The pull request as a whole

- **One change.** A pull request that needs "and also" is two. List the separate changes and which files belong to
  each. (#26)
- **A stacked pull request** targets the branch it builds on and is reviewed against that branch. Say what must
  merge first, and what happens to this one when its base merges. (#7, #27)
- **Other open pull requests that change the same files**: `gh pr diff <m> --name-only` for the other open ones, the
  five newest at most. Say which overlap, where they will conflict, and which should go first. (#34, #35)
- **The reviewer.** The repo has two maintainers, `Mons-M` and `bayhill`. A maintainer's pull request is reviewed
  by the other; anyone else's by either. A pull request with no such person among its `reviewRequests` or reviews is worth a line to the developer, beside
  the draft, not in it.
- **The description** says what changed and why in bold-led bullets, lists what behaves differently for someone who
  changed nothing, matches the code as it now is, and says what was checked by hand at the real notch, or that
  nothing was. (#5, #15)
- **CI.** A red check is this change's or it is not: read why before deciding (`gh run view <run id>`, the id from
  the check's link; judge `gh pr checks` by its rows, not its exit status). A runner that never started and a known flaky
  wait are not the change's. (#20)
