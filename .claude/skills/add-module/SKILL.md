---
name: add-module
description: Add a new feature module (a new widget and tab) to Niche. Use when asked to add a feature, widget, tab or module that doesn't belong in an existing Sources/*Module target.
---

# Add a feature module

A feature is one `Sources/<Name>Module` target that depends only on `NotchCore`. It may also depend on `ImageEngine` or
`GitHubSupport` if it needs them. Read `Sources/NotchCore/NotchModule.swift` and one existing module of similar shape
before writing anything: `ShelfModule` or `ColourModule` for a page, `CalendarModule` for one that asks macOS for a
permission.

Ask the user for these first unless they are already clear: the name as people see it, its SF Symbol, whether it is on
by default, and what it needs to read from the system or to ask permission for.

## Steps

1. **Package.swift**: add `("<Name>Module", [])` to `modules`, with any of its extra dependencies. This declares both
   `<Name>Module` and `<Name>ModuleTests`; `swift build` fails until `Sources/<Name>Module` and
   `Tests/<Name>ModuleTests` each hold at least one Swift file, so create both before building.
2. **Sources/NotchCore/ModuleID.swift**: add `public static let <id>: ModuleID = "<id>"`. The raw value is the
   settings namespace and log category, and never changes once shipped. If the module starts turned off, add it to
   `CoreSettings.optInModules` in `Sources/NotchCore/Settings.swift`.
3. **Sources/<Name>Module/<Name>Module.swift**: a `@MainActor @Observable public final class` conforming to
   `NotchModule`, with `id`, `title`, `symbol`, `placement`, and `homeSizes` (smallest size two cells or fewer). A new
   feature is a `.page(order:)`: Home's default slots (`.dashboard`) are taken, and the person puts a page on Home
   themselves. `order` places its tab among the others; see what is taken with `git grep -n 'page(order:'` and
   `pageOrder` (10–65 today), and pick a free number where the tab belongs. It needs three ways to make it:
   - `live()`, which works inside the app bundle.
   - `sample()`, with built-in sample data and nothing read from the system. Put the samples in
     `<Name>Samples.swift`.
   - An `init` that takes its dependencies (clock, roots, process runner, data source protocols) for tests.

   `start` logs `context.log.notice("started")`, and prompts for a permission only when `context.mayPrompt` is true.
   Settings keys are `SettingsKey("<id>.<name>", default:)`. Parsing and reducers go in `nonisolated`, `Sendable`
   types of their own, so they can be tested without a view.
4. **Permissions**: for each permission it asks macOS for, add a `PermissionRequirement` to the module's
   `requirements` (see `Sources/NotchCore/Permissions.swift`, and `CalendarModule` for an example), with a rationale in
   one sentence. `PermissionRequirement.Kind` is a closed list (`.calendar`, `.automation`, `.pasteboard`,
   `.claudeHooks`): if none fits, add a kind there first, which is a NotchCore change of its own. If macOS shows a prompt for it, add its usage string (`NS…UsageDescription`) to
   `Resources/Info.plist`, in the same voice as the others there. Ask only from `start` when `context.mayPrompt` is
   true.
5. **Views**: build them only from the design kit (rule 2 of `CONTRIBUTING.md`), with `.notchHero(id)` on the element
   the live-activity glyph morphs into. Each view has to lay itself out for the room it gets (rule 3).
6. **Sources/NicheApp/main.swift**: `import <Name>Module`, and add
   `debug.fixtures ? <Name>Module.sample() : <Name>Module.live()` to `modules`. If it talks to another module, connect
   them there through a `NotchCore` service protocol, never by importing it.
7. **Sources/NicheApp/SettingsWindow.swift**: add its one-line summary to `FeatureSummary.line(for:)`.
8. **Tests/<Name>ModuleTests**: write Swift Testing tests for the logic, and a `HomeSizesTests.swift` modelled on
   `Tests/ShelfModuleTests/HomeSizesTests.swift`. That file has a plain test that the smallest size is small, and a
   `ViewSnapshot.writeSizes` sheet behind `.enabled(if: ViewSnapshot.enabled)`.
9. **README.md**: add the feature to the list at the top and the tabs line under "Using it". Add every permission
   it asks for to "What macOS asks for, and why", and everything it reads or keeps to "Privacy". If it starts turned
   off (`optInModules`), its line in the feature list ends "Off until turned on in Settings.", as the others do.
10. **THIRD_PARTY_NOTICES.md**, only if it adds a package (which needs a reason; see rule 10).

## Check

    swift build -Xswiftc -warnings-as-errors
    swift test --filter <Name>ModuleTests
    NICHE_SNAPSHOTS=1 swift test --filter <Name>ModuleTests   # then open the PNG under $TMPDIR/niche-snapshots

Look at the sheet before lowering a minimum size. Ask the user before running `scripts/bundle.sh`, which replaces
their installed app.
