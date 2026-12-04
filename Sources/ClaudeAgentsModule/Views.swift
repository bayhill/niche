import NotchCore
import SwiftUI

/// The Claude sessions card: every session as a two-line row, the most important first, scrolling past what the box
/// holds. Headed "Claude windows", as the other cards are headed.
struct ClaudeCard: View {
    let module: ClaudeAgentsModule
    /// One row's height with its hover fill, measured from the first row: the list shows whole rows of it.
    @State private var rowHeight: CGFloat = 36

    var body: some View {
        // All of them: the list scrolls past what the box holds.
        let content = SessionCardContent.make(sessions: module.sessions, alerts: module.alertsState, limit: .max)
        GlassCard(spacing: 0) {
            ClaudeHeader(
                count: nil, waiting: content.waiting, showsTurnOnAlerts: content.showsEnableAlerts,
                openAlertSettings: module.openAlertSettings
            )
            .padding(.bottom, Tokens.Spacing.xs)
            if content.rows.isEmpty {
                ClaudeEmptyPrompt()
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    // Every session, scrolling past what the box holds: the most recently active on top. The list is
                    // as tall as the whole rows that fit, and scrolling settles on a row, so no row is cut at its foot.
                    GeometryReader { proxy in
                        let fit = ClaudeAgentsModuleLayout.wholeCardRows(forHeight: proxy.size.height, rowHeight: rowHeight)
                        ScrollView(.vertical) {
                            // No gap: each row's hover fill is its own padding, so the fills meet without overlapping.
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(content.rows.enumerated()), id: \.element.id) { index, session in
                                    SessionRow(session: session, now: context.date, isHero: index == 0) { module.activate(session) }
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if index == 0 { rowHeight = $0 } }
                                        .transition(.opacity)
                                }
                            }
                            .scrollTargetLayout()
                            .motion(Motion.morph, value: content.rows)
                        }
                        .scrollIndicators(.never)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollEdgeEffectStyle(.soft, for: .vertical)
                        .frame(height: CGFloat(fit) * rowHeight, alignment: .top)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct SessionRow: View {
    let session: ClaudeSession
    let now: Date
    let isHero: Bool
    let action: () -> Void

    var body: some View {
        let state = session.state
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                dot
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(session.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Tokens.Spacing.xs)
                        Text(SessionPresentation.elapsed(since: session.since, now: now))
                            .notchStyle(.caption).monospacedDigit().lineLimit(1).fixedSize()
                            .contentTransition(.numericText())
                    }
                    Text(SessionPresentation.stateLine(for: state)).notchStyle(.caption).lineLimit(1)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle())
        // RowButtonStyle pads its hover fill; let it bleed sideways into the card padding, so the text lines up with the
        // header. Upwards and downwards the padding stays: it is the room between rows.
        .rowBleed()
        .disabled(session.pid == nil)
        .motion(Motion.morph, value: state)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title), \(SessionPresentation.detailLine(for: state))")
        .accessibilityHint(session.pid == nil ? "" : "Brings the window running this session to the front")
    }

    @ViewBuilder private var dot: some View {
        let status = StatusDot(SessionPresentation.tint(for: session.state), pulsing: session.state.needsUser)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
        if isHero && session.state.needsUser { status.notchHero(.claudeAgents) } else { status }
    }
}

/// The card's and the page's header: "Claude windows", how many sessions there are where the list does not show it, how
/// many wait for you, and while alerts are off one button that opens their settings.
struct ClaudeHeader: View {
    /// A figure, "5"; the page's only.
    let count: String?
    let waiting: String?
    let showsTurnOnAlerts: Bool
    let openAlertSettings: () -> Void

    var body: some View {
        SectionHeader("Claude windows", symbol: "sparkles", count: count) {
            HStack(spacing: Tokens.Spacing.xs) {
                if let waiting {
                    Text(waiting).notchStyle(.caption).lineLimit(1).fixedSize()
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
                if showsTurnOnAlerts {
                    GlassIconButton("bell.slash", label: "Turn On Alerts\u{2026}", kind: .plain, size: 20, tint: .secondary,
                                    action: openAlertSettings)
                        .transition(.opacity)
                }
            }
            .motion(Motion.quick, value: waiting)
        }
    }
}

/// No session yet: the same words in every box and on the page.
struct ClaudeEmptyPrompt: View {
    var body: some View {
        StatePrompt(
            symbol: "sparkles", title: "No sessions running",
            message: "Start Claude Code in a terminal or an editor, and each session shows here."
        )
        .transition(.opacity)
    }
}

private struct JSONPreview: View {
    let title: String
    let json: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(json).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Settings pane: what enabling alerts does, the exact plan, and Install / Uninstall.
struct ClaudeSettingsView: View {
    let module: ClaudeAgentsModule

    var body: some View {
        Form {
            Section("Claude Code alerts") {
                Text("Niche shows which Claude Code sessions are running. Alerts add the moment a session needs permission or input, or finishes, beside the closed notch.")
                Text("Install adds a small Claude Code plugin, niche-bridge. For each session event it passes the session, folder, event name, tool name and notification text to Niche; prompts, tool input and tool output are never written. Nothing is collected while alerts are off or Niche is not running, and nothing goes over the network.")
                    .foregroundStyle(.secondary)
                LabeledContent("Status") {
                    Label(statusText, systemImage: statusSymbol).symbolRenderingMode(.multicolor)
                }
            }
            Section("Beside the notch") {
                Toggle("Show the session name beside the notch", isOn: Binding(
                    get: { module.showsNamesInNotch }, set: { module.setShowsNamesInNotch($0) }
                ))
                .disabled(!module.canChangeAlerts)
                Text("Names the waiting session and what it wants, such as \u{201C}Allow Bash\u{201D}. Project names are then visible on screen, including while screen sharing.")
                    .foregroundStyle(.secondary)
            }
            Section("Opening a session") {
                Text("Clicking a session brings its own window forward. For VS Code and Cursor the folder is enough. For Terminal and iTerm, allowing Niche to control them selects the exact window and tab. Accessibility finds other windows by their title. Without these, the app comes forward.")
                    .foregroundStyle(.secondary)
                ForEach(module.installedTerminals) { app in
                    LabeledContent(app.name) {
                        switch module.terminalPermissions[app] {
                        case .granted?:
                            Label("Allowed", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
                        case .denied?:
                            Text("Turned off in System Settings \u{203A} Privacy & Security \u{203A} Automation").foregroundStyle(.secondary)
                        case .notAsked?:
                            Button("Allow Controlling \(app.name)") { module.requestTerminalControl(app) }
                                .disabled(!module.canRequestWindowAccess)
                        case .unknown?, nil:
                            Text("Open \(app.name) to set this up").foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent("Accessibility") {
                    if module.windowAccessGranted {
                        Label("Allowed", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
                    } else {
                        Button("Allow\u{2026}") { module.requestWindowAccess() }
                            .disabled(!module.canRequestWindowAccess)
                    }
                }
            }
            if let plan = module.plan {
                Section(module.alertsState == .on ? "Installed with" : "What install does") {
                    ForEach(Array(plan.installSteps.enumerated()), id: \.offset) { i, step in
                        Text("\(i + 1). \(step)").textSelection(.enabled)
                    }
                    ForEach(plan.installCommands, id: \.display) { command in
                        Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if plan.cli == nil {
                        Label("The claude command was not found. Install Claude Code first.", systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                    }
                }
                Section("~/.claude/settings.json") {
                    JSONPreview(title: "Before", json: plan.settingsBefore)
                    JSONPreview(title: "After", json: plan.settingsAfter)
                    Text("Only these two keys change, after a timestamped backup. Run /reload-plugins or restart open sessions to pick up the plugin.")
                        .foregroundStyle(.secondary)
                }
                Section("Uninstall runs") {
                    ForEach(plan.uninstallCommands, id: \.display) { command in
                        Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
            }
            Section {
                if module.alertsState == .offStillRegistered {
                    Text("Alerts are off and nothing is collected, but Claude Code still lists the niche-bridge plugin. Remove it, or turn alerts back on.")
                }
                if !module.canChangeAlerts {
                    Text("Turn on Claude above to set up alerts.").foregroundStyle(.secondary)
                }
                HStack {
                    switch module.alertsState {
                    case .on:
                        Button("Turn Off") { Task { await module.uninstallHooks() } }
                    case .offStillRegistered:
                        Button("Remove from Claude Code") { Task { await module.uninstallHooks() } }
                        Button("Turn On") { Task { await module.installHooks() } }
                    case .off, .unavailable:
                        Button("Install") { Task { await module.installHooks() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(module.alertsState == .unavailable || !module.canChangeAlerts)
                    }
                    if module.isChangingHooks { ProgressView().controlSize(.small) }
                }
                .disabled(module.isChangingHooks)
                if let result = module.lastResult {
                    Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                    if !result.log.isEmpty {
                        DisclosureGroup("Details") {
                            Text(result.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            module.reloadPlan()
            module.refreshWindowAccess()
            module.refreshTerminalPermissions()
        }
    }

    private var statusText: String {
        switch module.alertsState {
        case .on: "On"
        case .off: "Off"
        case .offStillRegistered: "Off, plugin still registered in Claude Code"
        case .unavailable: "Off. Install Claude Code to turn alerts on"
        }
    }

    private var statusSymbol: String {
        switch module.alertsState {
        case .on: "checkmark.circle.fill"
        case .off: "bell.slash"
        case .offStillRegistered, .unavailable: "exclamationmark.triangle.fill"
        }
    }
}
