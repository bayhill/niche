import Darwin
import Foundation
import NotchCore
import Testing

/// Reads this test process only, and its parent: nobody else's.
@Suite struct SystemProcessTableTests {
    let table = SystemProcessTable()

    @Test func readsTheTestProcessItself() throws {
        let me = getpid()
        #expect(table.isAlive(me))
        #expect(table.parent(of: me) == getppid())
        #expect(table.startTime(of: me).map { $0 <= Date() } == true)
        #expect(table.executablePath(of: me)?.hasPrefix("/") == true)
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        #expect(table.workingDirectory(of: me).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == cwd)
        // The chain up from here ends at launchd, and starts with this process's parent.
        let chain = table.ancestry(of: me)
        #expect(chain[me] == getppid() && chain.count < 64)
    }

    @Test func noProcessNoAnswers() {
        for pid: Int32 in [0, -5] {
            #expect(!table.isAlive(pid))
            #expect(table.parent(of: pid) == nil && table.workingDirectory(of: pid) == nil && table.startTime(of: pid) == nil)
            #expect(table.tty(of: pid) == nil && table.executablePath(of: pid) == nil)
        }
    }

    /// The walk up the parents stops on a loop, whatever the table says.
    @Test func ancestryStopsOnALoop() {
        struct Loop: ProcessTableReading {
            func parent(of pid: Int32) -> Int32? { pid == 10 ? 11 : 10 }
            func workingDirectory(of pid: Int32) -> String? { nil }
            func isAlive(_ pid: Int32) -> Bool { true }
        }
        #expect(Loop().ancestry(of: 10) == [10: 11, 11: 10])
    }
}
