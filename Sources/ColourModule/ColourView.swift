import NotchCore
import SwiftUI

/// The Colour page: the pick button and format choice on the left, the picks in the middle, the contrast of two
/// picks on the right.
struct ColourPage: View {
    let module: ColourModule
    /// `false` lays the picks out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    static let controlsWidth: CGFloat = 124
    static let contrastWidth: CGFloat = 168
    /// The narrowest a pick gets before one fewer fits in a row: room for the longest value beside its swatch.
    static let swatchMinimumWidth: CGFloat = 160

    /// Picks to a row in a page `width` wide, at least one: what is left beside the controls and the contrast card,
    /// two on today's page and in a 3×2 box, three on a page or in a box four columns wide.
    static func swatchColumns(forWidth width: CGFloat) -> Int {
        let room = width - controlsWidth - contrastWidth - 2 * PanelLayout.gap
        return max(1, Int((room + Tokens.Spacing.xs) / (swatchMinimumWidth + Tokens.Spacing.xs)))
    }

    var body: some View {
        let picks = module.picks
        let columns = Self.swatchColumns(forWidth: PanelLayout.roomSize(box: size, tabGrid: tabGrid, drawn: drawnRoom).width)
        HStack(alignment: .top, spacing: PanelLayout.gap) {
            Controls(module: module).frame(width: Self.controlsWidth)
            ZStack {
                if picks.isEmpty {
                    // No button: the one to pick sits beside it.
                    StatePrompt(
                        symbol: "eyedropper", title: ColourCopy.emptyTitle,
                        message: ColourCopy.emptyMessage(format: module.format, copiesOnPick: module.copiesOnPick)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    HStack(alignment: .top, spacing: PanelLayout.gap) {
                        Swatches(module: module, columns: columns, scrolls: scrolls)
                        ContrastCard(module: module).frame(width: Self.contrastWidth)
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// "Pick a Colour" and the format a click copies.
private struct Controls: View {
    let module: ColourModule
    /// `nil` on the tab; the page across all of Home keeps to standard glass, as every widget there does.
    @Environment(\.homeBoxSize) private var boxSize

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            GlassButton(ColourCopy.pickButton, symbol: "eyedropper", prominence: boxSize == nil ? .accent : .standard) {
                Task { await module.pick() }
            }
            .fixedSize()
            .disabled(module.isPicking)
            .accessibilityHint("Shows a magnifier. Click any pixel on screen to pick its colour.")

            SectionHeader("Copy as")
            VStack(spacing: 0) {
                ForEach(ColourFormat.allCases) { format in
                    FormatRow(format: format, selected: module.format == format) { module.setFormat(format) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One choice in the format list: its name, and a check on the one in use.
private struct FormatRow: View {
    let format: ColourFormat
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text(format.label).notchStyle(selected ? .body : .caption).lineLimit(1)
                Spacer(minLength: Tokens.Spacing.xs)
                if selected {
                    Image(systemName: "checkmark")
                        .font(NotchTextStyle.label.font)
                        .foregroundStyle(Tokens.Colors.accent)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .motion(Motion.quick, value: selected)
        .accessibilityLabel("Copy as \(format.label)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The picks, newest first, `columns` to a row.
private struct Swatches: View {
    let module: ColourModule
    let columns: Int
    let scrolls: Bool

    var body: some View {
        let picks = module.picks
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader(module.isComparing ? "Choose two to compare" : "Picks", count: module.isComparing ? nil : "\(picks.count)") {
                HStack(spacing: Tokens.Spacing.xs) {
                    GlassIconButton(
                        "circle.lefthalf.filled", label: module.isComparing ? "Done choosing" : "Choose two to compare",
                        kind: .plain, size: 20, tint: module.isComparing ? .accent : .secondary
                    ) { module.setComparing(!module.isComparing) }
                    GlassIconButton("trash", label: "Clear picks", kind: .plain, size: 20) { module.clear() }
                }
            }
            let grid = SwatchGrid(module: module, picks: picks, columns: columns)
            if scrolls {
                // Down to the panel's edge, which cuts the picks; not sideways, where the controls and the contrast
                // card sit beside them.
                ScrollView(.vertical, showsIndicators: false) { grid }
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
                    .scrollsToEdges(.panel(spacing: Tokens.Spacing.s, edges: .vertical))
            } else {
                Color.clear.overlay(alignment: .topLeading) { grid.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SwatchGrid: View {
    let module: ColourModule
    let picks: [ColourPick]
    let columns: Int

    var body: some View {
        Grid(horizontalSpacing: Tokens.Spacing.xs, verticalSpacing: Tokens.Spacing.xs) {
            ForEach(Array(stride(from: 0, to: picks.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(start..<min(start + columns, picks.count), id: \.self) { index in
                        SwatchCard(pick: picks[index], module: module, isNewest: index == 0)
                            .motionAppear(min(index, 6))
                    }
                    // A short last row keeps its cells the width of the others.
                    ForEach(0..<(columns - min(columns, picks.count - start)), id: \.self) { _ in
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
        // Room for the picks' outlines.
        .padding(1)
    }
}

/// One pick: its colour and its value in the chosen format. Click copies (or chooses it for contrast).
private struct SwatchCard: View {
    let pick: ColourPick
    let module: ColourModule
    let isNewest: Bool

    var body: some View {
        let format = module.format
        let value = pick.colour.formatted(format)
        let copied = module.copiedID == pick.id
        let chosen = module.isComparing && module.selection.isChosen(pick.id)
        Button { module.activate(pick) } label: {
            GlassCard(padding: Tokens.Spacing.xs, spacing: 0, highlighted: copied || chosen, hoverable: true) {
                HStack(spacing: Tokens.Spacing.s) {
                    let swatch = Swatch(colour: pick.colour).frame(width: 22, height: 22)
                    // The newest only, so there is exactly one hero.
                    if isNewest { swatch.notchHero(.colour) } else { swatch }
                    VStack(alignment: .leading, spacing: 1) {
                        ViewThatFits(in: .horizontal) {
                            Text(value.text).notchStyle(.numeric).lineLimit(1).fixedSize()
                            Text(value.compact).notchStyle(.numeric).lineLimit(1)
                        }
                        PickDetail(pick: pick, value: value, copied: copied, chosen: chosen)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .copyAsMenu { module.copy(pick, as: $0) }
        .help(value.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(value))
        .accessibilityHint(module.isComparing ? "Chooses it for the contrast check" : "Copies the value")
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }

    private func accessibilityText(_ value: FormattedColour) -> String {
        if value.clamped { return "\(value.text), clamped to sRGB" }
        if !pick.colour.isInSRGBGamut { return "\(value.text), outside sRGB" }
        return value.text
    }
}

/// A pick's second line: "Copied" for a moment after a click, "Chosen" for contrast, a gamut note, else its age.
struct PickDetail: View {
    let pick: ColourPick
    let value: FormattedColour
    let copied: Bool
    var chosen = false

    var body: some View {
        Group {
            if copied {
                Label("Copied", systemImage: "checkmark").labelStyle(.titleAndIcon)
            } else if chosen {
                Text("Chosen")
            } else if value.clamped {
                Text("Clamped to sRGB")
            } else if !pick.colour.isInSRGBGamut {
                Text("Outside sRGB")
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(Format.age(seconds: context.date.timeIntervalSince(pick.pickedAt)))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
        }
        .notchStyle(.caption)
        .lineLimit(1)
        .contentTransition(.opacity)
    }
}

extension Swatch {
    /// The picked colour itself, in Display P3 so a wide-gamut pick shows as it was measured.
    init(colour: Colour) {
        let p3 = colour.displayP3
        self.init(red: p3[0], green: p3[1], blue: p3[2], in: .displayP3)
    }
}

extension View {
    /// A swatch's menu: copy it in any format, whatever the setting says a click copies.
    func copyAsMenu(_ copy: @escaping (ColourFormat) -> Void) -> some View {
        contextMenu {
            ForEach(ColourFormat.allCases) { format in
                Button("Copy as \(format.label)") { copy(format) }
            }
        }
    }
}

/// Ratio, verdicts and an "Aa" preview each way for the pair being compared.
private struct ContrastCard: View {
    let module: ColourModule

    var body: some View {
        GlassCard {
            SectionHeader("Contrast", symbol: "circle.lefthalf.filled")
            if let (first, second) = module.contrastPair {
                let contrast = Contrast(first.colour, second.colour)
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(contrast.text)
                        .notchStyle(.display)
                        .lineLimit(1)
                        .fixedSize()
                        .contentTransition(.numericText())
                        .accessibilityLabel("Contrast ratio \(contrast.text.replacingOccurrences(of: ":1", with: " to 1"))")
                    Spacer(minLength: 0)
                    TextPreview(text: first.colour, fill: second.colour)
                    TextPreview(text: second.colour, fill: first.colour)
                }
                VerdictGrid(contrast: contrast)
                Text(contrast.involvesClamping ? "Measured on clamped hex" : "\(first.colour.hex) and \(second.colour.hex)")
                    .notchStyle(.caption)
                    .lineLimit(1)
            } else {
                StatePrompt(symbol: "circle.lefthalf.filled", title: emptyTitle)
            }
        }
        .motion(Motion.morph, value: module.contrastPair.map { [$0.0.id, $0.1.id] })
    }

    private var emptyTitle: String {
        if module.isComparing {
            return module.selection.chosen.count == 1 ? "Choose one more swatch" : "Choose two swatches"
        }
        return module.picks.count == 1 ? "Pick one more colour to compare" : "Pick two colours to compare"
    }
}

/// "Aa" in one pick on a fill of the other.
private struct TextPreview: View {
    let text: Colour
    let fill: Colour

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous)
        Text("Aa")
            .font(NotchTextStyle.title.font)
            .foregroundStyle(text.swatchColor)
            .frame(width: 24, height: 24)
            .background(fill.swatchColor, in: shape)
            .overlay { shape.strokeBorder(Tokens.Colors.hairline, lineWidth: 1) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview, \(text.hex) on \(fill.hex)")
    }
}

/// AA and AAA, for normal and large text.
private struct VerdictGrid: View {
    let contrast: Contrast

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Tokens.Spacing.s, verticalSpacing: 2) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Text("Normal").notchStyle(.caption)
                Text("Large").notchStyle(.caption)
            }
            ForEach(Contrast.Level.allCases, id: \.self) { level in
                GridRow {
                    Text(level.rawValue).notchStyle(.body)
                    cell(level, .normal)
                    cell(level, .large)
                }
            }
        }
    }

    private func cell(_ level: Contrast.Level, _ size: Contrast.TextSize) -> some View {
        let passes = contrast.passes(level, size)
        return Image(systemName: passes ? "checkmark.circle.fill" : "xmark.circle")
            .font(NotchTextStyle.caption.font)
            .foregroundStyle(passes ? TintRole.success.color : TintRole.secondary.color)
            .accessibilityLabel("\(level.rawValue) \(size.rawValue) text: \(passes ? "passes" : "fails")")
    }
}

/// Settings pane: the format and copy on pick.
struct ColourSettings: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("Copy as", selection: settings.binding(ColourModule.formatKey)) {
                    ForEach(ColourFormat.allCases) { format in
                        Text("\(format.label): \(ColourSamples.settingsExample.formatted(format).text)").tag(format)
                    }
                }
                Toggle("Copy each pick straight away", isOn: settings.binding(ColourModule.copyOnPickKey))
            } footer: {
                Text(
                    "Hex and RGB clamp colours outside sRGB; OKLCH and Display P3 keep them. The last "
                        + "\(ColourHistory.defaultCapacity) picks are kept on this Mac until cleared."
                )
            }
        }
        .formStyle(.grouped)
    }
}
