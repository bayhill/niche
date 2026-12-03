import Foundation
import NotchCore
import Testing
@testable import NotchUI

@Suite("Editing Home")
struct EditingStateTests {
    let t0 = ContinuousClock.now
    func at(_ seconds: Double) -> NotchInstant { t0 + .milliseconds(Int(seconds * 1000)) }

    /// Opened by the hotkey (transient, closes by itself), then put into editing.
    func editing() -> NotchStateMachine {
        var m = NotchStateMachine(hasActivity: true)
        m.send(.activityChanged(true), now: t0)
        m.send(.hotkey, now: t0)
        #expect(m.state == .expanded && m.transient && m.deadlines[.idle] != nil)
        let fx = m.send(.beginEditing, now: t0)
        #expect(m.editing && !m.transient)
        #expect(fx == [.cancel(.idle)])
        return m
    }

    @Test func editingHoldsThePanelOpen() {
        var m = editing()
        m.send(.pointerEntered, now: at(0.1))
        #expect(m.send(.pointerExited, now: at(0.2)).isEmpty)
        m.advance(to: at(10))
        m.send(.clickOutside, now: at(10))
        #expect(m.state == .expanded && m.editing)
        // No drop target over Home being edited, and no other tab.
        m.send(.dragNear, now: at(11))
        m.send(.selectPage("shelf"), now: at(11))
        m.send(.expand(page: "shelf"), now: at(11))
        #expect(m.state == .expanded && m.page == nil && m.editing)
        #expect(m.visual.editing)
    }

    /// Home's grid can shrink the panel out from under the pointer: after a column is trimmed when arranging ends, or
    /// on a tab, which keeps the standard size. Either takes a click inside first, which pins the panel, so the exit
    /// that follows does not close it.
    @Test func aPanelThatShrinksFromUnderThePointerStaysOpen() {
        var m = editing()
        m.send(.pointerEntered, now: at(0.1))
        m.send(.endEditing, now: at(1))
        m.send(.pointerExited, now: at(1))
        m.advance(to: at(10))
        #expect(m.state == .expanded && !m.editing)

        var n = NotchStateMachine(openOnHover: true)
        n.send(.pointerEntered, now: t0)
        n.advance(to: at(1))
        #expect(n.state == .expanded && n.transient)
        n.send(.click, now: at(2))
        n.send(.selectPage("shelf"), now: at(2))
        n.send(.pointerExited, now: at(2))
        n.advance(to: at(10))
        #expect(n.state == .expanded && n.page == "shelf")
    }

    /// A double click on a box asks for its page; while arranging the request is ignored and Home stays.
    @Test func aDoubleClickOpensAPageButNotWhileArranging() {
        var m = editing()
        m.send(.selectPage(.phones), now: at(1))
        #expect(m.page == nil && m.editing)
        m.send(.endEditing, now: at(2))
        m.send(.selectPage(.phones), now: at(3))
        #expect(m.page == .phones)
        m.send(.selectPage(nil), now: at(4))
        #expect(m.page == nil)
    }

    @Test func escapeEndsEditingAndASecondOneCloses() {
        var m = editing()
        m.send(.escape, now: at(1))
        #expect(m.state == .expanded && !m.editing)
        // Back to normal: Escape and a click outside close again.
        m.send(.escape, now: at(2))
        #expect(m.state == .activity)
        var n = editing()
        n.send(.endEditing, now: at(1))
        n.send(.clickOutside, now: at(2))
        #expect(n.state == .activity && !n.editing)
    }

    @Test func closingThePanelEndsEditing() {
        var m = editing()
        m.send(.hotkey, now: at(1))
        #expect(m.state == .activity && !m.editing)
        var n = editing()
        n.send(.collapse, now: at(1))
        #expect(n.state == .activity && !n.editing)
        // The next opening is not in edit mode.
        n.send(.click, now: at(2))
        #expect(n.state == .expanded && !n.editing)
    }

    @Test func onlyHomeOpenIsEdited() {
        var closed = NotchStateMachine()
        closed.send(.beginEditing, now: t0)
        #expect(!closed.editing)
        var page = NotchStateMachine(state: .expanded, page: "shelf")
        page.send(.beginEditing, now: t0)
        #expect(!page.editing)
        var home = NotchStateMachine(state: .expanded)
        home.send(.beginEditing, now: t0)
        #expect(home.editing)
        #expect(home != NotchStateMachine(state: .expanded))
    }
}
