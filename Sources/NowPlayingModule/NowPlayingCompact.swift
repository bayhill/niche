import NotchCore
import SwiftUI

/// One row under the header, for a box one cell high: artwork, the title and play/pause at 1×1; the artist and the
/// whole transport as well when the box is wider. While nothing plays it keeps that layout, dimmed, with
/// "Not playing".
struct NowPlayingCompact: View {
    let module: NowPlayingModule
    /// Two or more columns: the artist (or the album) under the title, and previous and next beside play/pause.
    let wide: Bool

    /// Fills the row a cell leaves under the header (63 − 16 − 8 pt) and lines up with the 32 pt play/pause.
    static let artworkSize: CGFloat = 36
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        let shown = NowPlayingShown(module)
        let insets = PanelLayout.cardInsets(for: size)
        // Zero card padding: the content carries it, so the click area behind it covers the margins too.
        GlassCard(padding: 0, spacing: 0, ambient: shown.ambient, hoverable: shown.app != nil) {
            if let track = shown.track {
                VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                    NowPlayingHeader(playing: track.isPlaying)
                    SourceAppClickArea(app: shown.app, open: module.openSourceApp) {
                        HStack(spacing: Tokens.Spacing.s) {
                            Artwork(image: track.artwork, size: Self.artworkSize).notchHero(.nowPlaying)
                            lines(track).dimmedWhileNotPlaying(!shown.isLive)
                            // The controls' room, so the lines know how much is left for them.
                            transport(track, send: { _ in }).hidden().accessibilityHidden(true)
                        }
                        .frame(maxHeight: .infinity)
                    }
                    // Over the click area: a click on a button never opens the app; one beside them does.
                    .overlay(alignment: .trailing) { transport(track, send: module.send).disabled(!shown.isLive) }
                }
                .padding(insets)
                .background {
                    // Behind the header and the margins: a click there opens the app too, as on the card.
                    if shown.app != nil {
                        Color.clear.contentShape(Rectangle()).onTapGesture { module.openSourceApp() }.accessibilityHidden(true)
                    }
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

    private func lines(_ track: NowPlayingState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title).notchStyle(.title).lineLimit(1)
            if wide, let detail = track.artist ?? track.album { Text(detail).notchStyle(.caption).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(track.trackKey)
        .transition(.blurReplace)
        .motion(Motion.morph, value: track.trackKey)
    }

    private func transport(_ track: NowPlayingState, send: @escaping (MediaCommand) -> Void) -> some View {
        TransportRow(state: track, send: send, playPauseOnly: !wide)
    }
}
