# How the review is written

Reviews on this repo have one shape, whichever maintainer writes them. Keep to it, so a draft needs little editing.

## The shape

```markdown
<Thanks or verdict in one or two sentences: what holds up and what you checked it against, then the verdict
suggested, then whose call the points are.> Reviewed at `<short head sha>`.

**Worth doing**

1. **`path:line`, the problem in a few words.** What is wrong and what follows from it. The evidence: what you ran,
   counted or read, and where. Suggest: the smallest change that puts it right.
2. …

**Smaller**

3. **`path:line`, …** One or two sentences, with the fix.
4. **Small facts.**
   - `path`: a wrong path, name or number, and the right one.
   - …
```

## The rules of it

- **The opening line carries the verdict, and nothing else does.** Findings do not say "blocking". Typical openings:
  "Looks good, and everything it names checks out against `main`: paths, types, scripts and both CI commands.
  Approving. The points below are yours to take or leave." Or, when something must change: "Thanks, this is close.
  Two things before it goes in (1 and 2); the rest are yours to take or leave."
- **Say what was checked and found sound**, in that opening, in a clause: it tells the author what the review
  covered. No list of praise.
- **Two groups.** *Worth doing*: a wrong behaviour, a broken rule, something that will mislead the next reader or
  Claude, something users would notice. *Smaller*: nits, stale comments, small facts, things to be aware of. Leave
  out a group that is empty. With no findings at all, the opening line is the review.
- **Number straight through both groups** (Smaller continues where Worth doing stopped), so the author can answer
  "1, 3 and 5 are in".
- **Each finding stands alone**: where (`path:line`, at the head commit), what is wrong, the evidence, a fix. The
  evidence is specific and checkable: a count ("216 of 287 non-merge commits on `main` have a body"), the warning
  text and the Swift version it was reproduced with, the line in `bundle.sh` that does it, a command and what it
  printed, a failing test in a code block, a table of command / got / should be for the plugin.
- **Unverified is said in the finding**: "Not tested, but likely: …", "I haven't checked whether …". Never as fact.
- **The fix is a suggestion**, concrete enough to paste: the wording, the pattern, the one-line change. Offer a
  second way when there is one ("Either `exclude: [\"CLAUDE.md\"]` on the target, or move the text").
- **Several tiny points of one kind** go in one numbered finding as bullets ("Small facts"), not one number each.
- **A point that is not on a changed line**, or is about older code, says so ("This was already there before this
  pull request"). Evidence that sits on another branch names it ("`scripts/bundle.sh:116` on `main`").
- **A later round** opens with what is in ("Thanks, every point from the first round is in, and … still check out
  against `main`"), then only what is new, numbered from 1 again.
- **Notes on merging** (what goes first, a conflict with another open pull request, a base that must change) go in
  a short last paragraph, not among the findings.

## Voice

Plain, direct and kind, written to a colleague: "Worth adding…", "Maybe scope it to…", "would keep it out". Short
sentences. Code names in backticks. "I" for what the reviewer did; the developer signs it, so
write as them, to the author by first name if the opening thanks them. No headings beyond the two bold group names, no emoji, no summary of the diff, no closing paragraph.

## Before showing it

- Every `path:line` opened at the head commit, and it says what the finding says.
- Every number, command and quoted warning is one you produced in this session.
- Nothing the author already answered in an earlier round, unless the code changed under it.
- Short enough to read in one sitting: if Smaller runs past eight or so, fold the least of them into one bullet list.
