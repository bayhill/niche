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
    static let dir = FileManager.default.temporaryDirectory.appending(path: "niche-snapshots", directoryHint: .isDirectory)

    @Test func sizes() throws {
        let module = DevServersModule.sample()
        #expect(module.homeSizes == [.full, .small, .wide, .tall])
        #expect(module.homeSizes.contains { $0.area <= 2 })
        let url = try ViewSnapshot.writeSizes(offered: module.homeSizes, to: Self.dir.appending(path: "home-sizes-devServers.png")) {
            AnyView(DevServersPanel(module: module, scrolls: false))
        }
        #expect(FileManager.default.fileExists(atPath: url.path))
        print("snapshots in \(Self.dir.path)")
    }

    @Test func fits() {
        #expect(DevServersBoxFit(.small) == .small && DevServersBoxFit(.wide) == .strip && DevServersBoxFit(.tall) == .column)
        #expect(DevServersBoxFit.small.capacity == 2 && DevServersBoxFit.strip.capacity == 4 && DevServersBoxFit.column.capacity == 6)
    }

    @Test func linesShowAsManyAsFitAndCountTheRest() {
        let servers = Self.many(8)
        let all = DevServersBoxLines(servers: Array(servers.prefix(2)), capacity: 2)
        #expect(all.servers.map(\.port) == [3000, 3001] && all.countText == "2")
        let over = DevServersBoxLines(servers: Array(servers.prefix(3)), capacity: 2)
        #expect(over.servers.map(\.port) == [3000, 3001] && over.countText == "2 of 3")
        let column = DevServersBoxLines(servers: servers, capacity: 6)
        #expect(column.servers.count == 6 && column.countText == "6 of 8")
        #expect(DevServersBoxLines(servers: [], capacity: 2).servers.isEmpty)
    }

    @Test func messages() {
        #expect(DevServersBoxMessage(phase: .waiting, isEmpty: true) == nil)
        #expect(DevServersBoxMessage(phase: .listed, isEmpty: true) == DevServersBoxMessage.none)
        #expect(DevServersBoxMessage(phase: .failed, isEmpty: true) == .couldNotRead)
        // A failed refresh keeps the last listing on show.
        #expect(DevServersBoxMessage(phase: .failed, isEmpty: false) == nil)
        #expect(DevServersBoxMessage(phase: .listed, isEmpty: false) == nil)
    }

    /// Each compact layout in each state, one PNG per layout and state.
    @Test func compactLayouts() throws {
        let sample = DevServerSamples.servers
        let odd = [
            DevServer(pid: 9, port: 51_234, command: "postgres", hosts: ["*"]),
            DevServer(
                pid: 10, port: 4321, command: "node", executablePath: "/usr/local/bin/node",
                workingDirectory: "/Users/sample/Projects/a-project-folder-with-a-rather-long-name-indeed"
            ),
        ]
        let states: [(String, DevServersModule.Phase, [DevServer])] = [
            ("waiting", .waiting, []), ("failed", .failed, []), ("none", .listed, []), ("one", .listed, Array(sample.prefix(1))),
            ("sample", .listed, sample), ("odd", .listed, odd), ("overflow", .listed, Self.many(8)),
        ]
        for (fit, size) in [(DevServersBoxFit.small, HomeSize.small), (.strip, .wide), (.column, .tall)] {
            for (name, phase, servers) in states {
                try ViewSnapshot.write(
                    DevServersBoxContent(phase: phase, servers: servers, fit: fit, open: { _ in }),
                    size: PanelLayout.boxSize(for: size), to: Self.dir.appending(path: "devServers-\(fit)-\(name).png")
                )
            }
        }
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
