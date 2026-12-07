import Testing
@testable import NotchUI

@MainActor
struct BandTooltipsTests {
    @Test func theFirstTooltipWaitsForTheRest() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        #expect(tips.shown == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(tips.shown == "Home")
    }

    @Test func leavingBeforeTheRestShowsNothing() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        tips.hover("Home", inside: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(tips.shown == nil)
    }

    @Test func theNextShowsAtOnceWhileOneHasJustBeenShowing() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        try await Task.sleep(for: .milliseconds(200))
        tips.hover("Home", inside: false)
        #expect(tips.shown == nil)
        tips.hover("Calendar", inside: true)
        #expect(tips.shown == "Calendar")
    }

    @Test func aClickPutsItAwayAndTheNextWaitsAgain() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        try await Task.sleep(for: .milliseconds(200))
        tips.dismiss()
        #expect(tips.shown == nil)
        tips.hover("Calendar", inside: true)
        #expect(tips.shown == nil)
    }
}
