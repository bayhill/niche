import AppKit
import ApplicationServices
import Foundation

/// Brings the window hosting a session (a VS Code window, a Terminal window, ...) to the front, or failing that its app.
@MainActor
public protocol SessionActivating: AnyObject {
    /// Returns whether a window or an app was found and asked to come forward. `extensionSession` is the session id
    /// of a session running in the editor extension's own tab (entrypoint `claude-vscode`), else `nil`.
    @discardableResult func activateHost(ofProcess pid: Int32, cwd: String, extensionSession: String?) -> Bool
}

public enum ProcessAncestry {
    /// Walks from `pid` up through its parents and returns the first one `isApp` accepts. Stops at launchd,
    /// on a loop, or after `maxDepth` steps.
    public static func hostApp(of pid: Int32, inspector: any ProcessInspecting, maxDepth: Int = 64, isApp: (Int32) -> Bool) -> Int32? {
        var current: Int32? = pid
        var seen: Set<Int32> = []
        while let p = current, p > 1, seen.count < maxDepth, seen.insert(p).inserted {
            if isApp(p) { return p }
            current = inspector.parent(of: p)
        }
        return nil
    }
}

/// What the activator needs from the window server and Launch Services; faked in tests. All of it answers at once.
@MainActor
public protocol HostWindowSystem: AnyObject {
    /// A regular (Dock) app, not a helper or background process.
    func isRegularApp(_ pid: Int32) -> Bool
    func bundleURL(of pid: Int32) -> URL?
    func bundleIdentifier(of pid: Int32) -> String?
    /// Whether something accepts a connection on 127.0.0.1 at `port`.
    func isListening(port: UInt16) -> Bool
    /// The pid of the app macOS has in front.
    func frontmostApp() -> Int32?
    /// Asks the app to open `folder`; an editor that already shows it focuses that window, some time later.
    func open(folder: URL, withApplicationAt app: URL)
    /// Hands a URL to the app registered for its scheme.
    func open(url: URL)
    /// Brings the whole app forward.
    func activate(_ pid: Int32) -> Bool
}

/// Accessibility, used only once the user has granted it. Its calls can wait on another app, so the activator
/// makes them off the main actor.
public protocol WindowAccessibility: Sendable {
    /// `AXIsProcessTrusted()`, which never prompts.
    var isTrusted: Bool { get }
    /// Raises the window `pick` chooses from the app's window titles (front to back) and makes it main.
    func raiseWindow(of pid: Int32, pick: @Sendable ([String?]) -> Int?) -> Bool
    /// The title of the app's focused window.
    func focusedWindowTitle(of pid: Int32) -> String?
}

/// Finds the session's own window where that is possible without asking for anything, and otherwise its app.
///
/// 1. Editors with the Claude Code extension (VS Code, Cursor, ...) list each window's folder in
///    `~/.claude/ide/<port>.lock`. When a live lock of the host app proves a window has the session's folder open,
///    the folder is handed to the app, which focuses that window. Nothing is opened that is not already open.
/// 2. Terminal and iTerm, once the user has allowed Niche to control them (Settings, never asked by a click): the
///    tab whose tty is the session's controlling terminal is selected and its window brought to the front.
/// 3. If the user has granted Accessibility, the one window whose title names the folder is raised.
/// 4. Otherwise the app is activated.
///
/// After 1 or 3, a session running in the extension's tab is revealed through the extension's link
/// (`vscode://anthropic.claude-code/open?session=<id>`), which the editor hands to its frontmost window. The link
/// waits until that window is confirmed in front (the app frontmost, and with Accessibility the focused window's
/// title naming the folder) and is dropped if that takes longer than `confirmPolls` × `pollInterval`. Never after 4:
/// an unknown window would open the session again in a new tab.
@MainActor
public final class HostAppActivator: SessionActivating {
    private let inspector: any ProcessInspecting
    private let locks: IDELockReader?
    private let system: any HostWindowSystem
    private let accessibility: any WindowAccessibility
    private let automation: any TerminalAutomation
    private let pause: @Sendable (Duration) async -> Void
    let pollInterval: Duration = .milliseconds(50)
    let confirmPolls = 20
    /// Without Accessibility only the app can be confirmed; this gives the editor time to focus the window too.
    let settle: Duration = .milliseconds(200)
    /// The raise and link of the latest click; a new click cancels it. Exposed for tests.
    private(set) var pending: Task<Void, Never>?
    private let git: (String) -> WindowTarget.GitEntry

    public init(
        inspector: any ProcessInspecting = SystemProcessInspector(), locks: IDELockReader? = nil,
        system: (any HostWindowSystem)? = nil, accessibility: (any WindowAccessibility)? = nil,
        automation: (any TerminalAutomation)? = nil,
        pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        git: @escaping (String) -> WindowTarget.GitEntry = WindowTarget.gitEntry
    ) {
        self.git = git
        self.inspector = inspector; self.locks = locks; self.system = system ?? LiveHostWindowSystem()
        self.accessibility = accessibility ?? LiveWindowAccessibility(); self.pause = pause
        self.automation = automation ?? LiveTerminalAutomation()
    }

    @discardableResult
    public func activateHost(ofProcess pid: Int32, cwd: String, extensionSession: String?) -> Bool {
        pending?.cancel()
        pending = nil
        let system = self.system
        guard let host = ProcessAncestry.hostApp(of: pid, inspector: inspector, isApp: { system.isRegularApp($0) }) else { return false }
        var folder: String?
        if let locks, !cwd.isEmpty {
            let open = locks.read()
            func window(for path: String) -> String? {
                WindowTarget.editorFolder(cwd: path, hostPID: host, locks: open, isListening: { system.isListening(port: $0) })
            }
            // A session that moved into a worktree of the project: the window of the project it belongs to.
            folder = window(for: cwd) ?? WindowTarget.mainCheckout(of: cwd, git: git).flatMap(window(for:))
        }
        let link = extensionSession.flatMap { ExtensionLink.url(bundleID: system.bundleIdentifier(of: host), sessionID: $0) }
        if let folder, let app = system.bundleURL(of: host) {
            system.open(folder: URL(filePath: folder, directoryHint: .isDirectory), withApplicationAt: app)
            if let link { pending = Task { await self.reveal(link, host: host, folder: folder) } }
            return true
        }
        if let terminal = TerminalApp(bundleID: system.bundleIdentifier(of: host)),
           let tty = inspector.tty(of: pid), TerminalScript.isValidTTY(tty) {
            let automation = self.automation
            pending = Task {
                let allowed = await Task.detached { automation.permission(for: terminal) == .granted }.value
                let selected = allowed && !Task.isCancelled ? await automation.select(tty: tty, in: terminal) : false
                guard !selected, !Task.isCancelled else { return }
                await self.raiseOrActivate(host, cwd: cwd, link: nil)
            }
            return true
        }
        guard !cwd.isEmpty, accessibility.isTrusted else { return system.activate(host) }
        pending = Task { await self.raiseOrActivate(host, cwd: cwd, link: link) }
        return true
    }

    /// Raises the window titled with the folder when Accessibility is granted, then activates the app.
    private func raiseOrActivate(_ host: Int32, cwd: String, link: URL?) async {
        let accessibility = self.accessibility
        var raised = false
        if !cwd.isEmpty, accessibility.isTrusted {
            raised = await Task.detached {
                accessibility.raiseWindow(of: host) { WindowTarget.windowIndex(titles: $0, folder: cwd) }
            }.value
        }
        guard !Task.isCancelled else { return }
        _ = system.activate(host)
        if raised, let link { await reveal(link, host: host, folder: cwd) }
    }

    /// Opens `link` once the window for `folder` is confirmed in front; drops it otherwise.
    private func reveal(_ link: URL, host: Int32, folder: String) async {
        let accessibility = self.accessibility
        let trusted = accessibility.isTrusted
        for _ in 0..<confirmPolls {
            if Task.isCancelled { return }
            if system.frontmostApp() == host {
                if trusted {
                    let title = await Task.detached { accessibility.focusedWindowTitle(of: host) }.value
                    if Task.isCancelled { return }
                    if WindowTarget.windowIndex(titles: [title], folder: folder) == 0 { system.open(url: link); return }
                } else {
                    await pause(settle)
                    if !Task.isCancelled, system.frontmostApp() == host { system.open(url: link) }
                    return
                }
            }
            await pause(pollInterval)
        }
    }
}

/// The real window system. Asks for nothing.
@MainActor
public final class LiveHostWindowSystem: HostWindowSystem {
    public init() {}

    public func isRegularApp(_ pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    public func bundleURL(of pid: Int32) -> URL? { NSRunningApplication(processIdentifier: pid)?.bundleURL }

    public func bundleIdentifier(of pid: Int32) -> String? { NSRunningApplication(processIdentifier: pid)?.bundleIdentifier }

    public func isListening(port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        // A loopback connect is answered at once, accepted or refused; nothing is sent before closing.
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    public func frontmostApp() -> Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    public func open(folder: URL, withApplicationAt app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: configuration)
    }

    public func open(url: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration)
    }

    public func activate(_ pid: Int32) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if app.activate() { return true }
        // Activation from a non-active app can be refused; asking Launch Services to open it brings it forward.
        if let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        }
        return false
    }
}

/// The real Accessibility calls. Each element gets its own short messaging timeout (an element made from another
/// does not inherit it), so a busy app costs at most a few half-seconds, always off the main actor.
public struct LiveWindowAccessibility: WindowAccessibility {
    static let timeout: Float = 0.5

    public init() {}

    public var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows macOS's own Accessibility alert, which leads to System Settings. Only from an explicit button.
    public static func requestTrust() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    public func raiseWindow(of pid: Int32, pick: @Sendable ([String?]) -> Int?) -> Bool {
        let windows = windows(of: pid)
        guard let index = pick(windows.map { string($0, kAXTitleAttribute) }), windows.indices.contains(index) else { return false }
        let window = windows[index]
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, true as CFBoolean)
        return AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }

    public func focusedWindowTitle(of pid: Int32) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let app = element(AXUIElementCreateApplication(pid))
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let window = value, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return string(window as! AXUIElement, kAXTitleAttribute)  // type checked on the line above
    }

    private func windows(of pid: Int32) -> [AXUIElement] {
        guard AXIsProcessTrusted() else { return [] }
        let app = element(AXUIElementCreateApplication(pid))
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func element(_ element: AXUIElement) -> AXUIElement {
        AXUIElementSetMessagingTimeout(element, Self.timeout)
        return element
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self.element(element), attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
