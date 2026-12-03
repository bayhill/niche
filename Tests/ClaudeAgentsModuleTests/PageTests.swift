@testable import ClaudeAgentsModule
import AppKit
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The page: what each session's row says, in what order, and snapshots of it in $TMPDIR/niche-snapshots.
@MainActor
@Suite struct PageTests {
    static let dir = snapshotTemp.appending(path: "niche-snapshots", directoryHint: .isDirectory)
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func session(
        _ id: String, _ state: SessionState, ago: TimeInterval, cwd: String? = nil, entrypoint: Entrypoint = .cli, pid: Int32? = 1
    ) -> ClaudeSession {
        ClaudeSession(id: id, pid: pid, cwd: cwd ?? "/Users/dev/projects/\(id)", title: id, entrypoint: entrypoint, state: state,
                      since: now.addingTimeInterval(-ago), lastEvent: now.addingTimeInterval(-ago))
    }

    @Test func panelIsThePageOnlyOnItsOwnTab() {
        #expect(ClaudePanelFit(nil) == .page)
        for size in HomeSize.all { #expect(ClaudePanelFit(size) == .card) }
    }

    @Test func rowsSayWhatWhereAndInWhichApp() {
        let content = SessionPageContent.make(sessions: [
            Self.session("niche", .needsPermission(detail: "Bash"), ago: 95, entrypoint: .vscode),
            Self.session("lanternfly", .working, ago: 380, cwd: "/Volumes/Work/lanternfly/", entrypoint: .desktop),
            Self.session("dotfiles", .idle(since: Self.now), ago: 3900, cwd: "/Users/dev", entrypoint: .unknown),
            Self.session("odd", .needsInput(detail: "Which branch?"), ago: 10, cwd: "", entrypoint: .other("zed")),
        ], alerts: .on, home: "/Users/dev/")
        let byID = Dictionary(uniqueKeysWithValues: content.rows.map { ($0.id, $0) })
        #expect(byID["niche"]?.state == "Asking permission to use Bash")
        #expect(byID["niche"]?.place == "~/projects/niche \u{00B7} VS Code")
        #expect(byID["lanternfly"]?.state == "Working")
        #expect(byID["lanternfly"]?.place == "/Volumes/Work/lanternfly \u{00B7} Claude app")
        #expect(byID["dotfiles"]?.place == "~")
        #expect(byID["odd"]?.state == "Needs input: Which branch?" && byID["odd"]?.place == "zed")
        #expect(content.count == "4 sessions" && !content.showsEnableAlerts)
    }

    @Test func folderKeepsPathsOutsideHome() {
        #expect(SessionPageContent.folder("/Users/devops/app", home: "/Users/dev") == "/Users/devops/app")
        #expect(SessionPageContent.folder("/Users/dev/app", home: nil) == "/Users/dev/app")
        #expect(SessionPageContent.folder("/", home: "/Users/dev") == "/")
        #expect(SessionPageContent.host(.cli) == "Terminal")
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
        #expect(SessionPageContent.make(sessions: [sessions[0]], alerts: .on, home: nil).count == "1 session")
    }

    @Test func snapshots() throws {
        let now = Date()
        func s(_ id: String, _ state: SessionState, ago: TimeInterval, _ entry: Entrypoint = .cli, cwd: String? = nil) -> ClaudeSession {
            ClaudeSession(id: id, pid: 1, cwd: cwd ?? "/Users/dev/projects/\(id)", title: id, entrypoint: entry, state: state,
                          since: now.addingTimeInterval(-ago), lastEvent: now.addingTimeInterval(-ago))
        }
        let many = [
            s("niche", .needsPermission(detail: "Bash"), ago: 95),
            s("fix-login-redirect-after-oauth-callback", .needsInput(detail: "Which branch should the fix go on?"), ago: 400, .vscode),
            s("lanternfly", .working, ago: 380, .desktop),
            s("garden-clock", .finished(at: now.addingTimeInterval(-40)), ago: 40),
            s("dotfiles", .idle(since: now), ago: 3900, cwd: "/Users/dev/dotfiles"),
            s("a-very-deeply-nested-monorepo-package", .working, ago: 20, .vscode,
              cwd: "/Users/dev/projects/monorepo/packages/design-system/components/a-very-deeply-nested-monorepo-package"),
        ]
        let dozen = (1...12).map { i in
            s(i == 3 ? "refactor-the-registry-reader-to-share-one-process-table" : "session-\(i)",
              i.isMultiple(of: 4) ? .needsPermission(detail: "Edit") : .working, ago: TimeInterval(i * 70),
              i.isMultiple(of: 3) ? .vscode : .cli)
        }
        let apps = ["niche": "iTerm", "lanternfly": "Ghostty", "session-1": "Warp", "session-2": "iTerm", "session-3": "Cursor"]
        let cases: [(String, ClaudeAgentsModule)] = [
            ("claude-page-sample", .sample()),
            ("claude-page-many", ClaudeAgentsModule(sampleSessions: many, now: now, hookStatus: .installed, apps: apps)),
            ("claude-page-twelve", ClaudeAgentsModule(sampleSessions: dozen, now: now, hookStatus: .installed, apps: apps)),
            ("claude-page-one", ClaudeAgentsModule(sampleSessions: [s("lanternfly", .working, ago: 380)], now: now, hookStatus: .installed)),
            ("claude-page-empty", ClaudeAgentsModule(sampleSessions: [], now: now, hookStatus: .notInstalled)),
        ]
        for (name, module) in cases {
            let url = try ViewSnapshot.write(
                ClaudePanel(module: module, scrolls: false), size: PanelLayout.pageSize, to: Self.dir.appending(path: "\(name).png")
            )
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        print("snapshots in \(Self.dir.path)")
    }
}
