@testable import CalendarModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// Writes the card and the page in each state to $TMPDIR/niche-snapshots for visual review.
@MainActor
@Suite struct SnapshotTests {
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func cards() throws {
        let now = Date.now
        func module(_ source: SampleEventSource) -> CalendarModule {
            let m = CalendarModule(source: source, now: { now }, openURL: { _ in })
            m.refresh()
            return m
        }
        let inProgress = SampleEventSource(events: [
            CalendarEvent(id: "now", title: "Quarterly planning with the whole product group", start: now.addingTimeInterval(-60),
                          end: now.addingTimeInterval(3600), url: URL(string: "https://acme.zoom.us/j/812345678")),
        ])
        let plain = SampleEventSource(events: [
            CalendarEvent(id: "lunch", title: "Lunch with Sam", start: now.addingTimeInterval(3 * 3600), end: now.addingTimeInterval(4 * 3600)),
        ])
        let cases: [(String, CalendarModule)] = [
            ("calendar-next", .sample()),
            ("calendar-now", module(inProgress)),
            ("calendar-nolink", module(plain)),
            ("calendar-empty", module(SampleEventSource())),
            ("calendar-connect", module(SampleEventSource(access: .notDetermined))),
            ("calendar-denied", module(SampleEventSource(access: .denied))),
        ]
        for (name, module) in cases {
            let url = try ViewSnapshot.write(module: module, to: Self.dir.appending(path: "\(name).png"))
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        print("snapshots in \(Self.dir.path)")
    }

    /// Three days of meetings, today's first one running, as the page shows them at 10:00 today.
    @Test func pages() throws {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: .now)
        func at(_ day: Int, _ hour: Double) -> Date {
            calendar.date(byAdding: .day, value: day, to: today)!.addingTimeInterval(hour * 3600)
        }
        let now = at(0, 10)
        let teams = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_ZDk4%40thread.v2/0"
        let meet = URL(string: "https://meet.google.com/abc-defg-hij")
        let zoom = URL(string: "https://acme.zoom.us/j/812345678")
        let busy = SampleEventSource(events: [
            CalendarEvent(id: "standup", title: "Stand-up", start: at(0, 9.75), end: at(0, 10.25), url: meet),
            CalendarEvent(id: "review", title: "Design review", start: at(0, 10.5), end: at(0, 11.5),
                          location: "Microsoft Teams Meeting", notes: "Join <\(teams)>"),
            CalendarEvent(id: "lunch", title: "Lunch with Sam", start: at(0, 12), end: at(0, 13), location: "Café Pascal"),
            CalendarEvent(id: "planning", title: "Quarterly planning with the whole product group", start: at(0, 14), end: at(0, 16),
                          location: "Room 4; Microsoft Teams Meeting", notes: "Join <\(teams)>"),
            CalendarEvent(id: "one-to-one", title: "One-to-one", start: at(0, 16.5), end: at(0, 17), url: zoom),
            CalendarEvent(id: "retro", title: "Sprint retro", start: at(0, 17), end: at(0, 17.75), url: meet),
            CalendarEvent(id: "sync", title: "Weekly sync", start: at(1, 9), end: at(1, 9.5), url: meet),
            CalendarEvent(id: "dentist", title: "Dentist", start: at(1, 15), end: at(1, 16), location: "Sveavägen 12"),
            CalendarEvent(id: "focus", title: "Focus", start: at(1, 0), end: at(2, 0), isAllDay: true),
        ])
        let quiet = SampleEventSource(events: [
            CalendarEvent(id: "sync", title: "Weekly sync", start: at(2, 9), end: at(2, 9.5), url: meet),
        ])
        let long = SampleEventSource(events: [
            CalendarEvent(id: "workshop", title: "Cross-team roadmap workshop for the spring release and beyond",
                          start: at(0, 10.5), end: at(0, 12),
                          location: "Conference room Kungsholmen, fourth floor, Hantverkargatan 25, Stockholm",
                          notes: "Join <\(teams)>"),
            CalendarEvent(id: "offsite", title: "Company offsite at the archipelago conference centre", start: at(0, 0),
                          end: at(2, 0), isAllDay: true),
            CalendarEvent(id: "visit", title: "Supplier visit with the procurement and quality assurance teams",
                          start: at(1, 13), end: at(1, 15), location: "Reception, Building C, Torsplan 8, Solna"),
        ])
        let allDayOnly = SampleEventSource(events: [
            CalendarEvent(id: "holiday", title: "Lucia", start: at(0, 0), end: at(1, 0), isAllDay: true),
            CalendarEvent(id: "trip", title: "Trip to Gothenburg", start: at(1, 0), end: at(3, 0), isAllDay: true),
            CalendarEvent(id: "birthday", title: "Anna\u{2019}s birthday", start: at(1, 0), end: at(2, 0), isAllDay: true),
            CalendarEvent(id: "leave", title: "Parental leave", start: at(1, 0), end: at(2, 0), isAllDay: true),
        ])
        func module(_ source: SampleEventSource) -> CalendarModule {
            let m = CalendarModule(source: source, now: { now }, openURL: { _ in })
            m.refresh()
            return m
        }
        let cases: [(String, CalendarModule)] = [
            ("calendar-page-days", module(busy)),
            ("calendar-page-quiet", module(quiet)),
            ("calendar-page-long", module(long)),
            ("calendar-page-allday", module(allDayOnly)),
            ("calendar-page-empty", module(SampleEventSource())),
            ("calendar-page-connect", module(SampleEventSource(access: .notDetermined))),
            ("calendar-page-denied", module(SampleEventSource(access: .denied))),
        ]
        for (name, module) in cases {
            let url = try ViewSnapshot.write(
                CalendarPanel(module: module, scrolls: false), size: PanelLayout.pageSize, to: Self.dir.appending(path: "\(name).png")
            )
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        #expect(module(busy).agenda.map(\.meetings.count) == [6, 2, 0])
        #expect(module(busy).agenda.map(\.allDay) == [[], ["Focus"], []])
        #expect(module(allDayOnly).agenda.map(\.allDay.count) == [1, 3, 1])
        print("snapshots in \(Self.dir.path)")
    }
}
