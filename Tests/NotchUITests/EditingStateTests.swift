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
        #expect(m.editing)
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
    /// on a tab, which follows Home's grid, when that grid shrinks while the tab shows. The pointer did not move, so the panel stays; once it moves outside
    /// (after a short grace while the panel settles), the panel closes as after any leaving.
    @Test func aPanelThatShrinksFromUnderAStillPointerStaysUntilItMoves() {
        var m = editing()
        m.send(.pointerEntered, now: at(0.1))
        m.send(.endEditing, now: at(1))
        m.send(.pointerLeftByLayout, now: at(1))
        m.advance(to: at(10))
        #expect(m.state == .expanded && !m.editing)
        // Moving during the grace does not count; moving after it starts the usual close.
        m.send(.pointerMoved, now: at(10))
        m.send(.pointerMoved, now: at(10.2))
        #expect(m.deadlines[.leave] != nil)
        m.advance(to: at(10.5))
        #expect(m.state == .activity)

        var n = NotchStateMachine(openOnHover: true)
        n.send(.pointerEntered, now: t0)
        n.advance(to: at(1))
        n.send(.click, now: at(2))
        n.send(.selectPage("shelf"), now: at(2))
        n.send(.pointerLeftByLayout, now: at(2))
        n.send(.pointerMoved, now: at(2.1))
        n.advance(to: at(10))
        #expect(n.state == .expanded && n.page == "shelf")
        // Back inside, then out for real: the ordinary close.
        n.send(.pointerEntered, now: at(10))
        n.send(.pointerExited, now: at(11))
        n.advance(to: at(11.3))
        #expect(n.state == .closed)
    }

    /// Arranging holds the panel open whatever the pointer does, until Done; then leaving closes it.
    @Test func arrangingKeepsThePanelOpenUntilDone() {
        var m = editing()
        m.send(.pointerEntered, now: at(0.1))
        m.send(.pointerExited, now: at(0.2))
        m.send(.mouseButton(held: false), now: at(0.3))
        m.send(.menuShown(false), now: at(0.3))
        m.advance(to: at(10))
        #expect(m.state == .expanded && m.editing)
        m.send(.endEditing, now: at(10))
        m.advance(to: at(10.3))
        #expect(m.state == .activity)
    }

    /// A double click on a box asks for its page; while arranging the request is ignored and Home stays.
    @Test func aDoubleClickOpensAPageButNotWhileArranging() {
        var m = editing()
        m.send(.selectPage("phones"), now: at(1))
        #expect(m.page == nil && m.editing)
        m.send(.endEditing, now: at(2))
        m.send(.selectPage("phones"), now: at(3))
        #expect(m.page == "phones")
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

    // MARK: Welcome

    /// The welcome card opens Home with the notch closed and holds it, past the leave and idle delays, a click outside,
    /// a drag and the band, until it is answered; then the panel closes like any other once the pointer is away.
    @Test func theWelcomeHoldsThePanelUntilItIsAnswered() {
        var m = NotchStateMachine()
        m.send(.beginWelcome, now: t0)
        #expect(m.state == .expanded && m.page == nil && m.welcoming && m.visual.welcoming)
        #expect(m.deadlines.isEmpty)
        m.send(.pointerEntered, now: at(0.1))
        m.send(.pointerExited, now: at(0.2))
        m.advance(to: at(10))
        m.send(.clickOutside, now: at(10))
        m.send(.hotkey, now: at(10))
        m.send(.dragNear, now: at(10))
        m.send(.selectPage("shelf"), now: at(10))
        m.send(.expand(page: "shelf"), now: at(10))
        m.send(.beginEditing, now: at(10))
        #expect(m.state == .expanded && m.page == nil && m.welcoming && !m.editing)

        m.send(.endWelcome, now: at(11))
        #expect(!m.welcoming && m.deadlines[.leave] != nil)
        m.advance(to: at(12))
        #expect(m.state == .closed)
    }

    @Test func escapeAnswersTheWelcome() {
        var m = NotchStateMachine()
        m.send(.beginWelcome, now: t0)
        m.send(.escape, now: at(1))
        #expect(!m.welcoming && m.state == .expanded)
    }
}

/// A widget picked from the band's "+" menu is added only once the menu's tracking is over, so the panel's outline
/// grows with the grid (`AfterMenu`).
@MainActor
@Suite("After a menu")
struct AfterMenuTests {
    @Test func waitsForTheDefaultRunLoopMode() {
        var ran = false
        AfterMenu.perform { ran = true }
        // A menu tracking the pointer runs the run loop in its tracking mode: the action waits.
        RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05))
        #expect(!ran)
        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        #expect(ran)
    }
}
