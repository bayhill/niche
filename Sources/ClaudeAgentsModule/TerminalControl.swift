import AppKit
import Foundation
import Synchronization

/// Terminal apps whose windows and tabs can be picked by tty over Apple Events.
public enum TerminalApp: String, Sendable, CaseIterable, Identifiable {
    case terminal = "com.apple.Terminal"
    case iTerm = "com.googlecode.iterm2"

    public var id: String { rawValue }
    public var bundleID: String { rawValue }
    public var name: String {
        switch self {
        case .terminal: "Terminal"
        case .iTerm: "iTerm"
        }
    }

    public init?(bundleID: String?) {
        guard let bundleID, let app = TerminalApp(rawValue: bundleID) else { return nil }
        self = app
    }

    /// The terminal app an `NSWorkspace` launch or quit notification is about, if it is about one.
    init?(notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        self.init(bundleID: app?.bundleIdentifier)
    }
}

/// Whether Niche may send Apple Events to an app, as macOS reports it without asking.
public enum AutomationPermission: Sendable, Equatable {
    case granted, denied, notAsked
    /// The app is not running, so macOS cannot say.
    case unknown
}

/// What Settings shows beside a terminal app under "Opening a session".
enum TerminalControlRow: Equatable {
    case allowed
    case turnedOff
    /// Niche may ask: the Allow button.
    case canAsk
    /// The app is not running, so macOS cannot say whether Niche may control it, nor ask.
    case appNotOpen
    /// Not read yet: nothing, rather than a line that may be wrong a moment later.
    case reading

    init(_ permission: AutomationPermission?) {
        switch permission {
        case .granted?: self = .allowed
        case .denied?: self = .turnedOff
        case .notAsked?: self = .canAsk
        case .unknown?: self = .appNotOpen
        case nil: self = .reading
        }
    }

    /// The secondary line beside the app; `nil` where there is a label, a button or nothing.
    func note(app: String) -> String? {
        switch self {
        case .turnedOff: "Turned off in System Settings \u{203A} Privacy & Security \u{203A} Automation"
        case .appNotOpen: "Checked while \(app) is open"
        case .allowed, .canAsk, .reading: nil
        }
    }
}

public enum TerminalScript {
    /// The only shape a tty may have before it goes into a script.
    static func isValidTTY(_ tty: String) -> Bool {
        tty.wholeMatch(of: /\/dev\/ttys[0-9]{1,4}/) != nil
    }

    /// AppleScript that selects the tab (iTerm: the session) on `tty`, brings its window to the front and activates
    /// the app, returning true; false when no tab has it. `nil` for anything but a well-formed tty.
    public static func select(tty: String, in app: TerminalApp) -> String? {
        guard isValidTTY(tty) else { return nil }
        switch app {
        case .terminal:
            return """
            tell application id "com.apple.Terminal"
                with timeout of 1 second
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is "\(tty)" then
                                set selected of t to true
                                set index of w to 1
                                set frontmost of w to true
                                activate
                                return true
                            end if
                        end repeat
                    end repeat
                end timeout
            end tell
            return false
            """
        case .iTerm:
            return """
            tell application id "com.googlecode.iterm2"
                with timeout of 1 second
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is "\(tty)" then
                                    select w
                                    select t
                                    select s
                                    activate
                                    return true
                                end if
                            end repeat
                        end repeat
                    end repeat
                end timeout
            end tell
            return false
            """
        }
    }
}

/// Apple Events to terminal apps; faked in tests. Every call may wait on the other app: call it off the main actor.
public protocol TerminalAutomation: Sendable {
    /// What macOS has recorded, without asking.
    func permission(for app: TerminalApp) -> AutomationPermission
    /// Runs a script from `TerminalScript`; true when it reports that it found the tab.
    func run(_ script: String) -> Bool
    /// Shows macOS's Automation alert for `app` if it has not been answered. Only from a Settings button.
    func requestPermission(for app: TerminalApp) -> AutomationPermission
}

public struct LiveTerminalAutomation: TerminalAutomation {
    /// NSAppleScript is not safe to run concurrently; one script at a time.
    private static let lock = Mutex(())

    public init() {}

    public func permission(for app: TerminalApp) -> AutomationPermission { determine(app, ask: false) }

    public func requestPermission(for app: TerminalApp) -> AutomationPermission { determine(app, ask: true) }

    public func run(_ script: String) -> Bool {
        Self.lock.withLock { _ in
            guard let compiled = NSAppleScript(source: script) else { return false }
            var error: NSDictionary?
            let result = compiled.executeAndReturnError(&error)
            return error == nil && result.booleanValue
        }
    }

    private func determine(_ app: TerminalApp, ask: Bool) -> AutomationPermission {
        let target = NSAppleEventDescriptor(bundleIdentifier: app.bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        default: return .unknown  // procNotFound: the app is not running
        }
    }
}
