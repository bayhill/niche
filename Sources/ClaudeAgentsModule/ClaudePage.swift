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
        GlassCard {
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
        .motion(Motion.morph, value: content)
    }
}

/// Columns of sessions, as many as the width holds, that scroll when they overflow. The list is as tall as the whole rows that fit, so no row
/// is cut at its foot, scrolling settles on a row, and a quiet line under it counts the sessions below.
private struct SessionGrid: View {
    let rows: [SessionPageContent.Row]
    let now: Date
    let scrolls: Bool
    let activate: (ClaudeSession) -> Void
    /// The row at the top of the list as it scrolls.
    @State private var firstRow = 0

    var body: some View {
        GeometryReader { proxy in
            let fit = ClaudeAgentsModuleLayout.wholePageRows(forHeight: proxy.size.height)
            let columns = ClaudeAgentsModuleLayout.pageColumns(forWidth: proxy.size.width)
            let height = ClaudeAgentsModuleLayout.pageGridHeight(rows: fit)
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                list(fit: fit, columns: columns).frame(height: height, alignment: .top)
                // Only where the line fits under the rows: 2 rows leave about 26 pt on the page.
                if proxy.size.height - height >= 18,
                   let more = ClaudeAgentsModuleLayout.moreBelow(
                       sessions: rows.count, firstRow: firstRow, rowsInView: fit, columns: columns
                   ) {
                    Text(more).font(NotchTextStyle.caption.font).foregroundStyle(Tokens.Colors.textTertiary).lineLimit(1)
                        .contentTransition(.numericText())
                        .transition(.opacity)
                }
            }
            .motion(Motion.quick, value: firstRow)
        }
    }

    @ViewBuilder private func list(fit: Int, columns: Int) -> some View {
        Group {
            if scrolls {
                ScrollView(.vertical, showsIndicators: false) { grid(rows, columns: columns).scrollTargetLayout() }
                    .contentMargins(.vertical, 4, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
                    .onScrollGeometryChange(for: Int.self) { geometry in
                        Int((geometry.contentOffset.y + geometry.contentInsets.top) / ClaudeAgentsModuleLayout.pageRowPitch)
                    } action: { _, row in firstRow = row }
            } else {
                // Only the rows the list shows at rest.
                grid(Array(rows.prefix(fit * columns)), columns: columns).padding(.vertical, 4).frame(maxHeight: .infinity, alignment: .top)
            }
        }
        // The list reaches past the card's padding, so the rows' hover fill bleeds out and the rows line up with the
        // header.
        .rowBleed()
        .padding(.vertical, -4)
    }

    private func grid(_ shown: [SessionPageContent.Row], columns count: Int) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Tokens.Spacing.m), count: count)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: Tokens.Spacing.xs) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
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
