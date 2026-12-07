import Darwin
import Foundation

/// The process table, by pid: what modules need to know about other processes of this user. Injected so tests
/// never read real processes. Fast and synchronous; safe to call off the main actor.
public protocol ProcessTableReading: Sendable {
    /// The parent process id, or `nil` when the process is gone or has none.
    func parent(of pid: Int32) -> Int32?
    /// The working directory, or `nil` when the process is gone or belongs to someone else.
    func workingDirectory(of pid: Int32) -> String?
    /// The process exists and is not a zombie.
    func isAlive(_ pid: Int32) -> Bool
}

public extension ProcessTableReading {
    /// `pid → parent` for `pid` and its ancestors, up to launchd; stops on a loop or after 64 steps.
    func ancestry(of pid: Int32) -> [Int32: Int32] {
        var parents: [Int32: Int32] = [:]
        var current = pid
        while current > 1, parents[current] == nil, parents.count < 64, let parent = parent(of: current) {
            parents[current] = parent
            current = parent
        }
        return parents
    }
}

/// The kernel's process table through its public interfaces: `sysctl(KERN_PROC_PID)` for the parent, the state,
/// the start time and the controlling terminal; `libproc` for the working directory and the executable. Needs no
/// permission for the user's own processes. Modules use this rather than a copy of their own.
public struct SystemProcessTable: ProcessTableReading {
    public init() {}

    private func info(_ pid: Int32) -> kinfo_proc? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }

    public func parent(of pid: Int32) -> Int32? {
        guard let ppid = info(pid)?.kp_eproc.e_ppid, ppid > 0 else { return nil }
        return ppid
    }

    public func isAlive(_ pid: Int32) -> Bool {
        guard let info = info(pid) else { return false }
        return info.kp_proc.p_stat != SZOMB
    }

    /// When the process started, or `nil` when no such process is running (a zombie counts as gone).
    public func startTime(of pid: Int32) -> Date? {
        guard let info = info(pid), info.kp_proc.p_stat != SZOMB else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
    }

    /// The controlling terminal, such as "/dev/ttys012", or `nil` when the process has none.
    public func tty(of pid: Int32) -> String? {
        guard let device = info(pid)?.kp_eproc.e_tdev, device != -1 else { return nil }
        // `devname_r`, not `devname`: that one returns a buffer every thread shares.
        var buffer = [CChar](repeating: 0, count: Int(MAXNAMLEN) + 1)
        guard devname_r(device, S_IFCHR, &buffer, Int32(buffer.count)) != nil else { return nil }
        let tty = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return tty.isEmpty || tty == "??" ? nil : "/dev/" + tty
    }

    public func workingDirectory(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// The executable's path, or `nil` when the process is gone or belongs to someone else.
    public func executablePath(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
