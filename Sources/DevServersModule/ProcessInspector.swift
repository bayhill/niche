import Darwin
import Foundation
import NotchCore

/// What the kernel says about a running process.
public struct ProcessDetails: Sendable, Hashable {
    public var executablePath: String?
    public var workingDirectory: String?
    public var startTime: ProcessStartTime?

    public init(executablePath: String? = nil, workingDirectory: String? = nil, startTime: ProcessStartTime? = nil) {
        self.executablePath = executablePath; self.workingDirectory = workingDirectory; self.startTime = startTime
    }
}

/// Looks up a process by pid. Injected so tests never read real processes.
public protocol ProcessInspecting: Sendable {
    /// `nil` when the process is gone or belongs to someone else. Fast and synchronous; called off the main actor.
    func details(of pid: Int32) -> ProcessDetails?
}

/// The executable and the working directory from NotchCore's `SystemProcessTable`; the start time from
/// `proc_pidinfo`, which answers only for the user's own processes. Works without any permission.
public struct LibprocInspector: ProcessInspecting {
    private let table = SystemProcessTable()

    public init() {}

    public func details(of pid: Int32) -> ProcessDetails? {
        guard pid > 0 else { return nil }
        let start = startTime(of: pid)
        let executable = table.executablePath(of: pid)
        let directory = table.workingDirectory(of: pid)
        guard start != nil || executable != nil || directory != nil else { return nil }
        return ProcessDetails(executablePath: executable, workingDirectory: directory, startTime: start)
    }

    private func startTime(of pid: Int32) -> ProcessStartTime? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessStartTime(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
    }
}
