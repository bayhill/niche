@testable import DevServersModule
import Foundation
import NotchCore
import NotchCoreTesting
import SwiftUI
import Testing

/// The sizes DevServers offers on Home, and a sheet of its view at every size and on its own tab in
/// $TMPDIR/niche-snapshots for checking them.
@MainActor
@Suite struct HomeSizesTests {
    /// $TMPDIR as set, which Foundation's `temporaryDirectory` no longer follows on macOS 26.
    static let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
        .appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func theSmallestSizeIsSmall() {
        #expect(DevServersModule.sample().homeSizes.minimums.contains { $0.area <= 2 }, "every module fits beside others on Home")
    }

    /// The sheet, for a person to look at: written only with NICHE_SNAPSHOTS set (`ViewSnapshot.enabled`).
    @Test(.enabled(if: ViewSnapshot.enabled)) func sizes() throws {
        let module = DevServersModule.sample()
        let url = try ViewSnapshot.writeSizes(allowed: module.homeSizes, to: Self.dir.appending(path: "home-sizes-devServers.png")) {
            AnyView(DevServersPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func layouts() {
        let small = DevServersBoxLayout(.small), wide = DevServersBoxLayout(.wide), tall = DevServersBoxLayout(.tall)
        let large = DevServersBoxLayout(.large), tower = DevServersBoxLayout(.tower)
        #expect([small, wide, tall, large, tower].map(\.columns) == [1, 2, 1, 2, 1])
        #expect([small, wide, tall, large, tower].map(\.capacity) == [2, 4, 6, 12, 10])
        // Two rows or more give a short list a second line each; a longer one, or a one-row box, one line.
        #expect(tall.isDetailed(total: 1) && tall.isDetailed(total: 3) && !tall.isDetailed(total: 4))
        #expect(large.isDetailed(total: 6) && !large.isDetailed(total: 7))
        #expect(tower.isDetailed(total: 6) && !tower.isDetailed(total: 7))
        #expect(!small.isDetailed(total: 1) && !wide.isDetailed(total: 1))
        // A detailed 2×2 splits its servers three to a column, not six down the first.
        #expect(large.perColumn(total: 4) == 3 && large.perColumn(total: 8) == 6)
    }

    /// Every offered box holds its lines under the header: 16 pt of header, a 4 pt gap, 22 pt per line and 37 per
    /// detailed server, inside the card's 12 pt padding. The 1×1's second line takes 1 pt of that padding.
    /// The page's rows side by side: two on today's page and in a 3×2 box, three on a page or in a box four columns
    /// wide.
    @Test func thePageHasAColumnOfRowsForEachTheWidthHolds() {
        #expect(DevServersPage.columns(forWidth: PanelLayout.pageSize.width) == 2)
        #expect(DevServersPage.columns(forWidth: PanelLayout.boxSize(for: .full).width) == 2)
        #expect(DevServersPage.columns(forWidth: PanelLayout.pageSize(for: HomeGrid.maximum).width) == 3)
        #expect(DevServersPage.columns(forWidth: PanelLayout.boxSize(for: HomeGrid.maximum).width) == 3)
        #expect(DevServersPage.columns(forWidth: 0) == 1, "always at least one")
    }

    @Test func layoutsFitTheirBoxes() {
        let module = DevServersModule.sample()
        for size in module.homeSizes.spans(upTo: HomeGrid.maximum) where HomeFit(size, fullIsPage: true) != .page {
            let layout = DevServersBoxLayout(size)
            let room = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - 16 - Tokens.Spacing.xs
            #expect(CGFloat(layout.linesPerColumn) * 22 <= room + 1, "\(size)")
            #expect(CGFloat(layout.detailedPerColumn) * 37 <= room, "\(size)")
            #expect(CGFloat(layout.linesPerColumn + 1) * 22 > room + 1, "\(size) holds another line")
        }
    }

    @Test func linesShowAsManyAsFitAndCountTheRest() {
        let servers = Self.many(8)
        let all = DevServersBoxLines(servers: Array(servers.prefix(2)), capacity: 2)
        #expect(all.servers.map(\.port) == [3000, 3001] && all.countText == "2")
        let over = DevServersBoxLines(servers: Array(servers.prefix(3)), capacity: 2)
        #expect(over.servers.map(\.port) == [3000, 3001] && over.countText == "2 of 3")
        let column = DevServersBoxLines(servers: servers, capacity: DevServersBoxLayout(.tall).capacity)
        #expect(column.servers.count == 6 && column.countText == "6 of 8")
        #expect(DevServersBoxLines(servers: [], capacity: 2).servers.isEmpty)
    }

    @Test func messages() {
        #expect(DevServersMessage(phase: .waiting, isEmpty: true) == nil)
        #expect(DevServersMessage(phase: .listed, isEmpty: true) == DevServersMessage.none)
        #expect(DevServersMessage(phase: .failed, isEmpty: true) == .couldNotRead)
        // A failed refresh keeps the last listing on show.
        #expect(DevServersMessage(phase: .failed, isEmpty: false) == nil)
        #expect(DevServersMessage(phase: .listed, isEmpty: false) == nil)
        // Only a kept listing after a failure is marked stale.
        #expect(DevServersMessage.isStale(phase: .failed, isEmpty: false))
        #expect(!DevServersMessage.isStale(phase: .failed, isEmpty: true) && !DevServersMessage.isStale(phase: .listed, isEmpty: false))
    }

    private static func many(_ count: Int) -> [DevServer] {
        (0..<count).map { index in
            DevServer(
                pid: Int32(100 + index), port: 3000 + index, command: "node", executablePath: "/usr/local/bin/node",
                workingDirectory: "/Users/sample/Projects/project-\(index + 1)"
            )
        }
    }
}
