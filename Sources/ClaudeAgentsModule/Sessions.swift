import Foundation
import NotchCore

/// What a session still waits on after its turn ended: work that will wake it again when it ends. That is agents
/// (subagents and teammates), and builds, test runs and CI watches (shell and monitor tasks the bridge
/// recognised by their command). Anything else in the background, a dev server, a `tail -f` or a workflow, may run
/// for good or never wake it, so it never holds off Done. Never empty.
public struct BackgroundWork: Sendable, Equatable {
    public var agents: Int
    public var builds: Int
    public var tests: Int
    public var ci: Int

    public init(agents: Int = 0, builds: Int = 0, tests: Int = 0, ci: Int = 0) {
        self.agents = agents; self.builds = builds; self.tests = tests; self.ci = ci
    }

    /// The in-flight entries of `list` that will wake the session, leaving out the one named `excluded` (the subagent
    /// a SubagentStop reports on, which may still be listed as it stops). `nil` when there are none.
    public init?(_ list: [BackgroundTask], excluding excluded: String? = nil) {
        self.init()
        for task in list where task.isInFlight && (excluded == nil || task.id != excluded) {
            switch (task.isAgent, task.kind) {
            case (true, _): agents += 1
            case (false, "build"?): builds += 1
            case (false, "tests"?): tests += 1
            case (false, "ci"?): ci += 1
            default: break
            }
        }
        if agents + builds + tests + ci == 0 { return nil }
    }
}

/// What a session is doing, from the user's point of view.
public enum SessionState: Sendable, Equatable {
    case working
    case idle(since: Date)
    /// A permission dialog is open. `detail` is the tool name when known.
    case needsPermission(detail: String?)
    /// Claude asked a question or opened a dialog (elicitation, plan approval, ...).
    case needsInput(detail: String?)
    /// The turn ended, but background work it started still runs and will usually wake the session again. Not done
    /// yet: shown and sorted with the working sessions. Falls back to `idle` after `SessionReducer.Config.waitingTimeout`
    /// without a sign of life.
    case waitingOnBackground(BackgroundWork)
    /// The turn just ended. Decays to `idle` after `SessionReducer.Config.finishedDecay`.
    case finished(at: Date)

    public var needsUser: Bool {
        switch self {
        case .needsPermission, .needsInput: true
        default: false
        }
    }

    /// Working, or waiting on background work: the session is not done.
    public var isActive: Bool {
        switch self {
        case .working, .waitingOnBackground: true
        default: false
        }
    }

    /// Sort bucket: needs the user, then working or waiting on background work, then idle/finished.
    var rank: Int {
        switch self {
        case .needsPermission, .needsInput: 0
        case .working, .waitingOnBackground: 1
        case .idle, .finished: 2
        }
    }
}

/// Which app hosts the session (`entrypoint` in the registry).
public enum Entrypoint: Sendable, Equatable {
    case cli, vscode, desktop, unknown
    case other(String)

    public init(_ raw: String?) {
        switch raw {
        case nil, "": self = .unknown
        case "cli": self = .cli
        case "claude-vscode": self = .vscode
        case "claude-desktop": self = .desktop
        case let value?: self = .other(value)
        }
    }
}

public struct ClaudeSession: Sendable, Equatable, Identifiable {
    /// The Claude Code session id (shared by the registry and hook events).
    public var id: String
    /// Process id from the registry; `nil` for sessions known only from hook events.
    public var pid: Int32?
    public var cwd: String
    public var title: String
    public var entrypoint: Entrypoint
    public var state: SessionState
    /// When the session entered `state`.
    public var since: Date
    /// The most recent sign of life from either source.
    public var lastEvent: Date

    public init(
        id: String, pid: Int32?, cwd: String, title: String, entrypoint: Entrypoint, state: SessionState,
        since: Date, lastEvent: Date
    ) {
        self.id = id; self.pid = pid; self.cwd = cwd; self.title = title; self.entrypoint = entrypoint
        self.state = state; self.since = since; self.lastEvent = lastEvent
    }
}

/// Combines the registry (which sessions exist, busy/idle/waiting) and hook events (permission, input, stop)
/// into one list of sessions. Pure value type: feed it snapshots and events, ask for `sessions(now:)`.
///
/// Hook events:
/// - `SessionStart` → idle; `UserPromptSubmit`, `PostToolUse(Failure)`, `Notification(elicitation_complete|
///   elicitation_response)` → working.
/// - `PermissionRequest`, `Notification(permission_prompt)` → needsPermission (tool name from PermissionRequest).
/// - `Notification(elicitation_dialog|elicitation_url_dialog|agent_needs_input)` → needsInput(message).
/// - `Notification(idle_prompt)` → idle; other notifications only refresh `lastEvent`.
/// - `Stop`, `StopFailure` → finished, shown as idle after `finishedDecay`.
/// - `Stop` whose `background_tasks` lists work in flight that will wake the session (`BackgroundWork`) → waiting on
///   background work; anything else in flight, a dev server say, is as good as nothing. While waiting, events from
///   inside a subagent (`agent_id` set) that would mean working are that background work, so the session keeps
///   waiting; `SubagentStop` refreshes the count from its (session-scoped) list and otherwise changes nothing. Any event
///   of the main agent moves the session on as usual, and a later `Stop` with nothing in flight finishes it. Waiting
///   falls back to idle after `waitingTimeout` without any hook event, so work that never wakes the session (such as
///   a backgrounded workflow) cannot hold it there for good.
/// - `SessionEnd` → removed; a registry file for that id is ignored until it is rewritten after the end.
///
/// Registry `status`: busy → working; idle/shell → idle; waiting/blocked → needsPermission when `waitingFor`
/// mentions "permission", else needsInput; classifier `tempo: blocked` → needsInput(needs); anything else → no
/// opinion. A busy → idle change seen between two snapshots counts as finished (so "Done" works without hooks),
/// unless a hook reported an open prompt, which the idle then dismisses.
///
/// Merge, per session id: the newer observation wins (hook time = spool file mtime, registry time =
/// `statusUpdatedAt`), except that idle never overrides finished, and neither idle nor finished (both the registry's
/// view of a turn that ended) overrides waiting on background work; two "needs" observations of the same kind
/// combine (earliest start, the hook's detail first). A registry state that overrules the hook state consumes it. Sessions in the registry are shown while their process
/// lives; one that drops out of the registry is removed. Sessions known only from hooks are shown for
/// `hookOnlyGrace` after their last event (`attentionGrace` while they need the user) when a registry exists,
/// and for `hookOnlyTTL` when there is no registry at all.
public struct SessionReducer: Sendable {
    public struct Config: Sendable, Equatable {
        public var finishedDecay: TimeInterval = 300
        /// How long a session may wait on background work without any hook event before it is shown as idle. Most
        /// background work wakes the session when it ends, and a running subagent's own tool calls count as signs of
        /// life; a killed agent or a lost event could leave it waiting, so an hour of silence ends the wait.
        public var waitingTimeout: TimeInterval = 3600
        /// How long a turn the registry saw end (busy → idle) still reads as working in a session with hook events,
        /// for its `Stop` to arrive: the registry is watched and lands at once, while the bridge writes a `Stop` only
        /// once it has read the background work, so Done could flash before Waiting.
        public var stopGrace: TimeInterval = 2
        public var hookOnlyGrace: TimeInterval = 120
        public var attentionGrace: TimeInterval = 3600
        public var hookOnlyTTL: TimeInterval = 12 * 3600
        public init() {}
    }

    enum Signal: Sendable, Equatable {
        case working, idle, finished
        case waiting(BackgroundWork)
        case needsPermission(String?)
        case needsInput(String?)

        var needsUser: Bool {
            switch self {
            case .needsPermission, .needsInput: true
            default: false
            }
        }
    }

    struct Observation: Sendable, Equatable {
        var signal: Signal
        var at: Date
    }

    struct RegistryTrack: Sendable {
        var record: RegistryRecord
        var observation: Observation?
    }

    struct HookTrack: Sendable {
        var observation: Observation?
        var cwd: String?
        var title: String?
        var lastEvent: Date
        /// The waiting observation while the main agent's turn is over and background work runs, kept while a
        /// background subagent asks for permission so its next tool call can return the session to waiting.
        var background: Observation?
        /// The main agent's last turn ended with a `Stop` or `StopFailure` that has arrived; a new turn's work clears it.
        var hasEndedTurn = false
    }

    public var config: Config
    public private(set) var registryAvailable = false
    private var registry: [String: RegistryTrack] = [:]
    /// Claude Code's automatic titles (the VS Code tab names) by session id, from `TranscriptTitleReader`.
    private var aiTitles: [String: String] = [:]
    private var hooks: [String: HookTrack] = [:]
    /// Session id → when it was last seen in the registry. Pruned an hour after it leaves.
    private var seenInRegistry: [String: Date] = [:]
    private var ended: [String: Date] = [:]

    public init(config: Config = Config()) { self.config = config }

    /// Replaces the automatic titles; sessions missing from `titles` have none.
    public mutating func applyAITitles(_ titles: [String: String]) { aiTitles = titles }

    // MARK: Input

    /// How long ended-session and left-the-registry memories are kept for (late async events).
    public static let memory: TimeInterval = 3600

    public mutating func applyRegistry(_ snapshot: RegistrySnapshot, now: Date = Date()) {
        registryAvailable = snapshot.available
        var next: [String: RegistryTrack] = [:]
        for record in snapshot.records {
            let id = record.sessionID
            let at = record.observedAt ?? .distantPast
            if let endedAt = ended[id] {
                if at <= endedAt { continue }
                ended[id] = nil
            }
            var observation = Self.signal(for: record).map { Observation(signal: $0, at: at) }
            if let previous = registry[id]?.observation, observation?.signal == .idle {
                // busy → idle ends a turn, unless a prompt was open: then it was dismissed or denied, not finished.
                let promptOpen = hooks[id]?.observation?.signal.needsUser ?? false
                if previous.signal == .working, !promptOpen { observation?.signal = .finished }
                if previous.signal == .finished { observation = previous }
            }
            // A newer registry state that overrules the hook state consumes it, so the next hook event starts afresh
            // (e.g. a second permission prompt after the first was approved is not merged with the first).
            if let observation, let hook = hooks[id]?.observation, observation.at > hook.at,
               Self.merge(observation, hook) == observation {
                hooks[id]?.observation = nil
                hooks[id]?.background = nil
            }
            next[id] = RegistryTrack(record: record, observation: observation)
            seenInRegistry[id] = now
        }
        for id in registry.keys where next[id] == nil { hooks[id] = nil }
        registry = next
    }

    public mutating func apply(_ event: HookEvent) {
        let id = event.sessionID
        if case .sessionEnd = event.kind {
            ended[id] = event.at
            hooks[id] = nil
            registry[id] = nil
            return
        }
        if let endedAt = ended[id] {
            if event.at <= endedAt { return }
            ended[id] = nil
        }
        var track = hooks[id] ?? HookTrack(observation: nil, cwd: nil, title: nil, lastEvent: event.at)
        track.lastEvent = max(track.lastEvent, event.at)
        if let cwd = event.cwd, !cwd.isEmpty { track.cwd = cwd }
        if let title = event.title { track.title = title }
        defer { hooks[id] = track }
        if case .subagentStop = event.kind {
            // Fires for foreground subagents mid-turn and Claude Code's internal agents too, so it only updates a wait
            // already under way. A list with nothing left keeps the old count: the session is about to wake up.
            if let waiting = track.background, let tasks = event.backgroundTasks,
               let work = BackgroundWork(tasks, excluding: event.agentID) {
                let refreshed = Observation(signal: .waiting(work), at: waiting.at)
                track.background = refreshed
                if track.observation == waiting { track.observation = refreshed }
            }
            return
        }
        var signal = Self.signal(for: event.kind)
        if case .stop = event.kind, let tasks = event.backgroundTasks, let work = BackgroundWork(tasks) {
            signal = .waiting(work)
        }
        guard let signal else { return }
        if event.agentID == nil {
            switch event.kind {
            case .stop, .stopFailure: track.hasEndedTurn = true
            default: if signal == .working { track.hasEndedTurn = false }
            }
        }
        if event.agentID != nil, signal == .working, let waiting = track.background {
            // A background subagent at work: the main agent's turn is still over.
            track.observation = waiting
            return
        }
        let incoming = Observation(signal: signal, at: event.at)
        if let current = track.observation {
            if incoming.at >= current.at { track.observation = Self.combine(current, incoming) ?? incoming }
        } else {
            track.observation = incoming
        }
        if event.agentID == nil {
            switch signal {
            case .waiting: track.background = track.observation
            case .idle: break
            default: track.background = nil
            }
        }
    }

    /// Forgets what can no longer matter, so memory stays bounded however long the app runs: tombstones and
    /// registry sightings after `memory`, and hook-only sessions once they are past every visibility limit.
    public mutating func prune(now: Date) {
        ended = ended.filter { now.timeIntervalSince($0.value) < Self.memory }
        seenInRegistry = seenInRegistry.filter { registry[$0.key] != nil || now.timeIntervalSince($0.value) < Self.memory }
        let hookOnlyLimit = registryAvailable ? max(config.attentionGrace, config.hookOnlyGrace) : config.hookOnlyTTL
        hooks = hooks.filter { registry[$0.key] != nil || now.timeIntervalSince($0.value.lastEvent) <= hookOnlyLimit }
    }

    /// Sizes of the internal maps, for tests.
    var memoryFootprint: (registry: Int, hooks: Int, seen: Int, ended: Int) {
        (registry.count, hooks.count, seenInRegistry.count, ended.count)
    }

    // MARK: Output

    /// Every session to show, in `ordered` order.
    public func sessions(now: Date) -> [ClaudeSession] {
        var out: [ClaudeSession] = []
        for id in Set(registry.keys).union(hooks.keys) {
            let reg = registry[id]
            let hook = hooks[id]
            if reg == nil {
                guard let hook, seenInRegistry[id] == nil else { continue }
                let needs = hook.observation?.signal.needsUser ?? false
                let limit = registryAvailable ? (needs ? config.attentionGrace : config.hookOnlyGrace) : config.hookOnlyTTL
                guard now.timeIntervalSince(hook.lastEvent) <= limit else { continue }
            }
            let merged = Self.merge(reg?.observation, hook?.observation)
            let lastEvent = max(reg?.record.updatedAt ?? .distantPast, reg?.record.observedAt ?? .distantPast, hook?.lastEvent ?? .distantPast)
            let state: SessionState
            let since: Date
            switch merged?.signal {
            case .working?: state = .working; since = merged!.at
            case .idle?: state = .idle(since: merged!.at); since = merged!.at
            case .finished?:
                let at = merged!.at
                if let hook, merged == reg?.observation, !hook.hasEndedTurn, now.timeIntervalSince(at) < config.stopGrace {
                    state = .working  // its Stop is likely on its way
                } else {
                    state = now.timeIntervalSince(at) > config.finishedDecay ? .idle(since: at) : .finished(at: at)
                }
                since = at
            case .waiting(let work)?:
                let at = merged!.at
                let quiet = now.timeIntervalSince(hook?.lastEvent ?? at)
                state = quiet > config.waitingTimeout ? .idle(since: at) : .waitingOnBackground(work)
                since = at
            case .needsPermission(let d)?: state = .needsPermission(detail: d); since = merged!.at
            case .needsInput(let d)?: state = .needsInput(detail: d); since = merged!.at
            case nil:
                let start = reg?.record.startedAt ?? lastEvent
                state = .idle(since: start); since = start
            }
            let cwd = reg?.record.cwd ?? hook?.cwd ?? ""
            out.append(ClaudeSession(
                id: id, pid: reg?.record.pid, cwd: cwd, title: Self.title(reg?.record, aiTitle: aiTitles[id], hookTitle: hook?.title, cwd: cwd),
                entrypoint: Entrypoint(reg?.record.entrypoint), state: state, since: since, lastEvent: lastEvent
            ))
        }
        return Self.ordered(out)
    }

    /// Needs the user first, longest waiting first (so the card and the wing name the same session); then working or
    /// waiting on background work, then idle/finished, newest change first.
    public static func ordered(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
        sessions.sorted { a, b in
            if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
            if a.since != b.since { return a.state.needsUser ? a.since < b.since : a.since > b.since }
            return a.id < b.id
        }
    }

    /// The card's order: the most recently active on top. A session still working, or waiting on background work,
    /// counts as active now, so it sits above any that went quiet, the latest to start first; the rest follow by when they last changed state, waiting
    /// for the user or done alike. The wing keeps `ordered`, which puts whoever needs the user first.
    public static func latestDoneFirst(_ sessions: [ClaudeSession]) -> [ClaudeSession] {
        sessions.sorted { a, b in
            let aWorking = a.state.isActive, bWorking = b.state.isActive
            if aWorking != bWorking { return aWorking }
            if a.since != b.since { return a.since > b.since }
            return a.id < b.id
        }
    }

    // MARK: Rules

    static func signal(for record: RegistryRecord) -> Signal? {
        if record.tempo?.lowercased() == "blocked" { return .needsInput(record.needs) }
        switch record.status?.lowercased() {
        case "busy", "working", "running": return .working
        case "idle", "shell": return .idle
        case "waiting", "blocked":
            if let w = record.waitingFor, w.lowercased().contains("permission") { return .needsPermission(nil) }
            return .needsInput(record.waitingFor)
        default: return nil
        }
    }

    static func signal(for kind: HookEvent.Kind) -> Signal? {
        switch kind {
        case .sessionStart: return .idle
        case .userPromptSubmit, .postToolUse, .postToolUseFailure: return .working
        case .permissionRequest(let tool): return .needsPermission(tool)
        case .notification(let type, let message):
            switch type {
            case "permission_prompt": return .needsPermission(nil)
            case "elicitation_dialog", "elicitation_url_dialog", "agent_needs_input": return .needsInput(message)
            case "elicitation_complete", "elicitation_response": return .working
            case "idle_prompt": return .idle
            default: return nil
            }
        case .stop, .stopFailure: return .finished
        case .subagentStop, .sessionEnd, .other: return nil
        }
    }

    /// Two observations that agree on the kind of state: keep the earlier start and the first known detail.
    /// Idle after finished or waiting keeps it (`idle_prompt` still fires while a shell runs in the background); a
    /// second wait keeps the start and takes the newer count. `nil` when they disagree.
    static func combine(_ older: Observation, _ newer: Observation) -> Observation? {
        switch (older.signal, newer.signal) {
        case (.needsPermission(let a), .needsPermission(let b)):
            // A request naming a different tool is a new prompt (e.g. after a denial), not the same one again.
            if let a, let b, a != b { return newer }
            return Observation(signal: .needsPermission(a ?? b), at: min(older.at, newer.at))
        case (.needsInput(let a), .needsInput(let b)):
            return Observation(signal: .needsInput(a ?? b), at: min(older.at, newer.at))
        case (.waiting, .waiting(let work)):
            return Observation(signal: .waiting(work), at: older.at)
        case (.finished, .idle), (.finished, .finished), (.waiting, .idle), (.working, .working), (.idle, .idle):
            return older
        default:
            return nil
        }
    }

    static func merge(_ registry: Observation?, _ hook: Observation?) -> Observation? {
        guard let registry else { return hook }
        guard let hook else { return registry }
        switch (registry.signal, hook.signal) {
        case (.needsPermission(let r), .needsPermission(let h)):
            return Observation(signal: .needsPermission(h ?? r), at: min(registry.at, hook.at))
        case (.needsInput(let r), .needsInput(let h)):
            return Observation(signal: .needsInput(h ?? r), at: min(registry.at, hook.at))
        case (.idle, .finished): return hook
        case (.finished, .idle): return registry
        // The registry only sees the turn end; background work still running is known from the hook alone.
        case (.idle, .waiting), (.finished, .waiting): return hook
        default: return hook.at >= registry.at ? hook : registry
        }
    }

    /// The registry's name unless it is only a cwd slug (a /rename wins), then Claude Code's automatic title (as on
    /// the VS Code tab), then the hook's custom title, then the folder name.
    static func title(_ record: RegistryRecord?, aiTitle: String? = nil, hookTitle: String?, cwd: String) -> String {
        let name = record?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty, record?.nameSource != "derived" { return name }
        if let aiTitle, !aiTitle.isEmpty { return aiTitle }
        if let hookTitle, !hookTitle.isEmpty { return hookTitle }
        let folder = URL(fileURLWithPath: cwd).lastPathComponent
        if !cwd.isEmpty, !folder.isEmpty, folder != "/" { return folder }
        return name.isEmpty ? "Claude" : name
    }
}
