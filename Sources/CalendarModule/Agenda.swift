import Foundation
import NotchCore

/// One meeting on the Calendar page.
public struct AgendaMeeting: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// "10:00 – 10:30 · Room 4", "Until 10:30 · Teams", "14:00 – 15:00".
    public var detail: String
    public var link: MeetingLink?
    /// Already started and not over.
    public var isNow: Bool

    public init(id: String, title: String, detail: String, link: MeetingLink?, isNow: Bool) {
        self.id = id; self.title = title; self.detail = detail; self.link = link; self.isNow = isNow
    }
}

/// One day's column on the Calendar page.
public struct AgendaDay: Sendable, Equatable, Identifiable {
    /// The day's first instant.
    public var id: Date
    /// "Today", "Tomorrow", "Friday".
    public var title: String
    public var meetings: [AgendaMeeting]
    /// Shown in place of the meetings when there are none: "No more meetings" today, "No meetings" after.
    public var emptyTitle: String
    /// Titles of the all-day events on this day, in order; not meetings, so not counted.
    public var allDay: [String]

    public init(id: Date, title: String, meetings: [AgendaMeeting], emptyTitle: String, allDay: [String] = []) {
        self.id = id; self.title = title; self.meetings = meetings; self.emptyTitle = emptyTitle; self.allDay = allDay
    }

    /// The all-day line's text: "All day \u{00B7} Focus"; `nil` when there are none.
    public var allDayTitle: String? { allDay.first.map { "\(CalendarAgenda.allDayLabel) \u{00B7} \($0)" } }
    /// How many more all-day events the line stands for: "+2"; `nil` for one or none.
    public var allDayMore: String? { allDay.count > 1 ? "+\(allDay.count - 1)" : nil }
    /// Nothing at all on this day.
    public var isEmpty: Bool { meetings.isEmpty && allDay.isEmpty }

    /// "1 meeting", "3 meetings"; `nil` when there are none.
    public var count: String? {
        meetings.isEmpty ? nil : meetings.count == 1 ? "1 meeting" : "\(meetings.count) meetings"
    }
}

/// Today's and the next days' meetings, a day each, for the Calendar page. Pure.
public enum CalendarAgenda: Sendable {
    /// Today and the two days after it: one column each on the page.
    public static let dayCount = 3
    /// Leads the line of a day's all-day events.
    public static let allDayLabel = "All day"

    /// From the start of today to the end of the last day shown.
    public static func window(now: Date, calendar: Calendar = .autoupdatingCurrent) -> Range<Date> {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: dayCount, to: today) ?? today.addingTimeInterval(TimeInterval(dayCount) * 86_400)
        return today..<end
    }

    /// `dayCount` days from today, each with its meetings that are not over: timed, not cancelled, not declined, in
    /// an included calendar, in the order the card picks them (`NextMeetingSelector.ordered`). A meeting still running
    /// from an earlier day is under today. All-day events, with the same filters, go under every day they cover.
    public static func make(
        events: [CalendarEvent], now: Date, excludedCalendars: Set<String> = [],
        calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent
    ) -> [AgendaDay] {
        let window = window(now: now, calendar: calendar)
        let meetings = NextMeetingSelector.ordered(events.filter {
            !$0.isAllDay && !$0.isCancelled && !$0.isDeclined && !excludedCalendars.contains($0.calendarID)
                && $0.end > now && $0.end > $0.start && $0.start < window.upperBound
        })
        let allDay = events
            .filter {
                $0.isAllDay && !$0.isCancelled && !$0.isDeclined && !excludedCalendars.contains($0.calendarID)
                    && $0.end > $0.start
            }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        var day = window.lowerBound
        var days: [AgendaDay] = []
        for index in 0..<dayCount {
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? window.upperBound
            let own = meetings.filter { max($0.start, window.lowerBound) >= day && max($0.start, window.lowerBound) < next }
            days.append(AgendaDay(
                id: day, title: title(forDay: index, day: day, calendar: calendar, locale: locale),
                meetings: own.map { meeting($0, now: now, calendar: calendar, locale: locale) },
                emptyTitle: index == 0 ? "No more meetings" : "No meetings",
                allDay: allDay.filter { $0.start < next && $0.end > day }.map { allDayTitle($0.title) }
            ))
            day = next
        }
        return days
    }

    /// "Today", "Tomorrow", then the weekday ("Friday"): within three days it says which day, and it leaves the
    /// column's header room for the count.
    static func title(forDay index: Int, day: Date, calendar: Calendar, locale: Locale) -> String {
        switch index {
        case 0: return "Today"
        case 1: return "Tomorrow"
        default:
            var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide)
            style.timeZone = calendar.timeZone
            return day.formatted(style)
        }
    }

    static func allDayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }

    static func meeting(_ event: CalendarEvent, now: Date, calendar: Calendar, locale: Locale) -> AgendaMeeting {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        style.timeZone = calendar.timeZone
        let isNow = event.start <= now
        let time = isNow
            ? "Until \(event.end.formatted(style))"
            : "\(event.start.formatted(style)) \u{2013} \(event.end.formatted(style))"
        let link = event.link
        let place = MeetingNudge.place(event.location, provider: link?.provider) ?? link?.provider.label
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgendaMeeting(
            id: event.id, title: title.isEmpty ? "Meeting" : title,
            detail: [time, place].compactMap(\.self).joined(separator: " \u{00B7} "), link: link, isNow: isNow
        )
    }
}

/// What the Calendar module draws in the box it is given: its card in any Home box, its page on its own tab.
enum CalendarPanelFit: Equatable {
    case card, page

    init(_ size: HomeSize?) { self = size == nil ? .page : .card }
}

/// What the Calendar page says when it has no days to show. Pure.
enum CalendarPageCopy: Equatable {
    case empty, connect, denied

    init?(_ access: CalendarAccess, agenda: [AgendaDay]) {
        switch access {
        case .granted:
            guard agenda.allSatisfy(\.isEmpty) else { return nil }
            self = .empty
        case .notDetermined: self = .connect
        case .denied, .restricted, .writeOnly: self = .denied
        }
    }

    var symbol: String {
        switch self {
        case .empty, .connect: "calendar"
        case .denied: "lock"
        }
    }

    var title: String {
        switch self {
        case .empty: "No meetings in the next three days"
        case .connect: "Today and the next two days"
        case .denied: "Calendar access is off"
        }
    }

    var message: String {
        switch self {
        case .empty: "Choose which calendars show in Settings"
        case .connect: "Meetings a day to a column, with a join button for calls"
        case .denied: "Privacy & Security \u{203A} Calendars"
        }
    }

    /// The prompt's button; `nil` when there is nothing to press.
    var button: String? {
        switch self {
        case .empty: nil
        case .connect: "Connect calendar"
        case .denied: "Open System Settings"
        }
    }
}
