import AppKit
import CalendarModule
import ClaudeAgentsModule
import BuildsModule
import ClipboardModule
import ColourModule
import ConvertModule
import DevServersModule
import NotchCore
import NotchUI
import NowPlayingModule
import PhonesModule
import PullRequestsModule
import ScreenshotsModule
import ShelfModule
import SwiftUI
import Updates

/// Composition root: builds the modules, wires the shared services, starts the notch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let debug = DebugOptions.fromProcess
    private let log = Log.logger("app")
    private let settings = SettingsStore()
    private let services = AppServices()
    private let directories = AppDirectories.live
    private var modules: [any NotchModule] = []
    private var running: Set<ModuleID> = []
    /// The first pass of `syncModules`, at launch, is done: a module started after it was just turned on in Settings.
    private var launched = false
    private var converter: (any ImageConverting)?
    private var shelf: (any ShelfAccepting)?
    private var playback: (any PlaybackControlling)?
    private var notch: NotchController?
    private var settingsWindow: SettingsWindowController?
    private var statusItem: NSStatusItem?
    /// "Check for Updates…" in the menu bar icon's menu, or "Update Niche…" while one click can update.
    private var updateItem: NSMenuItem?
    /// `nil` for a copy not bundled from a git checkout, and for debug runs.
    private var updater: Updater?

    /// True when launched with flags meant for screenshots and automated checks: no onboarding.
    private var isDebugRun: Bool { debug.forceState != nil || debug.demo || debug.fixtures }

    /// First-run setup (login item, welcome) only makes sense for the installed app, never for `swift run`.
    private var isInstalledApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Another, older instance of this app is running. Only the newer one steps aside, so two near-simultaneous
    /// launches cannot both quit, and a relaunch is not fooled by an instance that is still shutting down.
    private var olderInstanceIsRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = NSRunningApplication.current
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { other in
            guard other.processIdentifier != me.processIdentifier, !other.isTerminated else { return false }
            guard let theirs = other.launchDate, let mine = me.launchDate else { return false }
            return theirs < mine || (theirs == mine && other.processIdentifier < me.processIdentifier)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if olderInstanceIsRunning {
            log.notice("another instance is running; exiting")
            NSApp.terminate(nil)
            return
        }
        for dir in [directories.appSupport, directories.caches] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Before anything reads whether a module is on.
        CoreSettings.migrateTabSwitch(.clipboard, tabSwitch: ClipboardModule.enabledKey, in: settings)
        CoreSettings.migrateTabSwitch(.screenshots, tabSwitch: ScreenshotsModule.enabledKey, in: settings)

        let convert = debug.fixtures ? ConvertModule.sample() : ConvertModule.live()
        let shelf = debug.fixtures ? ShelfModule.sample() : ShelfModule.live()
        let nowPlaying = debug.fixtures ? NowPlayingModule.sample() : NowPlayingModule.live()
        let claude = debug.fixtures ? ClaudeAgentsModule.sample() : ClaudeAgentsModule.live()
        let phones = debug.fixtures ? PhonesModule.sample() : PhonesModule.live()
        modules = [
            convert,
            shelf,
            debug.fixtures ? ClipboardModule.sample() : ClipboardModule.live(),
            nowPlaying,
            debug.fixtures ? CalendarModule.sample() : CalendarModule.live(),
            claude,
            debug.fixtures ? ScreenshotsModule.sample() : ScreenshotsModule.live(),
            debug.fixtures ? ColourModule.sample() : ColourModule.live(),
            debug.fixtures ? DevServersModule.sample() : DevServersModule.live(),
            debug.fixtures ? BuildsModule.sample() : BuildsModule.live(),
            debug.fixtures ? PullRequestsModule.sample() : PullRequestsModule.live(),
            phones,
        ]
        // Phones names each app server after the Claude Code window it belongs to, as the Claude card shows it.
        phones.windowNames = { [weak claude] in
            Dictionary((claude?.sessions ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        }
        self.converter = convert
        self.shelf = shelf
        self.playback = nowPlaying

        let updater = isDebugRun || !isInstalledApp ? nil : Updater.live(settings: settings, directories: directories) { [weak self] in
            self?.notch?.collapse()
            self?.settingsWindow?.showGeneral()
        }
        self.updater = updater
        let settingsWindow = SettingsWindowController(
            modules: modules, settings: settings, notchSettings: AnyView(NotchSettingsRows(settings: settings)), updater: updater
        )
        self.settingsWindow = settingsWindow
        services.openSettings = { [weak self] module in
            self?.notch?.collapse()
            self?.settingsWindow?.show(pane: module)
        }

        let firstRun = !isDebugRun && isInstalledApp && FirstRun.isNeeded(settings)
        if firstRun { FirstRun.prepareHome(settings, hasClaudeCode: Self.hasClaudeCode) }

        let notch = NotchController(
            modules: modules, services: services, settings: settings, directories: directories, debug: debug,
            nudgeSources: updater.map { [$0] } ?? []
        )
        self.notch = notch
        notch.start()
        updater?.start()

        syncModules()
        trackMenuBarIcon()
        if firstRun { welcome() }
        log.notice("started; modules: \(self.modules.map(\.id.rawValue).joined(separator: ","), privacy: .public)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater?.stop()
        modules.forEach { $0.stop() }
        notch?.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settingsWindow?.show()
        return false
    }

    /// Starts modules that are enabled and stops ones switched off in Settings, now and whenever the setting changes.
    /// A stopped module does no work at all (a disabled Clipboard must not keep recording), and the shared
    /// services of a disabled module are withdrawn so nothing hands it work. A module started after launch was just
    /// turned on in Settings: that is the consent its permission prompts wait for (`mayPrompt`).
    private func syncModules() {
        let fixtures = debug.fixtures
        let enabledIDs = withObservationTracking {
            Set(modules.map(\.id).filter { CoreSettings.isEnabled($0, in: settings, fixtures: fixtures) })
        } onChange: { [weak self] in
            Task { @MainActor in self?.syncModules() }
        }
        for module in modules {
            let id = module.id
            let enabled = enabledIDs.contains(id)
            if enabled, !running.contains(id) {
                running.insert(id)
                let context = ModuleContext(
                    services: services, settings: settings, directories: directories, mayPrompt: launched,
                    log: Log.logger(for: id)
                )
                Task { [weak self] in
                    // The setting may have flipped back before this task ran.
                    guard let self, self.running.contains(id) else { return }
                    await module.start(context)
                }
            } else if !enabled, running.contains(id) {
                running.remove(id)
                module.stop()
            }
        }
        services.converter = running.contains(.convert) ? converter : nil
        services.shelf = running.contains(.shelf) ? shelf : nil
        services.playback = running.contains(.nowPlaying) ? playback : nil
        launched = true
    }

    /// Opens the notch on the welcome card, once. Nothing is turned on here: launch at login stays off until it is
    /// chosen in Settings.
    private func welcome() {
        notch?.welcome { [settings] in settings.set(FirstRun.onboarded, true) }
    }

    /// Whether Claude Code is set up on this Mac: its folder exists. Only the folder is looked at, nothing in it.
    private static var hasClaudeCode: Bool {
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude").path)
    }

    // MARK: Menu bar icon

    private func trackMenuBarIcon() {
        let show = withObservationTracking { settings.get(AppSettings.showMenuBarIcon) } onChange: { [weak self] in
            Task { @MainActor in self?.trackMenuBarIcon() }
        }
        if show, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = MenuBarGlyph.image()
            let menu = NSMenu()
            let open = menu.addItem(withTitle: "Open Niche", action: #selector(togglePanel), keyEquivalent: "")
            open.target = self
            // The panel dropping from the top. macOS gives Settings… and Quit their icons itself.
            open.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: nil)
            menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
            let update = menu.addItem(withTitle: "Check for Updates…", action: #selector(openUpdate), keyEquivalent: "")
            update.target = self
            update.isHidden = true
            updateItem = update
            menu.delegate = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Niche", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            statusItem = item
        } else if !show, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            updateItem = nil
        }
    }

    @objc private func togglePanel() { notch?.toggle() }
    @objc private func openSettings() { settingsWindow?.show() }
    /// Settings › General says what the update brings, and has its button; with nothing to install, it checks too,
    /// and the line under the version says what it found.
    @objc private func openUpdate() {
        if updater?.canUpdate != true { updater?.checkNow() }
        settingsWindow?.showGeneral()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateItem?.isHidden = !(updater?.isOn ?? false)
        let canUpdate = updater?.canUpdate == true
        updateItem?.title = canUpdate ? "Update Niche…" : "Check for Updates…"
        // Arrows going round to check, an arrow down into a circle when there is something to install.
        updateItem?.image = NSImage(
            systemSymbolName: canUpdate ? "arrow.down.circle" : "arrow.trianglehead.2.clockwise",
            accessibilityDescription: nil
        )
    }
}

/// The notch layer's own switches, shown in Settings > General.
private struct NotchSettingsRows: View {
    let settings: SettingsStore
    var body: some View {
        Toggle("Open the panel by hovering over the notch", isOn: settings.binding(NotchSettings.openOnHover))
        Toggle("Open the panel with ⌃⌥N", isOn: settings.binding(NotchSettings.hotkeyEnabled))
        Toggle(isOn: settings.binding(NotchSettings.reopenLastPage)) {
            Text("Open the panel on the tab used last")
            Text("Otherwise it opens on Home.")
        }
    }
}

setvbuf(stdout, nil, _IONBF, 0)
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
