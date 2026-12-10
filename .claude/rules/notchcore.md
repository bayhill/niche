---
paths:
  - "Sources/NotchCore/**"
---

# NotchCore

`Sources/NotchCore` is the contract every module implements and the design kit every view is built from. Every target
depends on it, so a change there is a change to all of them: make it deliberately, in its own commit, and say why in
the pull request.

- `NotchModule.swift`, `LiveActivity.swift`, `Drop.swift`, `Services.swift`: what a module is and how it reaches the
  rest of the app. Modules never import each other. When two need to talk, add a service protocol to `Services.swift`
  and let `Sources/NicheApp` connect them.
- `ModuleID.swift`: one `static let` per module. The raw value is also the settings namespace and log category, so it
  never changes once shipped. `CoreSettings.optInModules` in `Settings.swift` lists the modules that start turned off.
- `Settings.swift`, `HomeGrid.swift`: `SettingsStore`, `SettingsKey`, and how Home is laid out, `HomeFit` included.
- `Permissions.swift`: `PermissionRequirement`, which a module lists in `requirements` for each permission it needs.
- `ClaudePluginInstaller.swift`: installs, refreshes and removes a Claude Code plugin Niche ships (the bridge plugin
  and build-watch), after a backup of Claude Code's settings.
- `Design/`: `Tokens`, `Motion`, `PanelLayout` and the components rule 2 of `CONTRIBUTING.md` lists. When a
  module needs a look the kit does not have, add it to `Design/`, built on Apple's own control where one fits, and use it from
  the module. A module never styles a control itself.
- `DebugOptions.swift`: the launch flags (`--fixtures`, `--force-state`, `--page`, …) that `scripts/run.sh` and
  `NotchPlayground` pass through.

Everything in `Sources/NotchCore` is used by tests through `Sources/NotchCoreTesting` (`TestEnvironment`, `FakeModule`, `ViewSnapshot`).
When a protocol changes, update its fake there too.
