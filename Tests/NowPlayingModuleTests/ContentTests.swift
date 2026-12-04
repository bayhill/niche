@testable import NowPlayingModule
import Foundation
import NotchCore
import Testing

/// What the widget shows for each phase, and when "Check Again" is offered.
@MainActor
@Suite struct ContentTests {
    @Test func aTrackShowsWhateverThePhase() {
        for phase: NowPlayingModule.Phase in [.idle, .active(.mediaRemote), .needsConnect, .notAuthorized(app: "Music"), .unavailable] {
            #expect(NowPlayingContent(hasTrack: true, phase: phase, canCheckAgain: false) == .track, "\(phase)")
        }
    }

    @Test func nothingPlayingKeepsTheLayout() {
        for phase: NowPlayingModule.Phase in [.idle, .active(.mediaRemote), .active(.sample), .active(.appleScript)] {
            guard case .notPlaying = NowPlayingContent(hasTrack: false, phase: phase, canCheckAgain: true) else {
                Issue.record("\(phase) should keep the layout"); continue
            }
        }
    }

    @Test func aNextStepComesFirst() {
        #expect(NowPlayingContent(hasTrack: false, phase: .needsConnect, canCheckAgain: true) == .connect)
        #expect(NowPlayingContent(hasTrack: false, phase: .notAuthorized(app: "Spotify"), canCheckAgain: true) == .notAllowed(app: "Spotify"))
        #expect(NowPlayingContent(hasTrack: false, phase: .unavailable, canCheckAgain: true) == .unavailable(canCheckAgain: true))
        #expect(NowPlayingContent(hasTrack: false, phase: .unavailable, canCheckAgain: false) == .unavailable(canCheckAgain: false))
    }

    @Test func everyPromptKeepsItsButtonButAllowAtOneByOne() {
        let fits: [HomeFit] = [.small, .strip, .column, .large, .page]
        for fit in fits {
            #expect(NowPlayingContent.connect.offersButton(in: fit))
            #expect(NowPlayingContent.unavailable(canCheckAgain: true).offersButton(in: fit))
            #expect(NowPlayingContent.notAllowed(app: "Music").offersButton(in: fit) == (fit != .small), "\(fit)")
        }
    }

    @Test func checkAgainNeedsAnAdapterAndNoRunningTest() async {
        let none = NowPlayingModule(adapter: nil, adapterSelfTest: { .failed }, fallback: nil)
        #expect(!none.canCheckAgain)

        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let module = NowPlayingModule(
            adapter: FakeProvider(.mediaRemote), adapterSelfTest: { for await _ in gate { break }; return .failed }, fallback: nil
        )
        #expect(module.canCheckAgain)
        module.checkAgain()
        #expect(!module.canCheckAgain)
        release.yield()
        #expect(await eventually { module.canCheckAgain })
    }
}
