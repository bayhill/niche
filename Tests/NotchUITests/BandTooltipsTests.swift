import Testing
@testable import NotchUI

@MainActor
struct BandTooltipsTests {
    /// Waits until `tips` shows `label`, for at most two seconds: a busy test run can hold the main actor up.
    private func waitUntil(_ tips: BandTooltips, shows label: String) async throws {
        for _ in 0..<200 where tips.shown != label { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theFirstTooltipWaitsForTheRest() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        #expect(tips.shown == nil)
        try await waitUntil(tips, shows: "Home")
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
        try await waitUntil(tips, shows: "Home")
        tips.hover("Home", inside: false)
        #expect(tips.shown == nil)
        tips.hover("Calendar", inside: true)
        #expect(tips.shown == "Calendar")
    }

    @Test func aClickPutsItAwayAndTheNextWaitsAgain() async throws {
        let tips = BandTooltips(rest: .milliseconds(30))
        tips.hover("Home", inside: true)
        try await waitUntil(tips, shows: "Home")
        tips.dismiss()
        #expect(tips.shown == nil)
        tips.hover("Calendar", inside: true)
        #expect(tips.shown == nil)
    }
}
