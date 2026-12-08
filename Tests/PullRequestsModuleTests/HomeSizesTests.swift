@testable import PullRequestsModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes Pull requests offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as set, which Foundation's `temporaryDirectory` no longer follows on macOS 26.
    static let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        .appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(PullRequestsModule.sample().homeSizes.minimums == [.small], "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = PullRequestsModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-pull-requests.png")) {
            AnyView(PullRequestsPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    /// The header counts the open pull requests over the scrolling rows, at every compact size.
    @Test func theHeaderCountsWhatIsOpen() {
        let module = PullRequestsModule.sample()
        let open = module.rows.filter { $0.group != .recentlyMerged }.count
        #expect(open < module.rows.count, "the sample has a merged row, which is not counted")
        #expect(PullRequestsBoxLayout.countText(module.homeRows) == "\(open)")
        #expect(PullRequestsBoxLayout.countText([]) == nil)
    }

    /// The widget leaves Recently merged out at every size; the tab keeps it.
    @Test func theWidgetLeavesMergedOutAndTheTabKeepsThem() {
        let module = PullRequestsModule.sample()
        #expect(module.sections.contains { $0.group == .recentlyMerged })
        #expect(module.rows.contains { $0.headline == .merged })
        #expect(!module.homeSections.contains { $0.group == .recentlyMerged })
        #expect(!module.homeRows.contains { $0.headline == .merged })
        #expect(module.homeRows == module.rows.filter { $0.group != .recentlyMerged })
    }

    /// With only merged pull requests, the widget says none are open while the tab lists the merges.
    @Test func aWidgetWithOnlyMergesSaysNoneAreOpen() {
        let merged = PullRequestRow(pullRequest: makePR(3), headline: .merged, isUnread: false)
        let sections = [PullRequestSection(group: .recentlyMerged, rows: [merged])]
        #expect(PullRequestBoard.homeSections(sections).isEmpty)
        #expect(PullRequestsPrompt(.ready, isEmpty: true, retry: nil)?.title == "No open pull requests")
    }

    /// The list scrolls, so it is not cut to what fits; at least one whole row shows before any scroll.
    @Test func everyOfferedSizeShowsAWholeRow() {
        for size in PullRequestsModule.sample().homeSizes.spans(upTo: HomeGrid.maximum) where HomeFit(size, fullIsPage: true) != .page {
            let layout = PullRequestsBoxLayout(size)
            #expect(CGFloat(layout.visibleRows) * PullRequestsBoxLayout.rowHeight <= layout.rowSpace, "\(size)")
        }
        #expect(PullRequestsBoxLayout(.small).visibleRows == 1 && PullRequestsBoxLayout(.tall).visibleRows == 3)
    }

    /// The wing's glyph lands on a row that shows before any scroll: the announced one if it does, else the first.
    @Test func theHeroShowsBeforeAnyScroll() {
        let rows = PullRequestsModule.sample().rows
        let tall = PullRequestsBoxLayout(.tall)
        #expect(rows.count > tall.visibleRows)
        #expect(tall.heroID(rows: rows, announced: nil) == rows.first?.id)
        #expect(tall.heroID(rows: rows, announced: rows[1].id) == rows[1].id)
        #expect(tall.heroID(rows: rows, announced: rows.last?.id) == rows.first?.id, "the last row is below the fold")
        #expect(PullRequestsBoxLayout(.small).heroID(rows: rows, announced: rows[1].id) == rows.first?.id)
        #expect(tall.heroID(rows: [], announced: "elsewhere") == nil)
    }

    /// Each state says what comes next; Settings only where the app can open them.
    @Test func thePromptOffersItsButtonWhereItCanRun() throws {
        #expect(PullRequestsPrompt(.ready, isEmpty: false, retry: nil) == nil)
        #expect(PullRequestsPrompt(.ready, isEmpty: true, retry: nil)?.title == "No open pull requests")
        #expect(PullRequestsPrompt(.loading, isEmpty: true, retry: nil)?.action == nil)
        let chosen = try #require(PullRequestsPrompt(.nothingChosen, isEmpty: true, retry: nil))
        #expect(chosen.action(canOpenSettings: true) == .openNicheSettings)
        #expect(chosen.action(canOpenSettings: false) == nil)
        #expect(PullRequestsPrompt(.ghMissing, isEmpty: true, retry: nil)?.action == .copy(command: "brew install gh"))
        #expect(PullRequestsPrompt(.signedOut, isEmpty: true, retry: nil)?.action == .copy(command: "gh auth login"))
        #expect(PullRequestsPrompt(.failed, isEmpty: true, retry: "Tries again in 4 min.")?.message == "Tries again in 4 min.")
    }

    /// The page in its states, for a person to look at.
    @Test(.enabled(if: ViewSnapshot.enabled)) func page() throws {
        let url = try ViewSnapshot.write(
            PullRequestsPage(module: PullRequestsModule.sample(), scrolls: false), size: PanelLayout.pageSize,
            to: Self.dir.appending(path: "pull-requests-page.png")
        )
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
