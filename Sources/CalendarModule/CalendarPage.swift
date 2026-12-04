import NotchCore
import SwiftUI

/// Calendar in the box it is given: the next meeting one row high, the rest of today under it in a column, and days
/// a column from 2×2 up and on its own tab.
struct CalendarPanel: View {
    let module: CalendarModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch CalendarLayout(size) {
        case .next: CalendarCard(module: module)
        case .nextThenToday: CalendarCard(module: module, today: true)
        case .days(let count): CalendarPage(module: module, days: count, scrolls: scrolls)
        }
    }
}

/// The Calendar page: today and the next two days side by side, each with its meetings in order. At 2×2 on Home,
/// today and tomorrow.
struct CalendarPage: View {
    let module: CalendarModule
    var days = CalendarAgenda.dayCount
    /// `false` lays the lists out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true

    var body: some View {
        Group {
            if let state = CalendarState(module.access, agenda: module.agenda, days: days) {
                GlassCard { CalendarPrompt(state: state, module: module) }
                    .transition(.opacity)
            } else {
                columns.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: module.agenda)
    }

    private var columns: some View {
        let shown = Array(module.agenda.prefix(days))
        let heroID = shown.lazy.flatMap(\.meetings).first?.id
        // With no meetings at all, the glyph flies into the first all-day line instead.
        let allDayHero = heroID == nil ? shown.first { !$0.allDay.isEmpty }?.id : nil
        return HStack(alignment: .top, spacing: PanelLayout.gap) {
            ForEach(shown) { day in
                DayColumn(day: day, heroID: heroID, allDayHero: day.id == allDayHero, nextID: module.meeting?.event.id,
                          imminent: module.isImminent, scrolls: scrolls, join: module.join, copyLink: module.copyLink)
            }
        }
    }
}

/// One day: its name, how many meetings, its all-day events in one line, and the meetings.
private struct DayColumn: View {
    let day: AgendaDay
    /// The meeting whose glyph the wing's glyph flies into: the first on the page.
    let heroID: String?
    /// This day's all-day line takes the hero, as there are no meetings on the page.
    let allDayHero: Bool
    /// The card's next meeting, whose join button takes the accent once it is imminent.
    let nextID: String?
    let imminent: Bool
    let scrolls: Bool
    let join: (AgendaMeeting) -> Void
    let copyLink: (MeetingLink) -> Void

    var body: some View {
        GlassCard {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                Text(day.title).notchStyle(.title).lineLimit(1)
                Spacer(minLength: Tokens.Spacing.xs)
                if let count = day.count {
                    Text(count).notchStyle(.caption).lineLimit(1).fixedSize().contentTransition(.numericText())
                }
            }
            if let allDay = day.allDayTitle {
                AllDayLine(title: allDay, more: day.allDayMore, isHero: allDayHero)
            }
            if day.meetings.isEmpty {
                Text(day.emptyTitle).notchStyle(.caption).lineLimit(1)
            } else {
                MeetingList(scrolls: scrolls) {
                    ForEach(Array(day.meetings.enumerated()), id: \.element.id) { index, meeting in
                        MeetingRow(
                            meeting: meeting, isHero: meeting.id == heroID,
                            prominent: imminent && meeting.id == nextID, join: { join(meeting) }, copyLink: copyLink
                        )
                        .motionAppear(min(index, 6))
                    }
                }
            }
        }
    }
}

/// A day's all-day events: the first one's title, and how many more.
private struct AllDayLine: View {
    let title: String
    let more: String?
    let isHero: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
            glyph.frame(width: 14)
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                Text(title).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                if let more { Text(more).notchStyle(.caption).lineLimit(1).fixedSize() }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var glyph: some View {
        let image = Image(systemName: "sun.max").font(NotchTextStyle.label.font).foregroundStyle(Tokens.Colors.textTertiary)
        if isHero { image.notchHero(.calendar) } else { image }
    }
}

/// A meeting as a row: the service's glyph (accent while it runs), the title over the time and place, and Join when
/// it has a link. Copy Link is in its context menu.
struct MeetingRow: View {
    let meeting: AgendaMeeting
    let isHero: Bool
    let prominent: Bool
    let join: () -> Void
    let copyLink: (MeetingLink) -> Void

    var body: some View {
        ResultRow(title: meeting.title, detail: meeting.detail, truncation: .tail) {
            MeetingGlyph(symbol: meeting.link?.provider.symbol, isNow: meeting.isNow, isHero: isHero)
        } accessory: {
            if let link = meeting.link {
                GlassIconButton(
                    "arrow.up.right.video", label: "Join on \(link.provider.label)", kind: .plain, size: 20,
                    tint: prominent ? .accent : .secondary, action: join
                )
            }
        }
        .contentShape(.rect)
        .contextMenu { MeetingMenu(link: meeting.link, copyLink: copyLink) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(meeting.title), \(meeting.detail)")
    }
}

/// A column's rows, scrolling when they run over the card, to the card's edges, which cut them.
private struct MeetingList<Content: View>: View {
    let scrolls: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: Tokens.Spacing.xs) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        if scrolls {
            ScrollView(.vertical, showsIndicators: false) { stack }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollsToEdges()
        } else {
            Color.clear.overlay(alignment: .topLeading) { stack.fixedSize(horizontal: false, vertical: true) }.clipped()
        }
    }
}
