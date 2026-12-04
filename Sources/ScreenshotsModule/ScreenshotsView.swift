import NotchCore
import SwiftUI

/// How many whole tiles fit across a page or a Home box, and how wide each is: four on the page and in a 3×2 box,
/// three in a 2×2 box. The tiles share the width, so none is cut at the edge; the rest scroll in from the right.
nonisolated struct ScreenshotsTileFit: Equatable, Sendable {
    /// The narrowest a tile gets before one fewer fits, so its picture stays big enough to tell screenshots apart.
    static let minimumWidth: CGFloat = 130

    /// The narrowest tile whose footer holds the file size beside the largest pixel sizes ("3600 × 2338  2.7 MB").
    static let fileSizeWidth: CGFloat = 150

    let count: Int
    let width: CGFloat

    /// Whether the tiles show the file size: all of them or none, so a strip never mixes footers.
    var showsFileSize: Bool { width >= Self.fileSizeWidth }

    /// On the main actor, as `CardRow`'s margin is.
    @MainActor init(width available: CGFloat) {
        let room = available - 2 * CardRow<EmptyView>.margin, gap = Tokens.Spacing.s
        count = max(1, Int((room + gap) / (Self.minimumWidth + gap)))
        width = ((room - CGFloat(count - 1) * gap) / CGFloat(count)).rounded(.down)
    }

    /// The fit for a Home box of `size`, or the page with `nil`.
    @MainActor init(_ size: HomeSize?) {
        self.init(width: size.map { PanelLayout.boxSize(for: $0).width } ?? PanelLayout.pageSize.width)
    }
}

/// The Screenshots page: a header and one row of tiles, newest first. As many whole tiles as the width holds (four
/// on the page, three in a 2×2 box); older screenshots scroll in from the right. Same card language as the Shelf and
/// Clipboard pages.
struct ScreenshotsPage: View {
    let module: ScreenshotsModule
    /// `false` lays the row out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        let shots = module.screenshots
        let fit = ScreenshotsTileFit(size)
        let state = ScreenshotsState(module)
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader("Screenshots", symbol: "camera.viewfinder") {
                if case .shots = state {
                    Text("Last 24 hours").notchStyle(.caption).lineLimit(1)
                        .transition(.opacity)
                }
            }

            ZStack {
                switch state {
                case .starting:
                    Color.clear
                case .prompt(let prompt):
                    StatePrompt(prompt, module: module)
                        .transition(.opacity)
                case .shots(let previews):
                    VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
                        CardRow(scrolls: scrolls) {
                            ForEach(Array(shots.enumerated()), id: \.element.id) { index, shot in
                                ScreenshotTile(shot: shot, module: module, isHero: index == 0, showsFileSize: fit.showsFileSize)
                                    .frame(width: fit.width)
                                    .motionAppear(min(index, 6))
                                    .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.6).combined(with: .opacity)))
                            }
                        }
                        if let previews {
                            // The kit's prompt lays itself out as one line only in a box one row high, so it is told
                            // it is in one; it takes its own height, leaving the rest to the tiles.
                            StatePrompt(previews, module: module)
                                .environment(\.homeBoxSize, .banner)
                                .fixedSize(horizontal: false, vertical: true)
                                .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: state)
        .task {
            await module.recheckAccess()
            await module.retryUnreadable()
        }
    }
}

/// One screenshot: its age and Copy, the picture, then pixel and file size. Click reveals in Finder, drag takes the
/// file out, and the rest (Copy Text, Convert, Add to Shelf) is in its menu. Copy Text's progress takes the age's place.
struct ScreenshotTile: View {
    let shot: Screenshot
    let module: ScreenshotsModule
    /// The newest tile's picture is where the live activity's thumbnail lands.
    let isHero: Bool
    /// `false` in a narrow strip (2×2), where the pixel size, which tells screenshots apart, needs the footer to itself.
    var showsFileSize = true

    static let actionSize: CGFloat = 20

    var body: some View {
        let result = module.thumbnail(for: shot)
        Button { module.reveal(shot) } label: {
            GlassCard(hoverable: true) {
                HStack(spacing: Tokens.Spacing.xs) {
                    if let outcome = module.textOutcome(for: shot) {
                        Text(ScreenshotsTextNote.text(outcome)).notchStyle(.caption).lineLimit(1)
                            .transition(.opacity)
                    } else {
                        AgeText(since: shot.createdAt)
                            .transition(.opacity)
                    }
                    Spacer(minLength: Tokens.Spacing.xs)
                    // Room for Copy, which sits outside the button.
                    Color.clear.frame(width: Self.actionSize, height: 1)
                }
                .frame(height: Self.actionSize)
                picture(result)
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(shot.pixelSize?.text ?? "").notchStyle(.caption).lineLimit(1)
                    Spacer(minLength: Tokens.Spacing.xs)
                    if showsFileSize {
                        Text(shot.bytes.map(Format.bytes) ?? "").notchStyle(.caption).lineLimit(1).fixedSize()
                    }
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .fileDragSource([shot.url])  // exactly this tile's file
        .contextMenu { ScreenshotMenu(shot: shot, module: module) }
        .overlay(alignment: .topTrailing) {
            GlassIconButton(
                module.isCopied(shot) ? "checkmark" : "doc.on.doc", label: "Copy Image", kind: .plain, size: Self.actionSize
            ) { module.copy(shot) }
                .contentTransition(.symbolEffect(.replace))
                .padding(.top, Tokens.Spacing.m)
                .padding(.trailing, Tokens.Spacing.s)
        }
        .task(id: LoadID(path: shot.dedupeKey, modified: shot.modifiedAt)) { await module.loadThumbnail(for: shot) }
        .help(result == .unreadable ? "No access to this folder" : "Reveal in Finder")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText(result))
        .accessibilityHint("Reveals the file in Finder. Drag to take it elsewhere; more in its menu.")
    }

    /// One load per file and modification date.
    private struct LoadID: Hashable {
        let path: String
        let modified: Date?
    }

    /// The picture fills whatever room is left without ever widening the tile.
    private func picture(_ result: ThumbnailResult?) -> some View {
        Tokens.Colors.cardFill
            .overlay {
                if let image = result?.image {
                    Image(decorative: image.cgImage, scale: 2)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                } else {
                    Image(systemName: result == .unreadable ? "lock" : "photo")
                        .font(NotchTextStyle.display.font)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous)
                    .strokeBorder(Tokens.Colors.hairline, lineWidth: 1)
            }
            .hero(isHero)
    }

    private func accessibilityText(_ result: ThumbnailResult?) -> String {
        var parts = ["Screenshot", shot.name]
        if let size = shot.pixelSize { parts.append(size.text.replacingOccurrences(of: "\u{00D7}", with: "by")) }
        if result == .unreadable { parts.append("no access to its folder") }
        return parts.joined(separator: ", ")
    }
}

private extension View {
    @ViewBuilder func hero(_ on: Bool) -> some View {
        if on { notchHero(.screenshots) } else { self }
    }
}

/// Settings pane: the note beside the notch. The switch is the pane's own, above it.
struct ScreenshotsSettings: View {
    let module: ScreenshotsModule
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Show new screenshots beside the notch", isOn: settings.binding(ScreenshotsModule.showBesideNotchKey))
            } footer: {
                Text("For a few seconds after each screenshot, ready to drag straight out of the menu bar.")
            }
        }
        .formStyle(.grouped)
    }
}
