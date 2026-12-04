@testable import ClaudeAgentsModule
import Foundation
import NotchCore
import NotchCoreTesting
import Testing

/// The page: what each session's row says, and in what order.
@MainActor
@Suite struct PageTests {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func session(
        _ id: String, _ state: SessionState, ago: TimeInterval, cwd: String? = nil, entrypoint: Entrypoint = .cli, pid: Int32? = 1
    ) -> ClaudeSession {
        ClaudeSession(id: id, pid: pid, cwd: cwd ?? "/Users/dev/projects/\(id)", title: id, entrypoint: entrypoint, state: state,
                      since: now.addingTimeInterval(-ago), lastEvent: now.addingTimeInterval(-ago))
    }

    @Test func panelIsThePageOnItsOwnTabAndAtThePagesSize() {
        #expect(ClaudePanelFit(nil) == .page)
        #expect(ClaudePanelFit(.full) == .page, "3×2 is the page's size")
        for size in HomeSize.all where size != .full { #expect(ClaudePanelFit(size) == .card, "\(size)") }
    }

    @Test func everyOfferedSizeKeepsTheStartingOne() {
        let sizes = ClaudeAgentsModule.sample().homeSizes
        #expect(sizes.contains(.tall), "the starting Home puts Claude at 1×2")
        #expect(sizes.contains(.tower) && sizes.contains(.full))
    }

    @Test func aTowerShowsMoreWholeRowsThanATallBox() {
        let row: CGFloat = 36
        let tall = ClaudeAgentsModuleLayout.wholeCardRows(forHeight: PanelLayout.boxSize(for: .tall).height, rowHeight: row)
        let tower = ClaudeAgentsModuleLayout.wholeCardRows(forHeight: PanelLayout.boxSize(for: .tower).height, rowHeight: row)
        #expect(tower > tall)
    }

    @Test func theHeaderCountsOnlyTheSessionsThatWait() {
        let sessions = [
            Self.session("perm", .needsPermission(detail: "Bash"), ago: 10),
            Self.session("ask", .needsInput(detail: nil), ago: 20),
            Self.session("work", .working, ago: 30),
            Self.session("done", .finished(at: Self.now), ago: 40),
        ]
        #expect(SessionPresentation.waiting(in: sessions) == "2 waiting")
        #expect(SessionPresentation.waiting(in: Array(sessions.suffix(2))) == nil, "none waits: no caption")
        #expect(SessionCardContent.make(sessions: sessions, alerts: .on, limit: 1).waiting == "2 waiting",
                "the card counts every session, not only the rows it shows")
        let page = SessionPageContent.make(sessions: sessions, alerts: .on, home: nil)
        #expect(page.waiting == "2 waiting" && page.count == "4")
    }

    @Test func rowsSayWhereAndInWhichApp() {
        let content = SessionPageContent.make(sessions: [
            Self.session("niche", .needsPermission(detail: "Bash"), ago: 95, entrypoint: .vscode),
            Self.session("lanternfly", .working, ago: 380, cwd: "/Volumes/Work/lanternfly/", entrypoint: .desktop),
            Self.session("dotfiles", .idle(since: Self.now), ago: 3900, cwd: "/Users/dev", entrypoint: .unknown),
            Self.session("odd", .needsInput(detail: "Which branch?"), ago: 10, cwd: "", entrypoint: .other("zed")),
        ], alerts: .on, home: "/Users/dev/")
        let byID = Dictionary(uniqueKeysWithValues: content.rows.map { ($0.id, $0) })
        #expect(byID["niche"]?.place == "~/projects/niche \u{00B7} VS Code")
        #expect(byID["lanternfly"]?.place == "/Volumes/Work/lanternfly \u{00B7} Claude app")
        #expect(byID["dotfiles"]?.place == "~")
        #expect(byID["odd"]?.place == "zed")
        #expect(!content.showsEnableAlerts)
    }

    @Test func folderKeepsPathsOutsideHome() {
        #expect(SessionPageContent.folder("/Users/devops/app", home: "/Users/dev") == "/Users/devops/app")
        #expect(SessionPageContent.folder("/Users/dev/app", home: nil) == "/Users/dev/app")
        #expect(SessionPageContent.folder("/", home: "/Users/dev") == "/")
    }

    @Test func rowsNameTheAppFoundAboveTheSession() {
        let content = SessionPageContent.make(sessions: [
            Self.session("iterm", .working, ago: 5),
            Self.session("cursor", .working, ago: 5, entrypoint: .vscode),
            Self.session("plain", .working, ago: 5),
            Self.session("desktop", .working, ago: 5, entrypoint: .desktop),
        ], alerts: .on, home: "/Users/dev", apps: ["iterm": "iTerm", "cursor": "Cursor", "desktop": "Claude"])
        let byID = Dictionary(uniqueKeysWithValues: content.rows.map { ($0.id, $0.place) })
        #expect(byID["iterm"] == "~/projects/iterm \u{00B7} iTerm")
        #expect(byID["cursor"] == "~/projects/cursor \u{00B7} Cursor")
        #expect(byID["plain"] == "~/projects/plain \u{00B7} Terminal", "no app found: the entrypoint's name")
        #expect(byID["desktop"] == "~/projects/desktop \u{00B7} Claude app", "the desktop app is named by its entrypoint")
    }

    @Test func thePageShowsOnlyWholeRows() {
        // The page's list sits below the header in the card's padding: about 136 pt of the 184.
        #expect(ClaudeAgentsModuleLayout.wholePageRows(forHeight: 136) == 2)
        #expect(ClaudeAgentsModuleLayout.wholePageRows(forHeight: 20) == 1, "always at least one")
        for rows in 1...5 {
            let height = ClaudeAgentsModuleLayout.pageGridHeight(rows: rows)
            #expect(ClaudeAgentsModuleLayout.wholePageRows(forHeight: height) == rows)
            #expect(ClaudeAgentsModuleLayout.wholePageRows(forHeight: height - 1) == rows - 1 || rows == 1)
        }
    }

    @Test func countsTheSessionsBelowTheRowsInView() {
        #expect(ClaudeAgentsModuleLayout.moreBelow(sessions: 4, firstRow: 0, rowsInView: 2) == nil)
        #expect(ClaudeAgentsModuleLayout.moreBelow(sessions: 5, firstRow: 0, rowsInView: 2) == "1 more session below")
        #expect(ClaudeAgentsModuleLayout.moreBelow(sessions: 12, firstRow: 0, rowsInView: 2) == "8 more sessions below")
        #expect(ClaudeAgentsModuleLayout.moreBelow(sessions: 12, firstRow: 3, rowsInView: 2) == "2 more sessions below")
        #expect(ClaudeAgentsModuleLayout.moreBelow(sessions: 12, firstRow: 4, rowsInView: 2) == nil, "scrolled to the end")
    }

    @Test func ordersAsTheCardDoesAndOffersAlertsOnlyWithSessions() {
        let sessions = [
            Self.session("working", .working, ago: 30),
            Self.session("waiting", .needsPermission(detail: nil), ago: 200),
            Self.session("done", .finished(at: Self.now.addingTimeInterval(-40)), ago: 40),
        ]
        let content = SessionPageContent.make(sessions: sessions, alerts: .off, home: nil)
        #expect(content.rows.map(\.id) == SessionCardContent.make(sessions: sessions, alerts: .off, limit: .max).rows.map(\.id))
        #expect(content.showsEnableAlerts)
        let empty = SessionPageContent.make(sessions: [], alerts: .off, home: nil)
        #expect(empty.rows.isEmpty && empty.count == nil && !empty.showsEnableAlerts)
    }
}
