import AppKit
import Foundation

/// Names the app a session runs in, for the page's "where" line: the first regular app above its process.
@MainActor
public protocol HostAppNaming: AnyObject {
    /// "iTerm", "Ghostty", "VS Code"; `nil` when no app is found above `pid` (a session over ssh, or one whose
    /// process has gone).
    func appName(hosting pid: Int32) -> String?
}

/// What people call an app, from its bundle id where its own name says less ("Code" is VS Code, "iTerm2" is
/// iTerm), else the name it gives itself. Pure.
public enum HostAppName {
    /// Only apps whose own name is not the one people use; the rest name themselves ("Ghostty", "Warp", "Cursor").
    static let known: [String: String] = [
        "com.googlecode.iterm2": "iTerm",
        "com.microsoft.VSCode": "VS Code",
        "com.microsoft.VSCodeInsiders": "VS Code Insiders",
    ]

    /// `nil` when neither says anything.
    public static func display(bundleID: String?, localizedName: String?) -> String? {
        if let bundleID, let name = known[bundleID] { return name }
        let name = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }
}

/// Walks the process tree to the first regular (Dock) app and names it. Reads the process table and Launch
/// Services; asks for nothing. The module asks once per session.
@MainActor
public final class LiveHostAppNaming: HostAppNaming {
    /// What the walk learns about one process: whether it is a regular app, and if so its bundle id and name.
    public struct AppInfo: Sendable, Equatable {
        public var bundleID: String?
        public var name: String?
        public init(bundleID: String?, name: String?) { self.bundleID = bundleID; self.name = name }
    }

    private let inspector: any ProcessInspecting
    private let app: (Int32) -> AppInfo?

    /// - Parameter app: the regular app running as `pid`, or `nil` when `pid` is not one; injected for tests.
    public init(inspector: any ProcessInspecting = SystemProcessInspector(), app: ((Int32) -> AppInfo?)? = nil) {
        self.inspector = inspector
        self.app = app ?? { pid in
            guard let running = NSRunningApplication(processIdentifier: pid), running.activationPolicy == .regular else { return nil }
            return AppInfo(bundleID: running.bundleIdentifier, name: running.localizedName)
        }
    }

    public func appName(hosting pid: Int32) -> String? {
        let app = self.app
        return ProcessAncestry.hostApp(of: pid, inspector: inspector, isApp: { app($0) != nil })
            .flatMap(app).flatMap { HostAppName.display(bundleID: $0.bundleID, localizedName: $0.name) }
    }
}
