import NotchCore
import SwiftUI

/// Calendar on Home one row high (the next meeting) or one column tall (the next meeting, then the rest of today).
struct CalendarCard: View {
    let module: CalendarModule
    /// One column tall: today's rows under the next meeting.
    var today = false
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        GlassCard(spacing: Tokens.Spacing.s) {
            if let state = CalendarState(access: module.access) {
                CalendarPrompt(state: state, module: module)
            } else if let meeting = module.meeting {
                SectionHeader(module.title, symbol: module.symbol) {
                    if meeting.isNow {
                        Text(Format.countdown(seconds: 0)).notchStyle(.numeric).foregroundStyle(Tokens.Colors.accent)
                    } else {
                        CountdownText(to: meeting.event.start)
                    }
                }
                MeetingLine(
                    meeting: meeting, time: MeetingTimeFormat.text(for: meeting, now: module.refreshedAt),
                    imminent: module.isImminent, join: module.join, copyLink: module.copyLink
                )
                .id(meeting.event.id)
                .transition(.blurReplace)
                if today { rows(after: meeting) }
            } else {
                EmptyState(symbol: "calendar", title: "No meetings in the next 24 hours").motionAppear()
            }
        }
        .motion(Motion.morph, value: module.meeting?.event.id)
    }

    @ViewBuilder private func rows(after meeting: NextMeeting) -> some View {
        let later = CalendarColumn.later(agenda: module.agenda, next: meeting.event.id)
        let height = PanelLayout.boxSize(for: size ?? .tall).height - 2 * Tokens.Spacing.m
        let fit = CalendarColumn.fit(later, limit: CalendarColumn.rowLimit(height: height))
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if later.isEmpty {
                Text(CalendarColumn.noMoreTitle).notchStyle(.caption).lineLimit(1)
            }
            ForEach(Array(fit.shown.enumerated()), id: \.element.id) { index, row in
                MeetingRow(meeting: row, isHero: false, prominent: false, join: { module.join(row) }, copyLink: module.copyLink)
                    .motionAppear(min(index, 6))
            }
            if fit.more > 0 {
                Text(CalendarColumn.moreTitle(fit.more)).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
            }
        }
    }
}

/// The next meeting: the service's glyph (accent while it runs), the title over the time, and Join when it has a link.
private struct MeetingLine: View {
    let meeting: NextMeeting
    let time: String
    let imminent: Bool
    let join: () -> Void
    let copyLink: (MeetingLink) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.s) {
            MeetingGlyph(symbol: meeting.link?.provider.symbol, isNow: meeting.isNow, isHero: true)
                .frame(width: 26, height: 26)
                .background(Tokens.Colors.cardFill, in: RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.event.title).notchStyle(.title).lineLimit(1)
                Text(time).notchStyle(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let link = meeting.link {
                GlassButton("Join", prominence: imminent ? .accent : .standard, action: join)
                    .fixedSize()
                    .help("Join on \(link.provider.label)")
            }
        }
        .frame(height: CalendarColumn.rowHeight)
        .contentShape(.rect)
        .contextMenu { MeetingMenu(link: meeting.link, copyLink: copyLink) }
    }
}

/// What fills a meeting's 26 pt leading slot: the service's glyph, accent while the meeting runs.
struct MeetingGlyph: View {
    let symbol: String?
    let isNow: Bool
    let isHero: Bool

    var body: some View {
        let image = Image(systemName: symbol ?? "calendar")
            .font(NotchTextStyle.label.font)
            .foregroundStyle(isNow ? Tokens.Colors.accent : Tokens.Colors.textTertiary)
        if isHero { image.notchHero(.calendar) } else { image }
    }
}

/// A meeting's context menu: Copy Link, when it has one.
struct MeetingMenu: View {
    let link: MeetingLink?
    let copyLink: (MeetingLink) -> Void

    var body: some View {
        if let link { Button("Copy Link", systemImage: "link") { copyLink(link) } }
    }
}

/// The prompt for a state before there are meetings to show: the same words in every size and on the tab.
struct CalendarPrompt: View {
    let state: CalendarState
    let module: CalendarModule

    var body: some View {
        StatePrompt(
            symbol: state.symbol, title: state.title, message: state.message,
            action: StateAction(state.button, symbol: state.buttonSymbol, prominence: state == .connect ? .accent : .standard) {
                module.perform(state)
            }
        )
        .id(state)
        .transition(.opacity)
    }
}

struct CalendarSettings: View {
    let module: CalendarModule
    let settings: SettingsStore?
    @State private var calendars: [CalendarInfo] = []

    var body: some View {
        Form {
            if let settings {
                Section("Calendars") {
                    if calendars.isEmpty {
                        Text(module.access == .granted ? "No calendars" : "Connect Calendar to choose which calendars show.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(calendars) { calendar in
                        Toggle(isOn: included(calendar.id, settings)) {
                            Text(calendar.title)
                            if !calendar.account.isEmpty { Text(calendar.account) }
                        }
                    }
                }
                Section {
                    Picker("Show beside the notch", selection: settings.binding(CalendarModule.leadMinutes)) {
                        ForEach(CalendarModule.leadChoices, id: \.self) { Text("\($0) minutes before").tag($0) }
                    }
                    Picker("Remind before a meeting", selection: settings.binding(CalendarModule.nudgeMinutes)) {
                        ForEach(CalendarModule.nudgeChoices, id: \.self) { Text($0 == 0 ? "Off" : "\($0) minutes before").tag($0) }
                    }
                } footer: {
                    Text("For a call, the reminder comes \(Int(MeetingNudge.callLead / 60)) minutes before. A meeting with a place to go uses the time above.")
                }
                Section {
                    Toggle("Pause music when joining", isOn: settings.binding(CalendarModule.pauseOnJoin))
                }
            } else {
                Text("Available once Calendar is on.")
            }
        }
        .formStyle(.grouped)
        .onAppear { calendars = module.calendars() }
        .onChange(of: settings?.get(CalendarModule.leadMinutes)) { module.refresh() }
        .onChange(of: settings?.get(CalendarModule.nudgeMinutes)) { module.refresh() }
        .onChange(of: settings?.get(CalendarModule.excludedCalendars)) { module.refresh() }
    }

    private func included(_ id: String, _ settings: SettingsStore) -> Binding<Bool> {
        Binding(
            get: { !settings.get(CalendarModule.excludedCalendars).contains(id) },
            set: { on in
                var excluded = settings.get(CalendarModule.excludedCalendars).filter { $0 != id }
                if !on { excluded.append(id) }
                settings.set(CalendarModule.excludedCalendars, excluded)
            }
        )
    }
}
