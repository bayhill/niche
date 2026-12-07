import AppKit
import Foundation
import NotchCore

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
    /// The only shape a tty may have before it is handed to a script.
    static func isValidTTY(_ tty: String) -> Bool {
        tty.wholeMatch(of: /\/dev\/ttys[0-9]{1,4}/) != nil
    }

    /// AppleScript that selects the tab (iTerm: the session) on the tty it is given as its one argument, brings its
    /// window to the front and activates the app, returning true; false when no tab has it. The text is fixed: the
    /// tty never goes into it.
    static func select(in app: TerminalApp) -> String {
        switch app {
        case .terminal:
            """
            on run argv
                set wanted to item 1 of argv
                tell application id "com.apple.Terminal"
                    with timeout of 1 second
                        repeat with w in windows
                            repeat with t in tabs of w
                                if tty of t is wanted then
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
            end run
            """
        case .iTerm:
            """
            on run argv
                set wanted to item 1 of argv
                tell application id "com.googlecode.iterm2"
                    with timeout of 1 second
                        repeat with w in windows
                            repeat with t in tabs of w
                                repeat with s in sessions of t
                                    if tty of s is wanted then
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
            end run
            """
        }
    }
}

/// Apple Events to terminal apps; faked in tests.
public protocol TerminalAutomation: Sendable {
    /// What macOS has recorded, without asking. May wait on the other app: call it off the main actor.
    func permission(for app: TerminalApp) -> AutomationPermission
    /// Selects the tab on `tty` in `app` and brings it forward; true when the app reports that it found it.
    func select(tty: String, in app: TerminalApp) async -> Bool
    /// Shows macOS's Automation alert for `app` if it has not been answered. Only from a Settings button. May wait
    /// on the user: call it off the main actor.
    func requestPermission(for app: TerminalApp) -> AutomationPermission
}

public struct LiveTerminalAutomation: TerminalAutomation {
    private let scripts: any ScriptRunning

    /// - Parameter scripts: the whole script, every Apple event in its loop included, is stopped after 3 seconds.
    public init(scripts: any ScriptRunning = OsascriptRunner(timeout: .seconds(3))) {
        self.scripts = scripts
    }

    public func permission(for app: TerminalApp) -> AutomationPermission { determine(app, ask: false) }

    public func requestPermission(for app: TerminalApp) -> AutomationPermission { determine(app, ask: true) }

    /// Runs in `osascript`, a process of its own, with the tty as the script's argument and only once it is checked.
    public func select(tty: String, in app: TerminalApp) async -> Bool {
        guard TerminalScript.isValidTTY(tty) else { return false }
        let output = try? await scripts.run(TerminalScript.select(in: app), arguments: [tty]).get()
        return output?.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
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
