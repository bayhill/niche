import NotchCore
import SwiftUI

/// Which view Now Playing draws for the box it got. Pure.
enum NowPlayingLayout: Equatable, Sendable {
    /// 1×1: the header, then artwork, the title and play/pause.
    case small
    /// One row, two or more columns: the small layout with the artist and the whole transport.
    case strip
    /// One column: the card, artwork with the track lines, the position and the transport.
    case card
    /// Two or more columns and rows on Home, and the tab: large artwork beside the track.
    case page

    init(_ size: HomeSize?) {
        switch HomeFit(size) {
        case .small: self = .small
        case .strip: self = .strip
        case .column: self = .card
        case .large, .page: self = .page
        }
    }
}

/// What a Now Playing widget or page shows. Pure.
enum NowPlayingContent: Equatable, Sendable {
    /// A track: the whole layout, live.
    case track
    /// Nothing is playing and nothing needs doing: the same layout, dimmed, saying "Not playing" and where to play.
    case notPlaying(hint: String)
    /// Only Spotify and Music can be read, and the user has not connected them yet.
    case connect
    /// Automation was denied for this player app.
    case notAllowed(app: String)
    /// No source can be read. `canCheckAgain`: the self-test can run again from here.
    case unavailable(canCheckAgain: Bool)

    init(hasTrack: Bool, phase: NowPlayingModule.Phase, canCheckAgain: Bool) {
        if hasTrack { self = .track; return }
        switch phase {
        case .needsConnect: self = .connect
        case .notAuthorized(let app): self = .notAllowed(app: app)
        case .unavailable: self = .unavailable(canCheckAgain: canCheckAgain)
        case .active(.appleScript): self = .notPlaying(hint: "Play something in Spotify or Music")
        case .idle, .active: self = .notPlaying(hint: "Play something in any app")
        }
    }

    /// Whether the prompt's button fits beside its title in a box of this fit. At 1×1 "Open System Settings" would
    /// leave "Allow Niche to control Spotify" about 35 pt, so there the title stands alone and the tab has the button.
    func offersButton(in fit: HomeFit) -> Bool {
        if case .notAllowed = self { return fit != .small }
        return true
    }

    /// The layout's stand-in track while nothing plays: "Not playing" where the title goes, the hint on the detail
    /// line, an empty artwork well and no position.
    static func placeholder(hint: String) -> NowPlayingState {
        NowPlayingState(title: "Not playing", album: hint, isPlaying: false)
    }
}

/// What the panel draws, read once from the module.
@MainActor
struct NowPlayingShown {
    let content: NowPlayingContent
    /// The track to lay out: the real one, the placeholder while nothing plays, or `nil` for a prompt.
    let track: NowPlayingState?
    /// The app a click brings forward; `nil` = the widget is not clickable.
    let app: SourceApp?
    /// Artwork whose colour blooms through the card (the setting), while a track shows.
    let ambient: SendableImage?

    init(_ module: NowPlayingModule) {
        let state = module.state
        content = NowPlayingContent(hasTrack: state != nil, phase: module.phase, canCheckAgain: module.canCheckAgain)
        switch content {
        case .track: track = state
        case .notPlaying(let hint): track = NowPlayingContent.placeholder(hint: hint)
        case .connect, .notAllowed, .unavailable: track = nil
        }
        app = state == nil ? nil : module.sourceApp
        ambient = module.ambientArtwork ? state?.artwork : nil
    }

    /// Whether the controls act: only for a real track.
    var isLive: Bool { content == .track }

    /// How much of the track lines shows while nothing plays: they read as waiting, not as content.
    static let dimmedOpacity = 0.6
}

extension View {
    /// The track lines while nothing plays: dimmed. The header and the artwork well stay as they are, so the widget
    /// matches its neighbours; the transport is disabled instead, which the system dims.
    func dimmedWhileNotPlaying(_ dimmed: Bool) -> some View {
        opacity(dimmed ? NowPlayingShown.dimmedOpacity : 1)
    }
}

/// What shows when a next step comes before any track: the same words in every size.
struct NowPlayingPrompt: View {
    let module: NowPlayingModule
    let content: NowPlayingContent
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        let button = content.offersButton(in: HomeFit(size))
        switch content {
        case .connect:
            StatePrompt(
                symbol: "music.note", title: "Connect Spotify and Music", message: "Your track and its controls appear here.",
                action: StateAction("Connect", prominence: .accent) { module.connect() }
            )
        case .notAllowed(let app):
            StatePrompt(
                symbol: "lock", title: "Allow Niche to control \(app)",
                message: "Turn on Niche for \(app) in Privacy & Security › Automation.",
                action: button ? StateAction("Open System Settings") { module.openAutomationSettings() } : nil
            )
        case .unavailable(let canCheckAgain):
            StatePrompt(
                symbol: "music.note", title: "Now Playing unavailable", message: "Niche can't read what's playing on this Mac.",
                action: canCheckAgain ? StateAction("Check Again") { module.checkAgain() } : nil
            )
        case .track, .notPlaying:
            EmptyView()
        }
    }
}
