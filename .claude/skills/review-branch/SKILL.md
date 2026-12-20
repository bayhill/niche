---
name: review-branch
description: "Review your own Niche branch before it becomes a pull request - everything on it since the branch it builds on, uncommitted and untracked work included - for real problems, each one verified, then offer to fix them. In the Niche repo, use this rather than the built-in code-review when asked to review my changes, review this branch, check it before a PR, do a pre-PR review, or review my own PR #n. For someone else's open pull request, use review-pr."
argument-hint: "[base branch] [--fix]"
---

# Review a branch before its pull request

Find what the reviewer would find, before they have to. The developer runs this on their own
branch; it reads, checks, reports, and only then offers to fix. It never commits or pushes unless asked, and never
opens the pull request.

In `${CLAUDE_SKILL_DIR}/references/`: `niche-checklist.md` (what the session checks itself), `lens-code.md` and
`lens-plugin.md` (how to read the code), `reviewers.md` (briefs for reviewer agents). Open each only at the step
that names it.

**Needs.** `gh`, signed in (`gh auth status`). Without it, say so; the review can go on against `origin/main`,
skipping every step that reads a pull request. `claude plugin test` needs Claude Code 2.1.335 or later
(`claude --version`): on an older one, list the plugin's tests under "Not run" rather than reporting failures.

**Words used below.** `origin` is the remote that points at `bayhill/niche`. In a fork, use that remote's name
(often `upstream`) wherever `origin` appears, and run `gh repo set-default bayhill/niche` once. The scratchpad is
the session's scratchpad directory; if the session has none, make one with `mktemp -d` and delete it at the end.

"Review my PR #n": if that pull request's branch is the one checked out, go on. If not, say that this skill reviews
the checked-out branch, and let the developer switch to it or ask for `review-pr` instead.

## 1. Find the base and the change

```bash
git fetch -q origin
git status --short -uall                                  # every untracked file by name; keep this output: step 6 compares with it
gh pr view --json number,baseRefName,author,reviewRequests   # this branch's pull request; "no pull requests found" is fine
gh pr list --state open --json number,headRefName,isCrossRepository
gh api user --jq .login                                   # who is running this; asks for permission
```

- If the fetch fails, try once more, then say so and ask before reviewing against a stale `origin`.
- **The base**, in this order: the one named in the arguments; this branch's pull request's `baseRefName`; the open
  pull request this branch is stacked on (its tip is an ancestor of `HEAD`:
  `git log --oneline HEAD..origin/<headRefName>` prints nothing; with several, the one with the fewest lines in
  `git log --oneline origin/<it>..HEAD`); else `origin/main`, never a local `main`. Leave out a pull request from
  a fork (`isCrossRepository`): its branch is not on `origin`, so the command fails, and a failure is not "prints
  nothing".
- **Before falling back to `origin/main`**, check the open pull requests' branches once more: if the merge base of
  `HEAD` with one of them is not on `origin/main` (`git log --oneline origin/main..<that merge base>` prints
  something), the branch shares unmerged commits with it. Say so and ask which base is meant.
- The merge base is `git merge-base HEAD origin/<base>`. Shell variables do not last between commands here: write
  its SHA out in full from now on (an empty `$BASE` turns `git show "$BASE":<path>` into the staged copy, silently).
- **The change** is `git diff <merge base>` (committed, staged and unstaged together) plus the untracked files (the `??` lines
  of the status above), which no diff shows and which count as added lines.
- Say base and size in one line ("Against `claude-code-setup` (#33): 4 files, 2 untracked"). An empty diff and no
  untracked files: say nothing changed, and stop. On `main` itself: review the uncommitted work and say it needs a
  branch. If `git log --oneline <merge base>..origin/<base>` prints anything, the base has moved: the checklist's "base
  tip" matters. For a stacked branch, look at `git log --oneline origin/<base>..origin/main` as well.

## 2. Is it one change?

One change per pull request. If the branch holds changes that could merge independently, neither needing the other,
the verdict is "split it first": name each change, its files and commits. Review all of it anyway. For overlap with
other open pull requests, see section 3 of the checklist.

## 3. The mechanical checks

Section 1 of `${CLAUDE_SKILL_DIR}/references/niche-checklist.md`, item by item, against the changed-file list; section 2 as well when
the change touches documents or guidance.

## 4. Run the checks, one at a time

This table is the review's test policy, on purpose: only what the change can have broken. CI runs the whole suite,
with warnings as errors, once the pull request is open; the review does not repeat it. For the review, this
table stands in for item 1 of "Before a pull request" in `CLAUDE.md`; say so under "Not run".

| The change touches | Run |
|---|---|
| `Sources/<Name>Module` or its tests | `swift test --filter <Name>ModuleTests`, per module |
| `GitHubSupport` | `BuildsModuleTests` and `PullRequestsModuleTests` |
| `ImageEngine` | `ImageEngineTests` and `ConvertModuleTests` |
| `NotchUI` | `NotchUITests`, then `swift build` |
| `NicheApp`, `NotchPlayground`, `webpify` | `swift build` |
| `NotchCore`, `NotchCoreTesting`, `Package.swift` | both CI commands from `CLAUDE.md`, the `--skip` one first |
| `Sources/Updates`, `scripts/install.sh`, `update.sh`, `sign-identity.sh` | `swift test --filter '^UpdatesTests\.'` |
| `Resources/` | `NotchCoreTests` (it reads `Resources/Info.plist`) |
| `Support/adapter-watchdog.pl` | `NowPlayingModuleTests` |
| `Support/ClaudePlugin` | `ClaudeAgentsModuleTests` |
| Code in `Tools/build-watch` | `claude plugin test Tools/build-watch` (CI never runs it); `swift test --filter StandInScriptTests` if the `ipconfig` stand-in changed |
| `scripts/bundle.sh`, `run.sh`, `smoke.sh`, `make-icon.*`, `Support/BuildWatchPlugin`, `Vendor/` | No test covers these (the updater's tests stub `bundle.sh`). Read the file, apply the checklist, and say it was not run. |
| Only documents, guidance or configuration | Nothing |

- Keep the output out of the way: `swift test --filter <X> > <scratchpad>/test.log 2>&1; echo "exit=$?"`, then
  `grep -E 'warning:|error:|failed|✘|Test run' <scratchpad>/test.log | tail -40`. Read the log only on a failure.
- Scoped runs do not use `-Xswiftc -warnings-as-errors`. A `warning:` line is a finding, but an incremental build
  may not print an old warning again: list "warnings as errors: left to CI" under "Not run".
- Never run `scripts/bundle.sh`, `run.sh`, `install.sh`, `update.sh` or `smoke.sh` for a review.
- A failure that also fails on the base is reported as not this branch's, and not fixed here.

## 5. Read it once

You wrote this code, or watched it written, so a reader who did not goes first. Count the changed lines of code
(not documents) and pick:

| The change | Who reads the files whole |
|---|---|
| Only documents, guidance or configuration, wherever they sit | You, by section 2 of the checklist. No reviewer. |
| Swift, up to about 400 changed lines, any number of modules | One `correctness` reviewer |
| Swift over about 400 lines, or in `NotchCore`, `NotchCoreTesting`, `NotchUI`, `NicheApp`, `Package.swift` | `correctness` and `rules-and-tests` |
| Only plugin code (`Tools/build-watch`, `Support/ClaudePlugin`) | One `plugin` reviewer |
| Plugin code and Swift | the Swift row, plus `plugin` |

Add-ons, only on these signs in the added lines:

- `cost`: a timer, a polling loop, a `Process` or other subprocess, file watching, or new work inside `body`.
- `niche-ui-review`: string literals a person will see, or view code, under `Sources/*Module` or `Sources/NotchUI`.
  Under about 30 such lines, check them against rule 2 yourself instead.

At most four; if it comes to five, drop `cost` and give `correctness` the whole lens file. Briefs are in
`${CLAUDE_SKILL_DIR}/references/reviewers.md`. When a reviewer runs, it is the one that reads the files whole: you read
`git diff -W <merge base>` (each change with its whole function) and wait for every report. With no reviewer, read
the diff the same way and a changed file whole only if it is under about 400 lines. Untracked files are read from
disk, by whoever reads.

## 6. Verify every finding

Yours and the reviewers' alike. This is checking claims, not reviewing again: open what is cited, run what is cited.

1. Open the cited `path:line`. If the code does not say that, drop the finding.
2. Is it this branch's? Compare with `git show <merge base>:<path>`. Older code goes under follow-ups.
3. Confirm the evidence the cheapest way that is proof: the lines themselves; the search, run again; the base tip
   for a stated fact; a throwaway test or probe that fails. Probe in the scratchpad where you can (a throwaway
   package settles a SwiftPM question). A probe inside the checkout is deleted afterwards, and
   `git status --short -uall` must then match step 1's output exactly.
4. What you could not confirm stays only if it matters, marked **unverified**, with what would settle it.

Merge findings that are one problem. Drop what the developer would be right to shrug at.

## 7. Report

```
Against <base> at <merge base, short>: <n> files, +<a> −<b> (untracked lines count as added). Ready for a pull request | Ready once 1 and 2 are fixed | Split it first: <the changes>.

**Worth doing**
1. **`path:line`, the problem in a few words.** What happens and when. Evidence: what you ran or read. Fix: the
   smallest change.

**Smaller**
3. …

Follow-ups, not for this branch: older code the change passes by.
Checks run: each command and its real result. Not run: what and why.
Checked and clear: one line. Dropped: reviewers' findings that did not hold, one line.
```

The first line carries the verdict and names the findings that stand in the way; the groups are the same two a
review of the pull request will use. Number straight through. No praise, no retelling the diff.

## 8. Offer to fix

Ask which findings to fix: all, some by number, or none. With `--fix`, fix everything under Worth doing without
asking, and ask about the rest. A split is never part of a fix: it is the developer's to make.

- Change only what each finding names. A fix to behaviour comes with a test that fails without it.
- Stop and ask before a fix that changes a decision: how something looks or reads, `NotchCore`'s contract, the file
  format in `Contract.swift`, a default.
- Run step 4's checks again for what the fixes touched. Do not commit unless asked.

## 9. When the developer moves on to the pull request

Do not open it. Remind them of what this repo's pull requests carry:

- The reviewer: for a maintainer (`Mons-M`, `bayhill`), the other maintainer; for anyone else, either of them. If
  the branch already has a pull request and step 1's `reviewRequests` lacks one, say so.
- A title that says what changes for the person using Niche; a body of bold-led bullets with reasons; what was
  checked by hand at the real notch, or that nothing was.
- For a stacked branch, the base branch as the target, and what must merge first.
- That the plugin's tests were run here, if the plugin changed.

## Gotchas

- An unverified finding stated as fact costs more trust than a missed one.
- Reviewers never build or test; this session runs every command, in turn.
- Facts about the repo come from the base tip and the working tree as they are now, never from an earlier session.
