import AppKit
import NotchCore
import SwiftUI
import Updates

/// What the Settings sidebar can show.
enum SettingsPane: Hashable {
    case general
    case module(ModuleID)
}

@MainActor
@Observable
final class SettingsModel {
    var selection: SettingsPane = .general
    var launchAtLogin = LoginItem.isEnabled
    let modules: [any NotchModule]
    let settings: SettingsStore
    /// Extra controls contributed by the notch layer (hover, shortcut).
    let notchSettings: AnyView?
    /// `nil` when this copy was not bundled from a git checkout: there is nothing to update from.
    let updater: Updater?

    init(modules: [any NotchModule], settings: SettingsStore, notchSettings: AnyView?, updater: Updater?) {
        self.modules = modules; self.settings = settings; self.notchSettings = notchSettings; self.updater = updater
    }
}

private struct SettingsRoot: View {
    @Bindable var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                Label("General", systemImage: "gearshape").tag(SettingsPane.general)
                Section {
                    ForEach(model.modules, id: \.id) { module in
                        Label(module.title, systemImage: module.symbol)
                            .badge(CoreSettings.isEnabled(module.id, in: model.settings) ? nil : Text("Off"))
                            .tag(SettingsPane.module(module.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Group {
                switch model.selection {
                case .general: GeneralPane(model: model)
                case .module(let id): ModulePane(model: model, id: id)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(minWidth: 660, minHeight: 440)
    }
}

/// Niche's name and version beside its icon, as the first-party apps show who they are in Settings, and under them
/// what an update would bring, with its button.
private struct AboutRow: View {
    let updater: Updater?
    /// `nil` where the bundle has none (`swift run`): the line is left out rather than reading "Version".
    private let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Niche").font(.headline)
                if let version {
                    Text("Version \(version)").foregroundStyle(.secondary)
                }
                if let updater, updater.isOn { UpdateLines(updater: updater) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            if let updater, updater.isOn { UpdateButtons(updater: updater) }
        }
    }
}

/// What the last check found, in a few lines under the version: how many updates, their titles, why there is no
/// Update button when there is none, and what Update costs a copy that has no signing identity.
private struct UpdateLines: View {
    let updater: Updater
    /// Titles shown before "and N more".
    static let shownTitles = 3

    var body: some View {
        switch updater.phase {
        case .updating:
            Text("Updating. Niche reopens when the new copy is built.").foregroundStyle(.secondary)
        case .failed:
            Text("The update did not finish. The log says why.").foregroundStyle(.secondary)
        case .idle:
            if updater.isChecking, updater.notice == nil {
                Text("Checking for updates…").foregroundStyle(.secondary)
            } else if updater.notice == nil, let line = updater.lastQuiet?.line {
                Text(line).foregroundStyle(.secondary)
            }
            if let notice = updater.notice {
                Text("\(notice.countText) since this copy was built:").padding(.top, 6)
                ForEach(notice.merges.prefix(Self.shownTitles)) { merge in
                    Text("• \(merge.title)").lineLimit(1).truncationMode(.tail)
                }
                if notice.merges.count > Self.shownTitles {
                    Text("and \(notice.merges.count - Self.shownTitles) more").foregroundStyle(.secondary)
                }
                if let line = notice.path.reason ?? notice.path.note {
                    Text(line).foregroundStyle(.secondary).padding(.top, 2)
                }
                if let line = updater.signingNote {
                    Text(line).foregroundStyle(.secondary).padding(.top, 2)
                }
            }
        }
    }
}

/// Update when one click can do it, Check Now when it cannot, and the log after a failure.
private struct UpdateButtons: View {
    let updater: Updater
    private var isUpdating: Bool {
        if case .updating = updater.phase { true } else { false }
    }

    private var helpText: String {
        updater.notice?.path == .withBranch
            ? "Merges the newest main into your branch in Niche's own copy of the code, builds it and reopens Niche. Your clone is not changed."
            : "Builds the newest main in a copy of the code kept for updating, and reopens Niche"
    }

    var body: some View {
        HStack {
            if updater.phase == .failed, updater.logFile != nil {
                Button("Show Log") { updater.showLog() }
            }
            if updater.canUpdate {
                Button("Update") { updater.update() }
                    .help(helpText)
            } else if !isUpdating {
                Button("Check Now") { updater.checkNow() }
                    .disabled(updater.isChecking)
            }
        }
    }
}

private struct GeneralPane: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Open Niche at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { LoginItem.setEnabled($0); model.launchAtLogin = LoginItem.isEnabled }
                ))
                Toggle("Show icon in the menu bar", isOn: model.settings.binding(AppSettings.showMenuBarIcon))
            }
            if let notch = model.notchSettings {
                Section("Notch") { notch }
            }
            Section {
                AboutRow(updater: model.updater)
                if model.updater != nil {
                    Toggle(isOn: model.settings.binding(UpdateSettings.check)) {
                        Text("Check for updates")
                        Text("When Niche opens, when your Mac wakes and once a day, Niche asks your copy of the code whether main has new changes.")
                    }
                }
                // Niche has no Dock icon, and its menu bar icon can be hidden or sit behind the notch, so Quit stays here.
            } footer: {
                Text("Each feature is turned on or off at the top of its own page.")
            }
            Section {
                Button("Quit Niche") { NSApp.terminate(nil) }
            }
        }
        .formStyle(.grouped)
    }
}

/// A feature's page: its icon, name, one line and its switch, then its own settings.
private struct ModulePane: View {
    @Bindable var model: SettingsModel
    let id: ModuleID

    var body: some View {
        if let module = model.modules.first(where: { $0.id == id }) {
            let on = CoreSettings.isEnabled(module.id, in: model.settings)
            VStack(alignment: .leading, spacing: 0) {
                FeatureHeader(
                    module: module,
                    isOn: Binding(get: { on }, set: { CoreSettings.setEnabled(module.id, $0, in: model.settings) })
                )
                .padding(.horizontal, 20)
                .padding(.top, 20)
                if let notice = module.settingsNotice(model.settings) {
                    // Outside the pane, so it stays usable while the feature is off.
                    notice.padding(.horizontal, 20).padding(.top, 12)
                }
                if let view = module.settingsView() {
                    view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .disabled(!on)
                } else {
                    // A feature with nothing to set up shows its header alone; the page says no more than that.
                    Spacer()
                }
            }
        }
    }
}

/// The top of a feature's page, as in System Settings: its icon in a tile, its name and what it does, and its switch.
private struct FeatureHeader: View {
    let module: any NotchModule
    @Binding var isOn: Bool

    var body: some View {
        // Top-aligned, so the icon and the switch sit in the same place on every page however many lines the summary
        // under the name takes.
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: module.symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(module.title).font(.headline)
                // No vertical fixedSize here. The split view asks its detail for a minimum size by proposing no width,
                // and a line fixed to its wrapped height answers with its height at a few letters a line: several
                // hundred points. The split view took that as its own minimum and, taller than the window, was centred
                // on it, so both columns slid up under the title bar. Left alone, the line still wraps: the form
                // below gives way.
                Text(FeatureSummary.line(for: module.id)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Toggle(module.title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                // Level with the icon's middle.
                .frame(height: 36)
        }
    }
}

/// What each feature does, in one line, for the top of its Settings page.
enum FeatureSummary {
    static func line(for id: ModuleID) -> String {
        switch id {
        case .convert: "Converts images dropped on the notch to WebP, next to the originals."
        case .shelf: "Holds files in the notch until you drag them out."
        case .clipboard: "Keeps recently copied text and images in memory, so you can paste them again."
        case .nowPlaying: "Shows what is playing, with its controls, in the notch and beside it."
        case .calendar: "Shows your next meeting beside the notch and joins it with one click."
        case .claudeAgents: "Shows which Claude Code sessions are running and which one is waiting for you."
        case .screenshots: "Shows the last day's screenshots, ready to drag out, convert or put on the Shelf."
        case .colour: "Picks any colour on screen and copies it as hex, RGB, OKLCH or Display P3."
        case .devServers: "Lists the servers running on this Mac, to open, copy or stop."
        case .builds: "Shows the latest GitHub Actions run for the repositories you choose."
        case .pullRequests: "Your pull requests and review requests from GitHub, grouped as in GitHub's Inbox."
        case .phones: "Shows which project's code each test device runs, and runs another's on it."
        default: ""
        }
    }
}

@MainActor
final class SettingsWindowController {
    private let model: SettingsModel
    private var window: NSWindow?

    init(modules: [any NotchModule], settings: SettingsStore, notchSettings: AnyView?, updater: Updater?) {
        model = SettingsModel(modules: modules, settings: settings, notchSettings: notchSettings, updater: updater)
    }

    /// Opens General, where the update is described and its button is.
    func showGeneral() {
        model.selection = .general
        show()
    }

    func show(pane module: ModuleID? = nil) {
        if let module, model.modules.contains(where: { $0.id == module }) { model.selection = .module(module) }
        model.launchAtLogin = LoginItem.isEnabled
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            w.title = "Niche Settings"
            w.isReleasedWhenClosed = false
            // A hosting view, not a hosting controller: the window keeps the size it was given, and the split view
            // brings its own toolbar, which gives the columns the title bar's height as their safe area.
            w.contentView = NSHostingView(rootView: SettingsRoot(model: model))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
