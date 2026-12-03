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
        // Two rows give a short list a second line each; a longer one, or a one-row box, one line.
        #expect(DevServersBoxFit.column.isDetailed(total: 1) && DevServersBoxFit.column.isDetailed(total: 3))
        #expect(!DevServersBoxFit.column.isDetailed(total: 4))
        #expect(!DevServersBoxFit.small.isDetailed(total: 1) && !DevServersBoxFit.strip.isDetailed(total: 1))
        #expect(DevServersBoxFit.column.showsMessage && !DevServersBoxFit.small.showsMessage && !DevServersBoxFit.strip.showsMessage)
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
        #expect(DevServersBoxMessage.none.title == "Start a dev server")
        #expect(DevServersBoxMessage.none.message == "Listening servers show here, by port.")
        #expect(DevServersBoxMessage.couldNotRead.title == "Servers could not be read")
        #expect(DevServersBoxMessage.couldNotRead.message == "Another try follows in a few seconds.")
        // Only a kept listing after a failure is marked stale.
        #expect(DevServersBoxMessage.isStale(phase: .failed, isEmpty: false))
        #expect(!DevServersBoxMessage.isStale(phase: .failed, isEmpty: true) && !DevServersBoxMessage.isStale(phase: .listed, isEmpty: false))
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
        let long = [
            DevServer(
                pid: 11, port: 49_152, command: "node", executablePath: "/usr/local/bin/node",
                workingDirectory: "/Users/sample/Projects/feature-checkout-redesign-with-new-totals", hosts: ["192.168.1.24"]
            ),
            DevServer(pid: 12, port: 8443, command: "com.docker.backend", hosts: ["*"]),
            DevServer(
                pid: 13, port: 5173, command: "node", executablePath: "/usr/local/bin/node",
                workingDirectory: "/Users/sample/Projects/storefront"
            ),
        ]
        let states: [(String, DevServersModule.Phase, [DevServer])] = [
            ("waiting", .waiting, []), ("failed", .failed, []), ("none", .listed, []), ("one", .listed, Array(sample.prefix(1))),
            ("sample", .listed, sample), ("odd", .listed, odd), ("long", .listed, long), ("overflow", .listed, Self.many(8)),
            ("stale", .failed, Array(sample.prefix(3))),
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
