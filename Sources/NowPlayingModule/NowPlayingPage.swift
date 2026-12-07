import NotchCore
import SwiftUI

/// The module's panel: one row in a box one cell high, the card in one a cell wide, the page in any box at least 2×2
/// and on its own tab.
struct NowPlayingPanel: View {
    let module: NowPlayingModule
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch NowPlayingLayout(size) {
        case .small: NowPlayingCompact(module: module, wide: false)
        case .strip: NowPlayingCompact(module: module, wide: true)
        case .card: NowPlayingCard(module: module)
        case .page: NowPlayingPage(module: module)
        }
    }
}

/// The page (its tab, and a box at least 2×2): large artwork, then the track, its position and the
/// transport beside it. A click on the artwork or the track opens the source app, as on the card. While nothing plays
/// it keeps that layout, dimmed, with "Not playing".
struct NowPlayingPage: View {
    let module: NowPlayingModule
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    /// The room the track lines and the transport keep beside the artwork: what they have at 2×2.
    static let trackWidth: CGFloat = 222

    /// The artwork's side in a box of `size` (with `nil`, the tab, for its grid `tabGrid`): the room's height inside
    /// the card's margins, as long as that leaves the track its room, so it grows in a box or on a tab three rows tall.
    /// `drawn` is the box as Home draws it (`\.homeBoxRoom`), wider than its cells where Home fills its width.
    static func artworkSize(for size: HomeSize?, tabGrid: HomeSize = HomeGrid.standard, drawn: CGSize? = nil) -> CGFloat {
        let box = PanelLayout.roomSize(box: size, tabGrid: tabGrid, drawn: drawn)
        let insets = PanelLayout.cardInsets(for: size)
        let tall = box.height - insets.top - insets.bottom
        let wide = box.width - insets.leading - insets.trailing - Tokens.Spacing.l - trackWidth
        return max(0, min(tall, wide))
    }

    var body: some View {
        let shown = NowPlayingShown(module)
        let insets = PanelLayout.cardInsets(for: size)
        let artworkSize = Self.artworkSize(for: size, tabGrid: tabGrid, drawn: drawnRoom)
        GlassCard(padding: 0, spacing: 0, ambient: shown.ambient, hoverable: shown.app != nil) {
            if let track = shown.track {
                SourceAppClickArea(app: shown.app, open: module.openSourceApp) {
                    HStack(alignment: .top, spacing: Tokens.Spacing.l) {
                        Artwork(image: track.artwork, size: artworkSize).notchHero(.nowPlaying)
                        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                            NowPlayingHeader(playing: track.isPlaying)
                            TrackLines(state: track).dimmedWhileNotPlaying(!shown.isLive).frame(maxHeight: .infinity, alignment: .top)
                            // The controls' room, so the track lines know how much is left for them.
                            Controls(state: track, send: { _ in }).hidden().accessibilityHidden(true)
                        }
                    }
                    .padding(insets)
                }
                // Over the click area, beside the artwork: a click on a button never opens the app; one between
                // them falls through to the click area and does.
                .overlay(alignment: .bottom) {
                    Controls(state: track, send: module.send)
                        .disabled(!shown.isLive)
                        .padding(.leading, insets.leading + artworkSize + Tokens.Spacing.l)
                        .padding(.trailing, insets.trailing)
                        .padding(.bottom, insets.bottom)
                }
                .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                    NowPlayingHeader(playing: false)
                    NowPlayingPrompt(module: module, content: shown.content).transition(.opacity)
                }
                .padding(insets)
            }
        }
        .motion(Motion.morph, value: shown.content)
    }
}

/// The position, when the source reports one, and the transport.
private struct Controls: View {
    let state: NowPlayingState
    let send: (MediaCommand) -> Void

    var body: some View {
        VStack(spacing: Tokens.Spacing.s) {
            if state.position(at: state.timestamp ?? .now) != nil {
                PositionRow(state: state).transition(.opacity)
            }
            TransportRow(state: state, send: send).frame(maxWidth: .infinity)
        }
    }
}

/// Title, artist and album, larger and with more room than the card's. A long title takes a second line when the
/// page has the room for it, and stays on one otherwise.
private struct TrackLines: View {
    let state: NowPlayingState

    var body: some View {
        ViewThatFits(in: .vertical) {
            lines(titleLines: 2)
            lines(titleLines: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(state.trackKey)
        .transition(.blurReplace)
        .motion(Motion.morph, value: state.trackKey)
    }

    private func lines(titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(state.title).notchStyle(.display).lineLimit(titleLines)
            if let artist = state.artist { Text(artist).notchStyle(.title).lineLimit(1) }
            if let album = state.album { Text(album).notchStyle(.caption).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
