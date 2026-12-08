# Contributing to Niche

Niche is a SwiftPM-only macOS 26 app (Swift 6 language mode, no Xcode project). `scripts/bundle.sh` assembles,
signs and installs `Niche.app`; `scripts/run.sh [flags]` restarts it. Both act on the copy in `~/Applications`:
`bundle.sh` quits a running Niche and replaces the installed app (`INSTALL=0 scripts/bundle.sh` only builds
`build/Niche.app`).

## Changes and reports

Open an issue before a large change, so the direction can be agreed first. A pull request should stay inside one
module where it can, pass `swift build` and `swift test` with zero warnings, and say what was checked by hand at the
real notch. Report a security problem privately; see `SECURITY.md`.

Prose, comments and user-facing text use British spelling ("colour", "licence"). Identifiers follow Apple's APIs
where they wrap them (`Color`, `Tokens.Colors`).

A fork that is installed next to the original should change `CFBundleIdentifier` in `Resources/Info.plist` (the one
place it is defined), or the two copies share preferences and permissions.

## Layout

`Sources/NotchCore` is the contract and the design kit. `Sources/NotchUI` is the notch window, and keeps how Home is arranged. Each `Sources/*Module`
target is one feature and depends on `NotchCore` only (`ConvertModule` also on `ImageEngine`, and those that read
GitHub through gh also on `GitHubSupport`, the gh helpers they share); modules never import each other and talk
through the service protocols in `NotchCore`. `Sources/NicheApp` wires everything together. The README has the full table.

A change to one module should stay inside that module's target and its tests. If the contract in `NotchCore` is
wrong or missing something, change it there, deliberately, rather than working around it with a private copy.

## Rules

1. **Read `Sources/NotchCore` first.** It is the contract: `NotchModule`, `LiveActivity`, drop routing, services,
   `SettingsStore`, `AppDirectories`, and the design kit in `Sources/NotchCore/Design`.
2. **Design kit only.** Views are built from `GlassCard` (including `ambient:` for Now Playing), `GlassButton`,
   `GlassIconButton`, `GlassIconMenuButton`, `GlassMenuButton`, `RowButtonStyle` with `.rowBleed()`, `CardPressStyle`, `SectionHeader`,
   `ResultRow`, `CardRow`, `MenuRow`, `StatePrompt`, `EmptyState`, `ProgressRing`, `SpinnerRing`, `PositionBar`,
   `StatusDot`, `EqualizerBars`, `Swatch`, `AgeText`, `CountdownText`, `Text(...).notchStyle(_)`, `Format`,
   `Tokens`, `PanelLayout`, `HomeFit` and `Motion`. The kit wraps Apple's own controls wherever one fits (the glass
   button styles, the spinner, the progress bar, symbol effects), so module code never styles a control itself. No
   literal colours, fonts, corner radii, materials or animation curves in module code, and no private copy of a kit
   component.
   Text follows the content rules, written the way Apple writes for macOS:
   - Buttons and menu items in title case ("Turn On", "Open System Settings", "Remove from Home"); headers, titles,
     messages and captions in sentence case.
   - "You" where it reads naturally; never "we". No exclamation marks.
   - Each feature by its own name; a card on Home is a "widget". "Module" and "box" are code words and never appear
     in the UI.
   - "Turn on" and "Turn off", not switch, enable or show. "Allow" for permissions, "Remove" for taking away,
     "Copied" to confirm. "Open System Settings" opens macOS's, "Open Niche Settings" ours.
   - Every state before content is a `StatePrompt`: its title names the next action where there is one, else the
     state; one sentence of message; at most one button, never "Try Again". It is the whole widget or page, and lays
     itself out for the box. `EmptyState` is only for one empty part of a view that shows more (a section under its
     header, a line above rows): never a button, and it shrinks to leave the rest its room.
   Animate with `.motion(Motion.x, value:)`, `Motion.animate`, `.motionAppear(index)`; SF Symbol effects and
   `contentTransition(.numericText())` are encouraged. Keep it simple: few controls, generous spacing.
3. **A widget fills the room it is drawn in, and assumes no more.** `PanelLayout.roomSize(box:tabGrid:drawn:)`
   gives it. On Home that is its box: at least `PanelLayout.boxSize(for:)` the size it got, and wider where columns
   are empty, since Home fills its width and the columns in use share it; `\.homeBoxRoom` is the room as drawn. Rows
   stay as arranged, so a box never gets taller than its cells. On its own tab it is the page for the tab's grid
   (`\.tabGrid`): today's `PanelLayout.pageSize`, larger, like the panel, wherever Home grew past 3 × 2
   (`HomeGrid.tabGrid(forHome:)`), up to 4 × 3. Truncate text instead of growing.
   Home is a grid the user arranges, 3 × 2 unless columns or rows were added: a module declares its smallest sizes in
   `homeSizes` (`HomeSizes(minimum:)`; default: its own card's, or 3×2 for a page), and every span at least that
   large, up to the grid, is allowed. It reads the size it got in cells from `\.homeBoxSize` (`nil` on its own tab),
   never its placement, and picks its layout by that size's shape (`HomeFit`), not by the room: extra width shows
   more whole rows, cards or columns, never more kinds of thing. It returns `hasHomeContent` false to leave its cells
   empty while it has nothing to show. Lower a minimum only after its snapshot (`ViewSnapshot.writeSizes`, run with
   `NICHE_SNAPSHOTS=1`) looks right. A widget's own card takes the Home margins `GlassCard` gives it
   (`PanelLayout.cardInsets(for:)`); a tile among others passes its padding. Every module's smallest size is small
   (two cells or fewer), and it draws a page of its own at `nil`: every module that is switched on and has a
   panel has its tab, on Home or not, placed by `tabOrder` (a page's `order` unless it says), and double-clicking its
   Home box selects that tab. Only the switch in Settings takes a tab away.
4. **Module shape.** Each module is a `@MainActor @Observable public final class` conforming to `NotchModule`, with:
   - `public static func live() -> Self`-style factory that works inside the app bundle, and
   - `public static func sample() -> Self`-style factory showing built-in sample data and touching nothing on the system
     (used by `--fixtures`, the playground and screenshots), plus
   - an initializer taking its dependencies (clock, file roots, process runner, data source protocols) for tests.
   `start` logs `context.log.notice("started")` when ready. `start` must not trigger a system permission prompt unless
   `context.mayPrompt` is true, which it is when the module was just turned on in Settings. Settings keys are
   `SettingsKey("<moduleID>.<name>", default:)`.
5. **Hero element.** Put `.notchHero(id)` on the one element the module's live-activity glyph should morph into.
6. **Swift 6 concurrency, explicit.** No default actor isolation is configured: annotate UI and module types
   `@MainActor`; keep parsing, reducers and engines `nonisolated` and `Sendable`. No `@unchecked Sendable` or
   `nonisolated(unsafe)` without a one-line comment saying why it is safe. Zero warnings.
7. **No SwiftPM resources** (`resources:` in the manifest, `Bundle.module`). Files the app needs at runtime live in
   `Resources/`, `Support/` or `Vendor/` and are copied into the bundle by `scripts/bundle.sh`; load them via
   `Bundle.main` with an injectable override for tests.
8. **Never touch the user's real data in tests or while developing**: no writes outside the checkout and temporary
   directories, no writes to the general pasteboard, nothing under `~/.claude`, no changes to system settings,
   no installs (Homebrew, npm, pip). Use `TestEnvironment` from `NotchCoreTesting` for roots and fakes.
9. **Tests use Swift Testing** (`import Testing`). Put the logic in pure types so it is testable without a GUI.
   To look at a view, render it off-screen with `ViewSnapshot` from `NotchCoreTesting` and open the PNG, or run
   the app or `NotchPlayground` with `--fixtures --force-state …`. A test that writes a PNG for a person to look at,
   or puts a real window on screen, is `@Test(.enabled(if: ViewSnapshot.enabled))`, and runs only with
   `NICHE_SNAPSHOTS=1 swift test`: drawing holds the main actor, and on CI's machine, which has no GPU, long enough
   for the suite's wall-clock tests to run out of time. What such a test checks about sizes or layout goes in a plain
   test beside it, which always runs.
10. **Few dependencies.** Apple frameworks, plus what `Package.swift` already declares. A new package needs a reason
    that survives the question "could this be fifty lines of our own code?", and an entry in `THIRD_PARTY_NOTICES.md`.

## Commands

    swift build                      # everything
    swift test --filter <Target>Tests
    NICHE_SNAPSHOTS=1 swift test     # also the size sheets and real-window tests, written under $TMPDIR/niche-snapshots
    scripts/bundle.sh && scripts/run.sh --force-state expanded --fixtures
    scripts/smoke.sh                 # tests, bundle, a conversion and a capture of every state

`scripts/smoke.sh` needs an unlocked display and Screen Recording permission for the terminal, and leaves the app quit.
