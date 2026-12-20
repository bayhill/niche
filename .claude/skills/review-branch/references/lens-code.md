# Reading Niche code for a review

For whoever reads the Swift: a reviewer agent, or the session itself when no reviewer runs. The rules are in
`CONTRIBUTING.md` and `CLAUDE.md`; this is what they miss in practice, taken from what reviews of this repo have
caught (the pull request each came from is in brackets).

## 1. Correctness

What the change does wrong, or stops doing. Read each changed file whole: the bug is usually where new code meets
old.

- **Every way out of a state.** For each state the change adds or alters (running, waiting, set up, signed in), how
  does it end when the thing it waits for never arrives: a build that hangs, a killed process, a lost session? A
  spinner that cannot be dismissed and a fast poll that never slows down are the same bug. (#7, #21, #35)
- **Success that is not.** An operation that reports done from "already exists" or an empty answer, while the state
  the view reads still says otherwise. (#31)
- **Failure paths that lose or wipe.** A failed or `null` answer treated as "nothing there", clearing a list; state
  cleared before the work that needed it has succeeded. (#15)
- **Announced twice, or never.** Anything diffed between rounds (pull requests, phones, sessions): an item that
  leaves and returns, a second reading of the same event, a state replaced by a new label. (#15, #28, #30)
- **Reading times.** The time compared is the one meant (committed or pushed, started or seen), and a reading taken
  every N seconds can miss a change shorter than N. (#27, #28)
- **Existing installs.** Stored settings, files and histories written by the last version still decode and still
  mean the same; a changed default is named in the description; data saved under a wrong rule is versioned away,
  not left to skew. A plugin or helper already installed really gets replaced. (#5, #6, #21, #32)
- **Lifecycle.** `stop()` cancels everything `start` began, in-flight work included; observers and watches are
  removed; a late answer after stop or a newer request is dropped. Turning a feature off leaves nothing behind
  (files, tokens). (#6, #7, #15, #16)
- **The same state looks the same everywhere it is drawn**: card, page, wing, row, live-activity glyph, sample data.
  A new look added to one view and not its siblings; columns that no longer line up. (#13, #35, #36)
- **Comments and doc comments.** A declaration inserted between a doc comment and the thing it documented leaves
  the comment on the wrong declaration: look above every added `func`, `let`, `enum`, `struct` and `@Test`. A
  comment or commit message that describes the behaviour before this change. (#6, #15, #16, #28, #31, #32, #36)
- **Left behind.** A value nothing reads now, a helper with one forwarding caller, a duplicate of something in
  `NotchCore`, `GitHubSupport` or `NotchCoreTesting`, a private copy of a kit component. (#5, #14, #15)
- **`NotchCore`'s public surface stays small.** Something only `NotchUI` or one module uses is not `public` there.
  A change to the contract is deliberate, in its own commit, with its reason in the description. (#5)

### What Niche starts and trusts

- Tools are started by absolute path with an argument list, never through a shell string; a value from outside
  (a device serial, an app id, a port, a branch name, text from GitHub or Metro) is checked before it is an
  argument. (#7, #15, #17)
- Text from outside never becomes an instruction: build output in a prompt is fenced as quoted data, and a request
  from Niche becomes a prompt in the plugin's own words. (#7)
- Responses from the network are read with a size limit; secrets go to one host, are kept out of logs, and are
  removed when the feature is turned off. (#7, #16)
- Background work never writes to the person's clone, `~/.claude` or settings unattended. (#17)

## 2. Concurrency and cost

Niche is always running, and its views redraw every second while a build timer or a pulsing dot is on screen.

- **The main actor.** File reads, Keychain calls, image decoding and anything that waits on a process or the
  network run off it. A file on the Desktop may be in iCloud and evicted. (#6, #16)
- **Apple's threading rules.** An API documented as main-thread only (`NSAppleScript`), or not thread-safe
  (`devname`), used where the code says otherwise. (#6)
- **Work per body evaluation.** A `CIContext`, formatter, `UTType` lookup, image or sorted copy made inside `body`
  or a computed property the body reads: cache it, as its neighbours do. (#6, #36)
- **One slow thing stalls the round.** Subprocesses awaited one after another with the long time-out, on the path
  everything else waits for. Ask together, with a short time-out, and remember a failure for a while. (#36)
- **Polling.** What it costs per round (subprocesses, requests) times how often, in every session at once; whether
  it stops when nothing needs it and steps back when the other side is already polling. (#7, #15, #21)
- **Races.** Two operations that edit the same files or settings (a refresh at launch and a button) take turns; a
  check and the write that depends on it have no `await` between them, or are guarded. (#7, #16, #31)
- **State shared by the process.** A `static` cache or global keyed by something reusable (a serial, an address) is
  shared by live, sample and every test's module, never cleared, and makes tests depend on their order. Keep it in
  the module's own state. (#36)
- **Memory.** Bytes kept after their owner dropped them (image data held by a history row). (#6)

## 3. Tests

- **The half that matters has a test.** A fix has a test that fails without it; so does the rule the change is
  about, and the case that must *not* change (a waiting run stays amber). (#13, #15, #26)
- **End to end, not by hand.** A test that sets the very field the code under test should have set covers nothing
  of the path. (#27)
- **A removed test** took coverage of something with it: say what, and whether another test still has it. (#26)
- **Rule 9.** Logic sits in pure types and has plain tests; anything that draws a PNG or opens a window is
  `@Test(.enabled(if: ViewSnapshot.enabled))`, and what it checks about sizes has a plain test beside it. Logic
  reachable only under `NICHE_SNAPSHOTS=1` is a gap. (#5)
- **Time.** Tests take a clock they move by hand; a wall-clock wait is a flake on CI's few cores. (#5, #20, #22)
- **A test that crashes instead of failing** (a private selector called without `responds(to:)`). (#5)
- **Shared helpers.** A test target's own `waitUntil` or `TestClock` hides the one in `NotchCoreTesting`. (#14)
- **Rule 8.** Nothing real is touched: no general pasteboard, nothing under the home folder, `~/.claude` or
  `Application Support`; roots and fakes come from `TestEnvironment`.


## 4. Words, beyond what `niche-ui-review` checks

- a sentence that breaks with a count ("2 sessions … It comes"); (#31)
- a message that names another feature's button, or sends the person to the wrong place; (#31)
- a line that shows with nothing after it when a value is missing ("Version "); (#5)
- text that grows a row past the line limits its neighbours keep; (#35)
- a form or section drawn empty where there used to be nothing. (#31)
