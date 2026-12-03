import NotchCore
import SwiftUI

/// The card in any Home box, the page on the module's own tab.
struct ClaudePanel: View {
    let module: ClaudeAgentsModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch ClaudePanelFit(size) {
        case .card: ClaudeCard(module: module)
        case .page: ClaudePage(module: module, scrolls: scrolls)
        }
    }
}

/// The Claude page: every session, two to a row, each with what it is doing, its folder and its app. A click on a
/// session brings its window forward.
struct ClaudePage: View {
    let module: ClaudeAgentsModule
    /// `false` lays the rows out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true

    var body: some View {
        let content = SessionPageContent.make(sessions: module.sessions, alerts: module.alertsState, home: module.homePath)
        GlassCard {
            SectionHeader("Claude windows", symbol: "sparkles") {
                HStack(spacing: Tokens.Spacing.xs) {
                    if content.showsEnableAlerts {
                        GlassIconButton("bell.slash", label: "Enable alerts", kind: .plain, size: 16, tint: .secondary,
                                        action: module.openAlertSettings)
                    }
                    if let count = content.count {
                        Text(count).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
                    }
                }
            }
            if content.rows.isEmpty {
                EmptyState(
                    symbol: "sparkles", title: "No sessions running",
                    message: "Start Claude Code in a terminal or an editor, and each session shows here."
                )
                .transition(.opacity)
            } else {
                // Ticks so each session's time in its state runs on between readings.
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    SessionGrid(rows: content.rows, now: context.date, scrolls: scrolls, activate: module.activate)
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: content)
    }
}

/// Two columns of sessions that scroll when they overflow.
private struct SessionGrid: View {
    let rows: [SessionPageContent.Row]
    let now: Date
    let scrolls: Bool
    let activate: (ClaudeSession) -> Void

    var body: some View {
        let columns = [GridItem(.flexible(), spacing: Tokens.Spacing.m), GridItem(.flexible(), spacing: Tokens.Spacing.m)]
        let grid = LazyVGrid(columns: columns, alignment: .leading, spacing: Tokens.Spacing.xs) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                SessionPageRow(row: row, now: now, isHero: index == 0) { activate(row.session) }
                    .motionAppear(min(index, 6))
                    .transition(.opacity)
            }
        }
        // Room for the rows' hover fill, which bleeds past them.
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        Group {
            if scrolls {
                ScrollView(.vertical, showsIndicators: false) { grid }
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
            } else {
                Color.clear.overlay(alignment: .topLeading) { grid.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
        }
        // …and the list reaches as far out, so the rows line up with the header.
        .padding(.horizontal, -6)
        .padding(.vertical, -4)
    }
}

/// One session: its state's dot, the title and how long it has been in its state, what it is doing, then where.
private struct SessionPageRow: View {
    let row: SessionPageContent.Row
    let now: Date
    let isHero: Bool
    let action: () -> Void

    var body: some View {
        let session = row.session
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                dot
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(session.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Tokens.Spacing.xs)
                        Text(SessionPresentation.elapsed(since: session.since, now: now))
                            .notchStyle(.caption).monospacedDigit().lineLimit(1).fixedSize()
                            .contentTransition(.numericText())
                    }
                    Text(row.state).notchStyle(.caption).lineLimit(1).truncationMode(.tail).contentTransition(.opacity)
                    if !row.place.isEmpty {
                        Text(row.place).font(NotchTextStyle.caption.font).foregroundStyle(Tokens.Colors.textTertiary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle())
        .disabled(session.pid == nil)
        .motion(Motion.morph, value: session.state)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(session.title), \(row.state), \(row.place)")
        .accessibilityHint(session.pid == nil ? "" : "Brings the window running this session to the front")
    }

    @ViewBuilder private var dot: some View {
        let status = StatusDot(SessionPresentation.tint(for: row.session.state), pulsing: row.session.state.needsUser)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
        if isHero && row.session.state.needsUser { status.notchHero(.claudeAgents) } else { status }
    }
}
