import NotchCore
import SwiftUI

/// The page on the module's own tab and in a box on Home at least 3×2, the page's size; the card in any other box.
struct ClaudePanel: View {
    let module: ClaudeAgentsModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if HomeFit(size, fullIsPage: true) == .page {
            ClaudePage(module: module, scrolls: scrolls)
        } else {
            ClaudeCard(module: module)
        }
    }
}

/// The Claude page: every session, two to a row or more on a wider page, each with what it is doing, its folder and its app. A click on a
/// session brings its window forward.
struct ClaudePage: View {
    let module: ClaudeAgentsModule
    /// `false` lays the rows out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true

    var body: some View {
        let content = SessionPageContent.make(
            sessions: module.sessions, alerts: module.alertsState, home: module.homePath, apps: module.hostApps
        )
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            ClaudeHeader(
                count: content.count, waiting: content.waiting, showsTurnOnAlerts: content.showsEnableAlerts,
                openAlertSettings: module.openAlertSettings
            )
            if content.rows.isEmpty {
                ClaudeEmptyPrompt()
            } else {
                // Ticks so each session's time in its state runs on between readings.
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    SessionGrid(rows: content.rows, now: context.date, scrolls: scrolls, activate: module.activate)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: content)
    }
}

/// Columns of sessions, as many as the width holds, that scroll when they overflow, to the panel's edges, which cut them.
private struct SessionGrid: View {
    let rows: [SessionPageContent.Row]
    let now: Date
    let scrolls: Bool
    let activate: (ClaudeSession) -> Void

    var body: some View {
        GeometryReader { proxy in
            // The grid's padding and the rows' bleed cancel, so the rows sit as Builds' do on its page.
            let grid = grid(columns: ClaudeAgentsModuleLayout.pageColumns(forWidth: proxy.size.width)).rowBleed()
            if scrolls {
                ScrollView(.vertical, showsIndicators: false) { grid }
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
                    .scrollsToEdges(.panel(spacing: Tokens.Spacing.s))
            } else {
                Color.clear.overlay(alignment: .topLeading) { grid.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
        }
    }

    private func grid(columns count: Int) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Tokens.Spacing.m), count: count)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: Tokens.Spacing.xs) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                SessionPageRow(row: row, now: now, isHero: index == 0) { activate(row.session) }
                    .motionAppear(min(index, 6))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 6)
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
                .frame(height: ClaudeAgentsModuleLayout.pageRowHeight, alignment: .top)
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

    private var dot: some View {
        StatusDot(SessionPresentation.tint(for: row.session.state), pulsing: row.session.state.needsUser)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
            .notchHero(.claudeAgents, if: isHero && row.session.state.needsUser)
    }
}
