import NotchCore
import SwiftUI

/// The card in any Home box, the page on the module's own tab.
struct CalendarPanel: View {
    let module: CalendarModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch CalendarPanelFit(size) {
        case .card: CalendarCard(module: module)
        case .page: CalendarPage(module: module, scrolls: scrolls)
        }
    }
}

/// The Calendar page: today and the next two days side by side, each with its meetings in order.
struct CalendarPage: View {
    let module: CalendarModule
    /// `false` lays the lists out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true

    var body: some View {
        Group {
            switch module.access {
            case .granted:
                if module.agenda.allSatisfy(\.meetings.isEmpty) {
                    GlassCard {
                        EmptyState(
                            symbol: "calendar", title: "No meetings in the next three days",
                            message: "Meetings from the calendars chosen in Settings show here, a day to a column."
                        )
                        .notchHero(.calendar)
                    }
                    .transition(.opacity)
                } else {
                    days.transition(.opacity)
                }
            case .notDetermined:
                GlassCard {
                    Prompt(message: "Meetings for today and the next two days, with a join button", button: "Connect calendar", symbol: "calendar") {
                        Task { await module.connect() }
                    }
                }
            case .denied, .restricted, .writeOnly:
                GlassCard {
                    Prompt(message: "Allow calendar access", button: "Open System Settings", symbol: nil) {
                        module.openPrivacySettings()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: module.agenda)
    }

    private var days: some View {
        let heroID = module.agenda.lazy.flatMap(\.meetings).first?.id
        return HStack(alignment: .top, spacing: PanelLayout.gap) {
            ForEach(module.agenda) { day in
                DayColumn(day: day, heroID: heroID, nextID: module.meeting?.event.id, imminent: module.isImminent,
                          scrolls: scrolls, join: module.join)
            }
        }
    }
}

/// One day: its name, how many meetings, and the meetings.
private struct DayColumn: View {
    let day: AgendaDay
    /// The meeting whose glyph the wing's glyph flies into: the first on the page.
    let heroID: String?
    /// The card's next meeting, whose join button takes the accent once it is imminent.
    let nextID: String?
    let imminent: Bool
    let scrolls: Bool
    let join: (AgendaMeeting) -> Void

    var body: some View {
        GlassCard {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                Text(day.title).notchStyle(.title).lineLimit(1)
                Spacer(minLength: Tokens.Spacing.xs)
                if let count = day.count {
                    Text(count).notchStyle(.caption).lineLimit(1).fixedSize().contentTransition(.numericText())
                }
            }
            if day.meetings.isEmpty {
                Text(day.emptyTitle).notchStyle(.caption).lineLimit(1)
            } else {
                MeetingList(scrolls: scrolls) {
                    ForEach(Array(day.meetings.enumerated()), id: \.element.id) { index, meeting in
                        MeetingRow(
                            meeting: meeting, isHero: meeting.id == heroID,
                            prominent: imminent && meeting.id == nextID
                        ) { join(meeting) }
                            .motionAppear(min(index, 6))
                    }
                }
            }
        }
    }
}

/// A meeting: the service's glyph (accent while it runs), the title, the time and place, and Join when it has a link.
private struct MeetingRow: View {
    let meeting: AgendaMeeting
    let isHero: Bool
    let prominent: Bool
    let join: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.s) {
            glyph.frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                Text(meeting.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if let link = meeting.link {
                GlassIconButton(
                    "arrow.up.right.video", label: "Join on \(link.provider.label)", kind: .plain, size: 22,
                    tint: prominent ? .accent : .secondary, action: join
                )
            }
        }
        .frame(height: 30)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(meeting.title), \(meeting.detail)")
    }

    @ViewBuilder private var glyph: some View {
        let image = Image(systemName: meeting.link?.provider.symbol ?? "calendar")
            .font(NotchTextStyle.label.font)
            .foregroundStyle(meeting.isNow ? Tokens.Colors.accent : Tokens.Colors.textTertiary)
        if isHero { image.notchHero(.calendar) } else { image }
    }
}

/// A column's rows, scrolling when they run over the card.
private struct MeetingList<Content: View>: View {
    let scrolls: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: Tokens.Spacing.xs) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        if scrolls {
            ScrollView(.vertical, showsIndicators: false) { stack }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            Color.clear.overlay(alignment: .topLeading) { stack.fixedSize(horizontal: false, vertical: true) }.clipped()
        }
    }
}
