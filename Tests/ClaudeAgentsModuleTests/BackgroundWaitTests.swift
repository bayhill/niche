import AppKit
import Foundation
import NotchCore
import Testing
@testable import ClaudeAgentsModule

/// A turn that ended while background work it started still runs: waiting, not done.
@Suite struct BackgroundWaitTests {
    let t0 = Fixture.t0
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    static let agent = BackgroundTask(id: "a1", type: "subagent")
    static let otherAgent = BackgroundTask(id: "a2", type: "subagent")
    static let shell = BackgroundTask(id: "b1", type: "shell")

    func event(_ kind: HookEvent.Kind, at offset: TimeInterval, agent: String? = nil, tasks: [BackgroundTask]? = nil) -> HookEvent {
        HookEvent(sessionID: "s1", kind: kind, at: at(offset), cwd: "/Users/dev/projects/demo", agentID: agent, backgroundTasks: tasks)
    }

    func state(_ events: [HookEvent], now: TimeInterval) -> SessionState? {
        var r = SessionReducer()
        r.applyRegistry(RegistrySnapshot(records: [], available: false))
        events.forEach { r.apply($0) }
        return r.sessions(now: at(now)).first?.state
    }

    let prompt = HookEvent(sessionID: "s1", kind: .userPromptSubmit, at: Fixture.t0, cwd: "/Users/dev/projects/demo")

    @Test func stopWithWorkInFlightWaitsAndWithNoneFinishes() {
        let ended = BackgroundTask(id: "x", type: "shell", status: "completed")
        #expect(state([prompt, event(.stop, at: 10, tasks: [Self.agent, Self.otherAgent, Self.shell, ended])], now: 11)
            == .waitingOnBackground(BackgroundWork(agents: 2, tasks: 1)))
        #expect(state([prompt, event(.stop, at: 10, tasks: [])], now: 11) == .finished(at: at(10)))
        #expect(state([prompt, event(.stop, at: 10, tasks: [ended])], now: 11) == .finished(at: at(10)), "only ended work")
        #expect(state([prompt, event(.stop, at: 10)], now: 11) == .finished(at: at(10)), "older Claude Code: as before")
        #expect(state([prompt, event(.stopFailure(error: "rate_limit"), at: 10, tasks: [Self.agent])], now: 11) == .finished(at: at(10)))
    }

    @Test func subagentStopRefreshesTheCountOnlyWhileWaiting() {
        let waiting = [prompt, event(.stop, at: 10, tasks: [Self.agent, Self.otherAgent, Self.shell])]
        // The stopping subagent may still be listed; its own entry is left out.
        #expect(state(waiting + [event(.subagentStop, at: 20, agent: "a1", tasks: [Self.agent, Self.otherAgent, Self.shell])], now: 21)
            == .waitingOnBackground(BackgroundWork(agents: 1, tasks: 1)))
        #expect(state(waiting + [event(.subagentStop, at: 20, agent: "a1", tasks: [Self.shell])], now: 21)
            == .waitingOnBackground(BackgroundWork(agents: 0, tasks: 1)))
        #expect(state(waiting + [event(.subagentStop, at: 20, agent: "a1", tasks: [])], now: 21)
            == .waitingOnBackground(BackgroundWork(agents: 2, tasks: 1)), "nothing left: about to wake, so no change")
        #expect(state([prompt, event(.subagentStop, at: 5, agent: "f1", tasks: [Self.shell])], now: 6) == .working, "a foreground subagent")
        #expect(state([prompt, event(.stop, at: 10, tasks: []), event(.subagentStop, at: 12, agent: "", tasks: [Self.shell])], now: 13)
            == .finished(at: at(10)), "an internal agent after the turn")
    }

    @Test func theSessionWakesFinishesOrEndsAsUsual() {
        let waiting = [prompt, event(.stop, at: 10, tasks: [Self.agent])]
        #expect(state(waiting + [event(.userPromptSubmit, at: 30)], now: 31) == .working)
        #expect(state(waiting + [event(.postToolUse(tool: "Read"), at: 30)], now: 31) == .working)
        #expect(state(waiting + [event(.userPromptSubmit, at: 30), event(.stop, at: 40, tasks: [])], now: 41) == .finished(at: at(40)))
        #expect(state(waiting + [event(.stop, at: 40, tasks: [])], now: 41) == .finished(at: at(40)))
        #expect(state(waiting + [event(.sessionEnd(reason: "other"), at: 30)], now: 31) == nil)
        #expect(state(waiting + [event(.notification(type: "idle_prompt", message: nil), at: 70)], now: 71)
            == .waitingOnBackground(BackgroundWork(agents: 1)), "idle_prompt keeps waiting, as it keeps done")
    }

    /// Hooks fire inside subagents too, with `agent_id` set: a background subagent's tool calls are the work being
    /// waited on, while its permission prompt needs the user and its next tool call returns to waiting.
    @Test func aBackgroundSubagentsOwnEventsKeepTheWait() {
        let waiting = [prompt, event(.stop, at: 10, tasks: [Self.agent])]
        let work = SessionState.waitingOnBackground(BackgroundWork(agents: 1))
        #expect(state(waiting + [event(.postToolUse(tool: "Grep"), at: 20, agent: "a1")], now: 21) == work)
        let asked = waiting + [event(.permissionRequest(tool: "Bash"), at: 20, agent: "a1")]
        #expect(state(asked, now: 21) == .needsPermission(detail: "Bash"))
        #expect(state(asked + [event(.postToolUse(tool: "Bash"), at: 30, agent: "a1")], now: 31) == work)
        #expect(state([prompt, event(.postToolUse(tool: "Grep"), at: 5, agent: "f1")], now: 6) == .working, "not waiting: as before")
    }

    @Test func theRegistrysIdleDoesNotOverrideWaiting() {
        var r = SessionReducer()
        r.applyRegistry(RegistrySnapshot(records: [Fixture.record(status: "busy", at: 0)], available: true))
        r.apply(event(.stop, at: 10, tasks: [Self.shell]))
        // Busy → idle reads as a finished turn, and the registry's time can be later than the hook's.
        r.applyRegistry(RegistrySnapshot(records: [Fixture.record(status: "idle", at: 11)], available: true))
        #expect(r.sessions(now: at(12)).first?.state == .waitingOnBackground(BackgroundWork(tasks: 1)))
        r.applyRegistry(RegistrySnapshot(records: [Fixture.record(status: "idle", at: 11)], available: true))
        #expect(r.sessions(now: at(20)).first?.state == .waitingOnBackground(BackgroundWork(tasks: 1)))
        r.applyRegistry(RegistrySnapshot(records: [Fixture.record(status: "busy", at: 30)], available: true))
        #expect(r.sessions(now: at(31)).first?.state == .working, "a newer busy still wins")
    }

    @Test func aLongSilenceEndsTheWait() {
        let limit = SessionReducer.Config().waitingTimeout
        let waiting = [prompt, event(.stop, at: 10, tasks: [BackgroundTask(id: "w1", type: "workflow")])]
        #expect(state(waiting, now: 10 + limit - 1) == .waitingOnBackground(BackgroundWork(tasks: 1)))
        #expect(state(waiting, now: 10 + limit + 1) == .idle(since: at(10)))
        let lively = [prompt, event(.stop, at: 10, tasks: [Self.agent]), event(.postToolUse(tool: "Read"), at: 1000, agent: "a1")]
        #expect(state(lively, now: 10 + limit + 1) == .waitingOnBackground(BackgroundWork(agents: 1)), "the subagent's calls are signs of life")
    }

    @Test func waitingSortsWithWorkingAndAnnouncesNothing() {
        let now = at(1000)
        func s(_ id: String, _ state: SessionState, ago: TimeInterval) -> ClaudeSession {
            ClaudeSession(id: id, pid: 1, cwd: "/", title: id, entrypoint: .cli, state: state,
                          since: now.addingTimeInterval(-ago), lastEvent: now.addingTimeInterval(-ago))
        }
        let done = s("done", .finished(at: now.addingTimeInterval(-1)), ago: 1)
        let waiting = s("waiting", .waitingOnBackground(BackgroundWork(agents: 1)), ago: 60)
        let working = s("working", .working, ago: 30)
        let asking = s("asking", .needsInput(detail: nil), ago: 5)
        #expect(SessionReducer.latestDoneFirst([done, waiting, asking, working]).map(\.id) == ["working", "waiting", "done", "asking"])
        #expect(SessionReducer.ordered([done, waiting, working, asking]).map(\.id) == ["asking", "working", "waiting", "done"])
        #expect(ClaudeActivity.make(for: [waiting], now: now) == nil, "no done confirmation while waiting")
        #expect(!waiting.state.needsUser && SessionPresentation.waiting(in: [waiting]) == nil)
    }

    @Test func labelsSymbolAndTint() {
        func line(_ agents: Int, _ tasks: Int) -> String {
            SessionPresentation.stateLine(for: .waitingOnBackground(BackgroundWork(agents: agents, tasks: tasks)))
        }
        #expect(line(1, 0) == "Waiting on an agent")
        #expect(line(3, 0) == "Waiting on 3 agents")
        #expect(line(0, 1) == "Waiting on a background task")
        #expect(line(0, 2) == "Waiting on 2 background tasks")
        #expect(line(2, 1) == "Waiting on 2 agents and a task")
        #expect(line(1, 3) == "Waiting on an agent and 3 tasks")
        func line(_ work: BackgroundWork) -> String { SessionPresentation.stateLine(for: .waitingOnBackground(work)) }
        #expect(line(BackgroundWork(builds: 1)) == "Waiting on a build")
        #expect(line(BackgroundWork(builds: 2)) == "Waiting on 2 builds")
        #expect(line(BackgroundWork(tests: 1)) == "Waiting on tests")
        #expect(line(BackgroundWork(tests: 2)) == "Waiting on tests", "already plural")
        #expect(line(BackgroundWork(ci: 2)) == "Waiting on CI")
        #expect(line(BackgroundWork(agents: 2, builds: 1)) == "Waiting on 2 agents and a build")
        #expect(line(BackgroundWork(agents: 2, builds: 1, ci: 1)) == "Waiting on 2 agents, a build and CI")
        #expect(line(BackgroundWork(tests: 1, tasks: 2)) == "Waiting on tests and 2 tasks")
        #expect(line(BackgroundWork(agents: 1, builds: 2, tests: 1, ci: 1, tasks: 1)) == "Waiting on an agent, 2 builds and more")
        let state = SessionState.waitingOnBackground(BackgroundWork(agents: 1))
        #expect(SessionPresentation.symbol(for: state) == "hourglass.circle.fill")
        #expect(NSImage(systemSymbolName: SessionPresentation.symbol(for: state), accessibilityDescription: nil) != nil)
        #expect(SessionPresentation.tint(for: state) == SessionPresentation.tint(for: .working))
        #expect(SessionPresentation.detailLine(for: state) == "Waiting on an agent")
    }

    @Test func whatCountsAsInFlight() {
        #expect(BackgroundWork([]) == nil)
        let list = [
            BackgroundTask(type: "subagent", status: "running"), BackgroundTask(type: "teammate", status: nil),
            BackgroundTask(type: "monitor", status: "pending"), BackgroundTask(type: "MCP task", status: "Killed"),
            BackgroundTask(type: "shell", status: "failed"), BackgroundTask(type: nil, status: "something new"),
        ]
        #expect(BackgroundWork(list) == BackgroundWork(agents: 2, tasks: 2))
        let kinds = [
            BackgroundTask(type: "shell", kind: "build"), BackgroundTask(type: "monitor", kind: "ci"),
            BackgroundTask(type: "shell", kind: "tests"), BackgroundTask(type: "shell", kind: "tests"),
            BackgroundTask(type: "shell", kind: "something new"), BackgroundTask(type: "subagent", kind: "build"),
            BackgroundTask(type: "shell", status: "completed", kind: "build"),
        ]
        #expect(BackgroundWork(kinds) == BackgroundWork(agents: 1, builds: 1, tests: 2, ci: 1, tasks: 1))
    }
}

@Suite struct BackgroundTaskParsingTests {
    @Test func readsTheCompactListAndAgentID() throws {
        let data = Fixture.hook("SubagentStop", extra: #","agent_id":"a1","background_tasks":[{"id":"a1","type":"subagent","status":"running"},{"type":"shell","kind":"build"},"odd"]"#)
        let e = try #require(HookEvent.parse(data, at: Fixture.t0))
        #expect(e.kind == .subagentStop && e.agentID == "a1")
        #expect(e.backgroundTasks == [
            BackgroundTask(id: "a1", type: "subagent", status: "running"), BackgroundTask(type: "shell", status: nil, kind: "build"),
            BackgroundTask(type: nil, status: nil),
        ])
    }

    @Test func aMissingOrOddFieldIsNotAList() throws {
        #expect(HookEvent.parse(Fixture.hook("Stop"), at: Fixture.t0)?.backgroundTasks == nil)
        #expect(HookEvent.parse(Fixture.hook("Stop", extra: #","background_tasks":"2""#), at: Fixture.t0)?.backgroundTasks == nil)
        #expect(HookEvent.parse(Fixture.hook("Stop", extra: #","background_tasks":[]"#), at: Fixture.t0)?.backgroundTasks == [])
        #expect(HookEvent.parse(Fixture.hook("PostToolUse", extra: #","agent_id":"""#), at: Fixture.t0)?.agentID == nil)
    }
}
