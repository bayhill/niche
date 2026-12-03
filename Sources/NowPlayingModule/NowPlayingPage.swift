import NotchCore
import SwiftUI

/// Which view Now Playing draws: the card in any Home box, the whole-height card included; the page on its own tab.
enum NowPlayingLayout: Equatable, Sendable {
    case card
    case page

    init(_ size: HomeSize?) { self = size == nil ? .page : .card }
}

/// The module's panel: the card on Home, the page on its own tab.
struct NowPlayingPanel: View {
    let module: NowPlayingModule
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch NowPlayingLayout(size) {
        case .card: NowPlayingCard(module: module)
        case .page: NowPlayingPage(module: module)
        }
    }
}

/// The page (`PanelLayout.pageSize`): large artwork, then the track, its position and the transport beside it.
/// A click on the artwork or the track opens the source app, as on the card.
struct NowPlayingPage: View {
    let module: NowPlayingModule

    /// The artwork fills the page's height inside the card's padding.
    static let artworkSize = PanelLayout.pageSize.height - 2 * Tokens.Spacing.m

    var body: some View {
        let state = module.state
        let app = state == nil ? nil : module.sourceApp
        GlassCard(padding: 0, spacing: 0, ambient: module.ambientArtwork ? state?.artwork : nil, hoverable: app != nil) {
            if let state {
                SourceAppClickArea(app: app, open: module.openSourceApp) {
                    HStack(alignment: .top, spacing: Tokens.Spacing.l) {
                        Artwork(image: state.artwork, size: Self.artworkSize).notchHero(.nowPlaying)
                        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                            NowPlayingHeader(playing: state.isPlaying)
                            TrackLines(state: state)
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(Tokens.Spacing.m)
                }
                // Over the click area, beside the artwork: a click on a button never opens the app; one between
                // them falls through to the click area and does.
                .overlay(alignment: .bottom) {
                    VStack(spacing: Tokens.Spacing.s) {
                        if state.position(at: state.timestamp ?? .now) != nil {
                            PositionRow(state: state).transition(.opacity)
                        }
                        TransportRow(state: state, send: module.send)
                    }
                    .padding(.leading, Tokens.Spacing.m + Self.artworkSize + Tokens.Spacing.l)
                    .padding([.trailing, .bottom], Tokens.Spacing.m)
                }
                .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                    NowPlayingHeader(playing: false)
                    NowPlayingPrompt(module: module).transition(.opacity)
                }
                .padding(Tokens.Spacing.m)
            }
        }
        .motion(Motion.morph, value: state == nil)
    }
}

/// Title, artist and album, larger and with more room than the card's.
private struct TrackLines: View {
    let state: NowPlayingState

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(state.title).notchStyle(.display).lineLimit(1)
            if let artist = state.artist { Text(artist).notchStyle(.title).lineLimit(1) }
            if let album = state.album { Text(album).notchStyle(.caption).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(state.trackKey)
        .transition(.blurReplace)
        .motion(Motion.morph, value: state.trackKey)
    }
}
