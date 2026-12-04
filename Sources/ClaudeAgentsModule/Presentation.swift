import Foundation
import NotchCore

/// How a session is drawn: symbol, tint and the short state line. Shared by the card and the live activity.
public enum SessionPresentation {
    public static func symbol(for state: SessionState) -> String {
        switch state {
        case .needsPermission: "hand.raised.fill"
        case .needsInput: "questionmark.bubble.fill"
        case .working: "ellipsis.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .idle: "moon.zzz.fill"
        }
    }

    public static func tint(for state: SessionState) -> TintRole {
        switch state {
        case .needsPermission, .needsInput: .warning
        case .working: .accent
        case .finished: .success
        case .idle: .secondary
        }
    }

    public static func stateLine(for state: SessionState) -> String {
        switch state {
        case .needsPermission: "Needs permission"
        case .needsInput: "Needs input"
        case .working: "Working"
        case .finished: "Done"
        case .idle: "Idle"
        }
    }

    /// Longer description for tooltips and accessibility: names the tool or the question when known.
    public static func detailLine(for state: SessionState) -> String {
        switch state {
        case .needsPermission(let tool?): "Asking permission to use \(tool)"
        case .needsInput(let detail?): "Needs input: \(detail)"
        default: stateLine(for: state)
        }
    }

    /// Time in the current state: "now", "4m", "1h", "3d".
    public static func elapsed(since: Date, now: Date) -> String {
        Format.age(seconds: now.timeIntervalSince(since))
    }

    /// The header's caption while sessions wait for the user: "2 waiting"; `nil` when none does.
    public static func waiting(in sessions: [ClaudeSession]) -> String? {
        let count = sessions.filter(\.state.needsUser).count
        return count == 0 ? nil : "\(count) waiting"
    }

    /// A title cut to fit a wing: at most six characters, the last an ellipsis when shortened.
    public static func wingTitle(_ title: String) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= 6 ? t : String(t.prefix(5)) + "\u{2026}"
    }
}

/// The module's single live activity, derived purely from the session list.
public enum ClaudeActivity {
    /// How long the "done" confirmation stays beside the notch.
    public static let doneDuration: TimeInterval = 6
    /// Longest session title passed to a wing (the wing truncates further).
    public static let maxTitleLength = 60
    /// Longest tool name passed to a wing.
    public static let maxToolLength = 32

    /// `.attention` while any session needs the user; a short `.passive` confirmation right after a session
    /// finishes; otherwise `nil`. With `showNames`, the wings name the session and what it wants
    /// ("niche" · "Allow Bash", or the longest-waiting session · "3 sessions"); without, the activity is the
    /// original glyph-only one. The `id` depends only on the condition, so the wing animates in place.
    public static func make(for sessions: [ClaudeSession], now: Date, showNames: Bool = true) -> LiveActivity? {
        let waiting = SessionReducer.ordered(sessions.filter(\.state.needsUser))
        if let first = waiting.first {
            let allPermission = waiting.allSatisfy { if case .needsPermission = $0.state { true } else { false } }
            let symbol = allPermission ? SessionPresentation.symbol(for: .needsPermission(detail: nil))
                : SessionPresentation.symbol(for: .needsInput(detail: nil))
            var activity = LiveActivity(
                id: "claudeAgents.attention", module: .claudeAgents, priority: .attention,
                leading: .symbol(symbol, tint: .warning, pulse: true),
                updatedAt: waiting.map(\.since).max() ?? now, accessibilityLabel: ""
            )
            if showNames {
                let title = wingText(first.title, limit: maxTitleLength)
                let want = request(for: first.state)
                activity.leadingText = title
                activity.trailingText = waiting.count == 1 ? want : "\(waiting.count) sessions"
                activity.accessibilityLabel = waiting.count == 1
                    ? "\(title) is waiting: \(want)"
                    : "\(waiting.count) Claude sessions are waiting; \(title) has waited longest: \(want)"
            } else {
                activity.trailing = .text(waiting.count == 1 ? SessionPresentation.wingTitle(first.title) : "\(waiting.count)")
                activity.accessibilityLabel = waiting.count == 1
                    ? "\(first.title): \(SessionPresentation.stateLine(for: first.state))"
                    : "\(waiting.count) Claude sessions need attention"
            }
            return activity
        }
        let done = sessions.compactMap { s -> (ClaudeSession, Date)? in
            if case .finished(let at) = s.state, now.timeIntervalSince(at) < doneDuration, at <= now.addingTimeInterval(1) { return (s, at) }
            return nil
        }
        if let (session, at) = done.max(by: { $0.1 < $1.1 }) {
            var activity = LiveActivity(
                id: "claudeAgents.done", module: .claudeAgents, priority: .passive,
                leading: .symbol(SessionPresentation.symbol(for: .finished(at: at)), tint: .success),
                expiresAt: at.addingTimeInterval(doneDuration), updatedAt: at, accessibilityLabel: ""
            )
            if showNames {
                let title = wingText(session.title, limit: maxTitleLength)
                activity.leadingText = title
                activity.trailingText = "Done"
                activity.accessibilityLabel = "\(title) is done"
            } else {
                activity.trailing = .text(done.count == 1 ? SessionPresentation.wingTitle(session.title) : "\(done.count)")
                activity.accessibilityLabel = "\(session.title): done"
            }
            return activity
        }
        return nil
    }

    /// What a waiting session wants, in wing words: "Allow Bash", "Needs permission", "Needs input".
    /// The tool comes only from the hook's `tool_name`; the registry never supplies one.
    public static func request(for state: SessionState) -> String {
        switch state {
        case .needsPermission(let tool?):
            let name = wingText(tool, limit: maxToolLength)
            return name.isEmpty ? "Needs permission" : "Allow \(name)"
        case .needsPermission: return "Needs permission"
        case .needsInput: return "Needs input"
        default: return SessionPresentation.stateLine(for: state)
        }
    }

    /// One clean line: whitespace and newlines collapsed to single spaces, trimmed, capped with an ellipsis.
    public static func wingText(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard line.count > limit else { return line }
        return String(line.prefix(max(1, limit - 1))) + "\u{2026}"
    }
}

/// Whether alerts are on, combining the user's choice (`ClaudeAgentsModule.alertsEnabled`) with what Claude Code
/// has registered.
public enum AlertsState: Sendable, Equatable {
    /// Enabled and registered: events flow while Niche runs.
    case on
    /// Not registered in Claude Code.
    case off
    /// Switched off in Niche, but Claude Code still lists the plugin (a removal failed, or it was installed
    /// before this setting existed). Nothing is collected: the spool folder does not exist.
    case offStillRegistered
    /// Not registered and no `claude` executable to register it with.
    case unavailable

    public init(enabled: Bool, hookStatus: HookInstallStatus) {
        switch hookStatus {
        case .installed: self = enabled ? .on : .offStillRegistered
        case .notInstalled: self = .off
        case .cliNotFound: self = .unavailable
        }
    }
}

/// What the card shows: the most important sessions, how many are left out, how many wait for the user, and whether
/// the header's "Turn On Alerts" button appears (alerts not on and at least one session running).
public struct SessionCardContent: Sendable, Equatable {
    public var rows: [ClaudeSession]
    public var hiddenCount: Int
    /// "2 waiting"; `nil` when no session waits.
    public var waiting: String?
    public var showsEnableAlerts: Bool

    public static func make(sessions: [ClaudeSession], alerts: AlertsState, limit: Int = ClaudeAgentsModuleLayout.visibleRows) -> SessionCardContent {
        let ordered = SessionReducer.latestDoneFirst(sessions)
        let rows = Array(ordered.prefix(max(0, limit)))
        return SessionCardContent(
            rows: rows, hiddenCount: ordered.count - rows.count, waiting: SessionPresentation.waiting(in: sessions),
            showsEnableAlerts: alerts != .on && !ordered.isEmpty
        )
    }
}

public enum ClaudeAgentsModuleLayout {
    /// Rows that fit the 210 × 87 `leadingBottom` card.
    public static let visibleRows = 2
    /// One two-line row (a 12 pt body line over an 11 pt caption line) and the gap after it.
    static let rowPitch: CGFloat = 28 + Tokens.Spacing.xs

    /// Rows that fit a card of `height`, inside its padding: 2 in one row of Home, 5 in two rows or on a tab.
    public static func visibleRows(forHeight height: CGFloat) -> Int {
        max(1, Int(((height - 2 * Tokens.Spacing.m + Tokens.Spacing.xs) / rowPitch).rounded(.down)))
    }

    /// Whole card rows of `rowHeight` that fit `height`, at least one, so no row is cut at the card's foot.
    public static func wholeCardRows(forHeight height: CGFloat, rowHeight: CGFloat) -> Int {
        guard rowHeight > 0 else { return 1 }
        return max(1, Int((height / rowHeight).rounded(.down)))
    }

    /// A page row's three lines (a 12 pt title over two 11 pt captions), kept whether or not it has a place line so
    /// every row of the grid is the same height.
    static let pageRowHeight: CGFloat = 45
    /// A page row inside `RowButtonStyle`'s 4 pt padding, and the gap after it.
    static let pageRowPitch: CGFloat = pageRowHeight + 2 * 4 + Tokens.Spacing.xs

    /// The narrowest a page column gets before one fewer fits: room for a title beside its time, and a folder.
    static let pageColumnMinimumWidth: CGFloat = 240

    /// Columns of sessions the page's grid has across `width`, at least one: two on today's page and in a 3×2 box,
    /// three on a page or in a box four columns wide.
    public static func pageColumns(forWidth width: CGFloat) -> Int {
        max(1, Int((width + Tokens.Spacing.m) / (pageColumnMinimumWidth + Tokens.Spacing.m)))
    }

    /// Whole rows of the page's grid that fit `height`, at least one: 2 at `PanelLayout.pageSize`, 4 three rows tall.
    public static func wholePageRows(forHeight height: CGFloat) -> Int {
        max(1, Int(((height + Tokens.Spacing.xs) / pageRowPitch).rounded(.down)))
    }

    /// The height `rows` whole page rows take, with the gaps between them.
    public static func pageGridHeight(rows: Int) -> CGFloat {
        CGFloat(max(1, rows)) * pageRowPitch - Tokens.Spacing.xs
    }

    /// The line under the page's list when sessions lie below the rows in view: "1 more session below". `firstRow`
    /// is the first row in view, `rowsInView` how many whole rows show, `columns` the sessions to a row. `nil` when none.
    public static func moreBelow(sessions: Int, firstRow: Int, rowsInView: Int, columns: Int = 2) -> String? {
        let below = sessions - (max(0, firstRow) + rowsInView) * max(1, columns)
        return below <= 0 ? nil : below == 1 ? "1 more session below" : "\(below) more sessions below"
    }
}

/// What the Claude page shows: every session in the card's order, each with what it is doing, its folder and the
/// app it runs in, how many there are and how many wait, and whether the header's "Turn On Alerts" button appears. Pure.
public struct SessionPageContent: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public var session: ClaudeSession
        /// "Asking permission to use Bash", "Working".
        public var state: String
        /// "~/projects/niche · VS Code".
        public var place: String
        public var id: String { session.id }
    }

    public var rows: [Row]
    /// How many sessions there are, as a figure: "5"; `nil` when there are none.
    public var count: String?
    /// "2 waiting"; `nil` when no session waits.
    public var waiting: String?
    public var showsEnableAlerts: Bool

    /// `home` is the home folder's path, shown as "~". `apps` names the app each session runs in, by session id, where
    /// its process tree showed one (`HostAppNaming`).
    public static func make(
        sessions: [ClaudeSession], alerts: AlertsState, home: String?, apps: [String: String] = [:]
    ) -> SessionPageContent {
        let ordered = SessionReducer.latestDoneFirst(sessions)
        let rows = ordered.map { session in
            Row(
                session: session, state: SessionPresentation.detailLine(for: session.state),
                place: [folder(session.cwd, home: home), host(session.entrypoint, app: apps[session.id])]
                    .compactMap(\.self).joined(separator: " \u{00B7} ")
            )
        }
        return SessionPageContent(
            rows: rows, count: rows.isEmpty ? nil : "\(rows.count)", waiting: SessionPresentation.waiting(in: sessions),
            showsEnableAlerts: alerts != .on && !rows.isEmpty
        )
    }

    /// The folder with the home folder as "~"; `nil` when there is none.
    public static func folder(_ cwd: String, home: String?) -> String? {
        let path = cwd.count > 1 && cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        guard !path.isEmpty else { return nil }
        guard let home, !home.isEmpty else { return path }
        let root = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == root { return "~" }
        if path.hasPrefix(root + "/") { return "~" + path.dropFirst(root.count) }
        return path
    }

    /// The app the session runs in, as people call it; `nil` when unknown. `app`, the app found above the session's
    /// process, names a command-line or extension session better than its entrypoint does: iTerm rather than
    /// "Terminal", Cursor rather than "VS Code".
    public static func host(_ entrypoint: Entrypoint, app: String? = nil) -> String? {
        switch entrypoint {
        case .cli: app ?? "Terminal"
        case .vscode: app ?? "VS Code"
        case .desktop: "Claude app"
        case .unknown: nil
        case .other(let name): name
        }
    }
}

/// The Alerts switch in Settings. Installing or removing the plugin takes a moment and can fail, so while it runs the
/// switch shows where the user moved it, and afterwards whatever Claude Code actually has.
struct AlertsSwitch: Equatable {
    var isOn: Bool
    var isEnabled: Bool

    /// - Parameters:
    ///   - target: where the user moved the switch, while the change runs; `nil` otherwise.
    ///   - canChange: false for the sample, and until the module has started.
    init(state: AlertsState, target: Bool?, changing: Bool, canChange: Bool) {
        isOn = target ?? (state == .on)
        isEnabled = canChange && !changing && state != .unavailable
    }
}
