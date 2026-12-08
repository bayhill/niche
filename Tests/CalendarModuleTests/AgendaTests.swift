@testable import CalendarModule
import Foundation
import NotchCore
import Testing

/// The page's days: which meetings each holds, in what order, and what its header and rows say.
@Suite struct AgendaTests {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Stockholm")!
        return c
    }()
    static let locale = Locale(identifier: "en_GB")
    /// Wednesday 3 December 2025, 14:30 in Stockholm.
    static let now = calendar.date(from: DateComponents(year: 2025, month: 12, day: 3, hour: 14, minute: 30))!

    static func at(day: Int = 3, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2025, month: 12, day: day, hour: hour, minute: minute))!
    }

    static func event(
        _ id: String, _ start: Date, _ end: Date, calendarID: String = "work", allDay: Bool = false, cancelled: Bool = false,
        declined: Bool = false, url: URL? = nil, location: String? = nil, title: String? = nil
    ) -> CalendarEvent {
        CalendarEvent(id: id, calendarID: calendarID, title: title ?? id, start: start, end: end, isAllDay: allDay, isCancelled: cancelled,
                      isDeclined: declined, url: url, location: location)
    }

    func make(_ events: [CalendarEvent], excluded: Set<String> = []) -> [AgendaDay] {
        CalendarAgenda.make(events: events, now: Self.now, excludedCalendars: excluded, calendar: Self.calendar, locale: Self.locale)
    }

    @Test func threeDaysWithSentenceCaseTitles() {
        let days = make([])
        #expect(days.map(\.title) == ["Today", "Tomorrow", "Friday"])
        #expect(days.map(\.id) == [Self.at(0), Self.at(day: 4, 0), Self.at(day: 5, 0)])
        #expect(days.map(\.emptyTitle) == ["No more meetings", "No meetings", "No meetings"])
        #expect(days.allSatisfy { $0.count == nil })
    }

    @Test func windowRunsFromTodayToTheEndOfTheLastDay() {
        #expect(CalendarAgenda.window(now: Self.now, calendar: Self.calendar) == Self.at(0)..<Self.at(day: 6, 0))
    }

    @Test func groupsByStartDayAndKeepsWhatIsNotOver() {
        let days = make([
            Self.event("over", Self.at(9), Self.at(10)),
            Self.event("running-since-yesterday", Self.at(day: 2, 22), Self.at(15)),
            Self.event("later", Self.at(16), Self.at(17)),
            Self.event("tomorrow-late", Self.at(day: 4, 23, 30), Self.at(day: 5, 0, 30)),
            Self.event("friday", Self.at(day: 5, 9), Self.at(day: 5, 9, 30)),
            Self.event("saturday", Self.at(day: 6, 9), Self.at(day: 6, 10)),
        ])
        #expect(days[0].meetings.map(\.id) == ["running-since-yesterday", "later"])
        #expect(days[1].meetings.map(\.id) == ["tomorrow-late"])
        #expect(days[2].meetings.map(\.id) == ["friday"])
        #expect(days[0].count == "2 meetings" && days[1].count == "1 meeting")
    }

    @Test func leavesOutWhatTheCardLeavesOut() {
        let days = make([
            Self.event("all-day", Self.at(0), Self.at(day: 4, 0), allDay: true),
            Self.event("cancelled", Self.at(16), Self.at(17), cancelled: true),
            Self.event("declined", Self.at(16), Self.at(17), declined: true),
            Self.event("home", Self.at(16), Self.at(17), calendarID: "home"),
            Self.event("empty", Self.at(16), Self.at(16)),
            Self.event("kept", Self.at(16), Self.at(17)),
        ], excluded: ["home"])
        #expect(days.flatMap(\.meetings).map(\.id) == ["kept"])
    }

    @Test func allDayEventsGoUnderEveryDayTheyCoverAndAreNotCounted() {
        let days = make([
            Self.event("trip", Self.at(day: 2, 0), Self.at(day: 5, 0), allDay: true, title: "Trip"),
            Self.event("lucia", Self.at(day: 4, 0), Self.at(day: 4, 23, 59), allDay: true, title: " Lucia "),
            Self.event("after", Self.at(day: 6, 0), Self.at(day: 7, 0), allDay: true),
            Self.event("cancelled", Self.at(0), Self.at(day: 4, 0), allDay: true, cancelled: true),
            Self.event("declined", Self.at(0), Self.at(day: 4, 0), allDay: true, declined: true),
            Self.event("home", Self.at(0), Self.at(day: 4, 0), calendarID: "home", allDay: true),
            Self.event("blank", Self.at(day: 5, 0), Self.at(day: 6, 0), allDay: true, title: "  "),
        ], excluded: ["home"])
        #expect(days.map(\.allDay) == [["Trip"], ["Trip", "Lucia"], ["Untitled"]])
        #expect(days.allSatisfy { $0.meetings.isEmpty && $0.count == nil && !$0.isEmpty })
        #expect(days[0].allDayTitle == "All day \u{00B7} Trip" && days[0].allDayMore == nil)
        #expect(days[1].allDayTitle == "All day \u{00B7} Trip" && days[1].allDayMore == "+1")
    }

    @Test func pageSaysWhatToDoWhenItHasNoDays() {
        let none = make([])
        let allDay = make([Self.event("trip", Self.at(0), Self.at(day: 4, 0), allDay: true)])
        #expect(CalendarState(.granted, agenda: none, days: 3) == .empty)
        #expect(CalendarState(.granted, agenda: allDay, days: 3) == nil)
        // Two columns show their own "No meetings": "the next three days" would be wrong.
        #expect(CalendarState(.granted, agenda: none, days: 2) == nil)
        #expect(CalendarState(.notDetermined, agenda: [], days: 2) == .connect)
        #expect(CalendarState(access: .notDetermined) == .connect && CalendarState(access: .granted) == nil)
        for access in [CalendarAccess.denied, .restricted, .writeOnly] {
            #expect(CalendarState(access, agenda: [], days: 3) == .denied && CalendarState(access: access) == .denied)
        }
    }

    @Test func ordersAsTheCardDoes() {
        let zoom = URL(string: "https://acme.zoom.us/j/812345678")
        let days = make([
            Self.event("b-long", Self.at(16), Self.at(18)),
            Self.event("a-short", Self.at(16), Self.at(17)),
            Self.event("c-call", Self.at(16), Self.at(18), url: zoom),
            Self.event("first", Self.at(15), Self.at(16)),
        ])
        #expect(days[0].meetings.map(\.id) == ["first", "c-call", "a-short", "b-long"])
    }

    @Test func rowsSayTimePlaceAndService() {
        let zoom = URL(string: "https://acme.zoom.us/j/812345678")
        let days = make([
            Self.event("now", Self.at(14), Self.at(15), url: zoom),
            Self.event("room", Self.at(16), Self.at(16, 30), location: "Room 4; Microsoft Teams Meeting"),
            Self.event("plain", Self.at(day: 4, 9), Self.at(day: 4, 10), title: "  "),
        ])
        let now = days[0].meetings[0], room = days[0].meetings[1], plain = days[1].meetings[0]
        #expect(now.isNow && now.detail == "Until 15:00 \u{00B7} Zoom" && now.link?.provider == .zoom)
        #expect(!room.isNow && room.detail == "16:00 \u{2013} 16:30 \u{00B7} Room 4" && room.link == nil)
        #expect(plain.title == "Meeting")
        #expect(plain.detail == "9:00 \u{2013} 10:00")
    }

    @Test func layoutForEachSize() {
        #expect(CalendarLayout(nil) == .days(3))
        #expect(CalendarLayout(.full) == .days(3))
        #expect(CalendarLayout(.large) == .days(2))
        for size in [HomeSize.small, .wide, .banner] { #expect(CalendarLayout(size) == .next) }
        for size in [HomeSize.tall, .tower] { #expect(CalendarLayout(size) == .nextThenToday) }
    }

    @Test func columnShowsTodayAfterTheNextMeeting() {
        let days = make([
            Self.event("running", Self.at(13), Self.at(17)),
            Self.event("next", Self.at(15), Self.at(16)),
            Self.event("later", Self.at(16), Self.at(17)),
            Self.event("last", Self.at(18), Self.at(19)),
            Self.event("tomorrow", Self.at(day: 4, 9), Self.at(day: 4, 10)),
        ])
        #expect(CalendarColumn.later(agenda: days, next: "next").map(\.id) == ["later", "last"])
        #expect(CalendarColumn.later(agenda: days, next: "last").isEmpty)
        // The next meeting is tomorrow, or there is none: nothing follows it today.
        #expect(CalendarColumn.later(agenda: days, next: "tomorrow").isEmpty)
        #expect(CalendarColumn.later(agenda: days, next: nil).isEmpty)
    }

    @Test func columnRowsFitTheBox() {
        let inside = PanelLayout.boxSize(for: .tall).height - 2 * Tokens.Spacing.m
        #expect(CalendarColumn.rowLimit(height: inside) == 3)
        #expect(CalendarColumn.rowLimit(height: 40) == 0)
        let rows = (1...5).map { AgendaMeeting(id: "\($0)", title: "\($0)", detail: "", link: nil, isNow: false) }
        #expect(CalendarColumn.fit(Array(rows.prefix(3)), limit: 3).shown.count == 3)
        #expect(CalendarColumn.fit(Array(rows.prefix(3)), limit: 3).more == 0)
        // Over the limit, the last line says how many more instead of showing one.
        let over = CalendarColumn.fit(rows, limit: 3)
        #expect(over.shown.map(\.id) == ["1", "2"] && over.more == 3)
        #expect(CalendarColumn.fit(rows, limit: 0).shown.isEmpty)
    }
}
