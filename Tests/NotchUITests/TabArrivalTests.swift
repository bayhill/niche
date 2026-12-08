import Testing
@testable import NotchCore
@testable import NotchUI

/// The glyph beside the notch flies into the panel as it opens; a box going to its tab must not fly it across.
@Suite("Tab arrival")
struct TabArrivalTests {
    @Test func aPanelOpeningOnAPageLetsTheGlyphFlyIn() {
        #expect(TabArrival.arriving(page: .phones, settled: nil, settledOnce: false) == nil)
        #expect(TabArrival.arriving(page: nil, settled: nil, settledOnce: false) == nil)
    }

    @Test func aTabComingInFromHomeIsKeptApartFromHome() {
        let incoming = TabArrival.arriving(page: .phones, settled: nil, settledOnce: true)
        let leaving = TabArrival.arriving(page: nil, settled: nil, settledOnce: true)
        #expect(incoming == "phones")
        #expect(leaving == nil, "the settled view keeps its ids as it leaves")
        #expect(NotchHeroID.id(.phones, arriving: incoming) != NotchHeroID.id(.phones, arriving: leaving))
    }

    @Test func homeComingBackFromATabIsKeptApartToo() {
        let incoming = TabArrival.arriving(page: nil, settled: .phones, settledOnce: true)
        let leaving = TabArrival.arriving(page: .phones, settled: .phones, settledOnce: true)
        #expect(incoming == "home")
        #expect(NotchHeroID.id(.phones, arriving: incoming) != NotchHeroID.id(.phones, arriving: leaving))
    }

    @Test func twoTabsArrivingOneAfterTheOtherAreKeptApart() {
        // A second tab before the first has settled: both are arriving, by different pages.
        let first = TabArrival.arriving(page: .phones, settled: nil, settledOnce: true)
        let second = TabArrival.arriving(page: .builds, settled: nil, settledOnce: true)
        #expect(NotchHeroID.id(.phones, arriving: first) != NotchHeroID.id(.phones, arriving: second))
    }

    @Test func aSettledViewHasTheGlyphsOwnId() {
        #expect(TabArrival.arriving(page: .phones, settled: .phones, settledOnce: true) == nil)
        #expect(NotchHeroID.id(.phones, arriving: nil) == "hero.phones")
    }
}
