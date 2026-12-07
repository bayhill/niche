import NotchCore
import SwiftUI

/// How many whole tiles fit across a page or a Home box, and how wide each is: four on today's page and in a
/// 3×2 box, three in a 2×2 box, five on a page four columns wide, where a tile keeps the file size it has on
/// today's page. Three rows tall, they widen in step to keep their
/// shape: three across three columns, four across four. They share the width, so none is cut at the edge; the
/// rest scroll in from the right.
nonisolated struct ScreenshotsTileFit: Equatable, Sendable {
    /// The narrowest a tile gets before one fewer fits, so its picture stays big enough to tell screenshots apart.
    static let minimumWidth: CGFloat = 130

    /// The narrowest tile whose footer holds the file size beside the largest pixel sizes ("3600 × 2338  2.7 MB").
    static let fileSizeWidth: CGFloat = 150

    let count: Int
    let width: CGFloat

    /// Whether the tiles show the file size: all of them or none, so a strip never mixes footers.
    var showsFileSize: Bool { width >= Self.fileSizeWidth }

    /// - Parameters:
    ///   - height: the room's height. Taller than a page of two rows, the narrowest grows with it, so the tiles keep
    ///     their shape rather than turning into slivers: three rows fit fewer, wider ones.
    ///   - floor: the narrowest a tile gets whatever the height.
    init(width available: CGFloat, height: CGFloat = PanelLayout.pageSize.height, floor: CGFloat = Self.minimumWidth) {
        let room = available - 2 * CardRow<EmptyView>.margin, gap = Tokens.Spacing.s
        let narrowest = max(floor, (Self.minimumWidth * max(1, height / PanelLayout.pageSize.height)).rounded(.down))
        count = max(1, Int((room + gap) / (narrowest + gap)))
        width = ((room - CGFloat(count - 1) * gap) / CGFloat(count)).rounded(.down)
    }

    /// The fit for a Home box of `size`, or with `nil` the page for a tab's grid (`tabGrid`). A tab's tiles are never
    /// too narrow for the file size, which today's tab shows, so a larger tab never shows less of each.
    /// `drawn` is the box as Home draws it (`\.homeBoxRoom`), wider than its cells where Home fills its width.
    init(_ size: HomeSize?, tabGrid: HomeSize = HomeGrid.standard, drawn: CGSize? = nil) {
        let room = PanelLayout.roomSize(box: size, tabGrid: tabGrid, drawn: drawn)
        self.init(width: room.width, height: room.height, floor: size == nil ? Self.fileSizeWidth : Self.minimumWidth)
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
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    var body: some View {
        let shots = module.screenshots
        let fit = ScreenshotsTileFit(size, tabGrid: tabGrid, drawn: drawnRoom)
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
                            // One line in its own height, leaving the rest to the tiles.
                            StatePrompt(previews, module: module, form: .line)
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
            // A tile among others, not the widget's own card: the same margin wherever it is drawn.
            GlassCard(padding: Tokens.Spacing.m, hoverable: true) {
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
            .notchHero(.screenshots, if: isHero)
    }

    private func accessibilityText(_ result: ThumbnailResult?) -> String {
        var parts = ["Screenshot", shot.name]
        if let size = shot.pixelSize { parts.append(size.text.replacingOccurrences(of: "\u{00D7}", with: "by")) }
        if result == .unreadable { parts.append("no access to its folder") }
        return parts.joined(separator: ", ")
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
