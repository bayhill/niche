import AppKit
import NotchCore
import SwiftUI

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

    init(modules: [any NotchModule], settings: SettingsStore, notchSettings: AnyView?) {
        self.modules = modules; self.settings = settings; self.notchSettings = notchSettings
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

/// Niche's name and version beside its icon, as the first-party apps show who they are in Settings.
private struct AboutRow: View {
    /// `nil` where the bundle has none (`swift run`): the line is left out rather than reading "Version".
    private let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Niche").font(.headline)
                if let version {
                    Text("Version \(version)").foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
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
                AboutRow()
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

    init(modules: [any NotchModule], settings: SettingsStore, notchSettings: AnyView?) {
        model = SettingsModel(modules: modules, settings: settings, notchSettings: notchSettings)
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
