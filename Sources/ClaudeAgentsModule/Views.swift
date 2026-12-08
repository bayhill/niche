import NotchCore
import SwiftUI

/// The Claude sessions card: every session as a two-line row, the most important first, scrolling past what the box
/// holds. Headed "Claude windows", as the other cards are headed.
struct ClaudeCard: View {
    let module: ClaudeAgentsModule

    var body: some View {
        // All of them: the list scrolls past what the box holds.
        let content = SessionCardContent.make(sessions: module.sessions, alerts: module.alertsState, limit: .max)
        GlassCard(spacing: Tokens.Spacing.xs) {
            ClaudeHeader(
                count: nil, waiting: content.waiting, showsTurnOnAlerts: content.showsEnableAlerts,
                openAlertSettings: module.openAlertSettings
            )
            if content.rows.isEmpty {
                ClaudeEmptyPrompt()
            } else {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    // Every session, the most recently active on top, scrolling to the card's edges, which cut it.
                    ScrollView(.vertical) {
                        // No gap: each row's hover fill is its own padding, so the fills meet without overlapping.
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(content.rows.enumerated()), id: \.element.id) { index, session in
                                SessionRow(session: session, now: context.date, isHero: index == 0) { module.activate(session) }
                                    .transition(.opacity)
                            }
                        }
                        // The rows' hover fill reaches into the card's padding, so their text lines up with the header.
                        .rowBleed()
                        .motion(Motion.morph, value: content.rows)
                    }
                    .scrollIndicators(.never)
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
                    .scrollsToEdges()
                }
            }
        }
    }
}

/// A row's state mark: the state's dot, or, while the session waits on background work, a small hourglass in the
/// same tint, in the dot's place.
struct SessionStateMark: View {
    let state: SessionState

    var body: some View {
        if case .waitingOnBackground = state {
            // A glyph reads at 9 points where a plain dot needs 7; centred on the same point.
            StatusDot(SessionPresentation.tint(for: state), size: 9, symbol: SessionPresentation.symbol(for: state))
        } else {
            StatusDot(SessionPresentation.tint(for: state), pulsing: state.needsUser)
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
        // RowButtonStyle pads its hover fill; the list around the rows bleeds sideways into the card's padding, so the
        // text lines up with the header. Upwards and downwards the padding stays: it is the room between rows.
        .buttonStyle(RowButtonStyle())
        .disabled(session.pid == nil)
        .motion(Motion.morph, value: state)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title), \(SessionPresentation.detailLine(for: state))")
        .accessibilityHint(session.pid == nil ? "" : "Brings the window running this session to the front")
    }

    private var dot: some View {
        SessionStateMark(state: session.state)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
            .notchHero(.claudeAgents, if: isHero && session.state.needsUser)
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

/// Settings pane: the Alerts switch and one sentence, what the switch changes under a disclosure, then the wing's names
/// and how a click finds a session's window.
struct ClaudeSettingsView: View {
    let module: ClaudeAgentsModule

    var body: some View {
        let alerts = AlertsSwitch(
            state: module.alertsState, target: module.alertsSwitchTarget, changing: module.isChangingHooks,
            canChange: module.canChangeAlerts
        )
        Form {
            Section {
                Toggle(isOn: Binding(get: { alerts.isOn }, set: { module.setAlerts($0) })) {
                    HStack(spacing: Tokens.Spacing.s) {
                        Text("Alerts")
                        if module.isChangingHooks { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(!alerts.isEnabled)
                Text("Shows beside the notch the moment a Claude Code session needs permission or input, or finishes.")
                    .foregroundStyle(.secondary)
                if !module.canChangeAlerts {
                    Text("Turn on Claude above to set up alerts.").foregroundStyle(.secondary)
                } else if module.alertsState == .unavailable {
                    Label("Install Claude Code to turn on alerts.", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
                // Not while a change runs: turning alerts off passes through this state until Claude Code confirms.
                if module.alertsState == .offStillRegistered, !module.isChangingHooks {
                    Text("Alerts are off and nothing is collected, but Claude Code still lists the niche-bridge plugin.")
                    Button("Remove from Claude Code") { Task { await module.uninstallHooks() } }
                        .disabled(module.isChangingHooks || !module.canChangeAlerts)
                }
                if let result = module.lastResult {
                    Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                    if !result.log.isEmpty {
                        SettingsDisclosure("Details") {
                            Text(result.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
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
                        let row = TerminalControlRow(module.terminalPermissions[app])
                        switch row {
                        case .allowed:
                            Label("Allowed", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
                        case .canAsk:
                            Button("Allow Controlling \(app.name)") { module.requestTerminalControl(app) }
                                .disabled(!module.canRequestWindowAccess)
                        case .turnedOff, .appNotOpen:
                            Text(row.note(app: app.name) ?? "").foregroundStyle(.secondary)
                        case .reading:
                            EmptyView()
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
            Section {
                SettingsDisclosure("What this changes") {
                    Text("Turning alerts on adds a small Claude Code plugin, niche-bridge. For each session event it passes the session, folder, event name, tool name and notification text to Niche, and when a turn ends, each background task still running by its id, type, status and kind (build, tests or CI); prompts, tool input and tool output, and what a background task runs, are never written. Nothing is collected while alerts are off or Niche isn\u{2019}t running, and nothing goes over the network.")
                        .foregroundStyle(.secondary)
                    if let plan = module.plan {
                        AlertsPlanDetails(plan: plan)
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
        // macOS can say whether Niche may control a terminal only while it runs: read again when one opens or quits.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) {
            if TerminalApp(notification: $0) != nil { module.refreshTerminalPermissions() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) {
            if TerminalApp(notification: $0) != nil { module.refreshTerminalPermissions() }
        }
    }
}

/// The exact plan behind the Alerts switch: the steps, the commands, the settings file before and after, and what
/// turning alerts off runs.
private struct AlertsPlanDetails: View {
    let plan: InstallPlan

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            ForEach(Array(plan.installSteps.enumerated()), id: \.offset) { i, step in
                Text("\(i + 1). \(step)").textSelection(.enabled)
            }
            ForEach(plan.installCommands, id: \.display) { command in
                Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
            }
            JSONPreview(title: "~/.claude/settings.json before", json: plan.settingsBefore)
            JSONPreview(title: "After", json: plan.settingsAfter)
            Text("Only these two keys change, after a timestamped backup. Run /reload-plugins or restart open sessions to pick up the plugin.")
                .foregroundStyle(.secondary)
            Text("Turning alerts off runs:").foregroundStyle(.secondary)
            ForEach(plan.uninstallCommands, id: \.display) { command in
                Text(command.display).font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }
}
