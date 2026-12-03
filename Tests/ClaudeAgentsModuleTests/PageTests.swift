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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)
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
        let cases: [(String, ClaudeAgentsModule)] = [
            ("claude-page-sample", .sample()),
            ("claude-page-many", ClaudeAgentsModule(sampleSessions: many, now: now, hookStatus: .installed)),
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
