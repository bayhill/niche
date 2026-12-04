import ImageEngine
import NotchCore
import SwiftUI

/// The Home widget at two cells or more: a header, then one row per file, in one column (1×2) or two (2×2, 3×2).
struct ConvertCard: View {
    let module: ConvertModule
    let columns: Bool

    var body: some View {
        let running = module.batch?.isRunning == true
        GlassCard(spacing: Tokens.Spacing.s) {
            SectionHeader("Convert", symbol: module.symbol) { ConvertHeaderTrailing(module: module) }

            ZStack(alignment: .top) {
                if module.showingOptions {
                    OptionsPanel(module: module)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                } else if module.rows.isEmpty {
                    ConvertPrompt().transition(.opacity)
                } else if columns {
                    TwoColumnRows(module: module).transition(.opacity)
                } else {
                    RowList(module: module, rows: module.visibleRows).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .motion(Motion.morph, value: module.showingOptions)
        .motion(Motion.morph, value: running)
        .motion(Motion.quick, value: module.options)
    }
}

/// The 1×1 widget: the file converting now, else the last result, or the prompt. No options here: they belong to
/// the larger sizes and the tab.
struct ConvertLatest: View {
    let module: ConvertModule

    var body: some View {
        GlassCard(spacing: Tokens.Spacing.s) {
            SectionHeader("Convert", symbol: module.symbol) {
                if module.batch?.isRunning == true { ConvertProgressCaption(module: module).transition(.opacity) }
            }
            ZStack(alignment: .top) {
                if let row = module.latestRow {
                    RowList(module: module, rows: [row]).transition(.opacity)
                } else {
                    ConvertPrompt().transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .motion(Motion.morph, value: module.batch?.isRunning == true)
    }
}

/// What every size and the tab say before anything is converted.
struct ConvertPrompt: View {
    var body: some View {
        StatePrompt(symbol: "photo", title: "Drop images on the notch", message: "PNG, JPEG and HEIC images become WebP.")
    }
}

/// "2/5" while a batch runs.
struct ConvertProgressCaption: View {
    let module: ConvertModule

    var body: some View {
        Text(module.headerTrailing)
            .notchStyle(.captionNumeric)
            .lineLimit(1)
            .contentTransition(.numericText())
            .accessibilityLabel("\(module.batch?.completed ?? 0) of \(module.batch?.total ?? 0) converted")
    }
}

/// The header's right side, on the card and the page: the count while working, otherwise the format, then the
/// button that shows the options.
struct ConvertHeaderTrailing: View {
    let module: ConvertModule

    var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Group {
                if module.batch?.isRunning == true {
                    ConvertProgressCaption(module: module)
                } else {
                    Text(module.headerTrailing)
                        .notchStyle(.caption)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .accessibilityLabel(ConvertSettings.summary(module.options))
                }
            }
            .transition(.opacity)
            GlassIconButton(
                "slider.horizontal.3", label: module.showingOptions ? "Hide Options" : "Show Options", kind: .plain,
                size: 20, tint: module.showingOptions ? .accent : .secondary
            ) {
                Motion.animate(Motion.morph) { module.showingOptions.toggle() }
            }
        }
    }
}

/// Up to `pageLimit` rows in two columns of equal width, read down the first, then the second; the second stays
/// empty until a fourth row arrives, so the first never reflows.
struct TwoColumnRows: View {
    let module: ConvertModule

    var body: some View {
        let rows = ConvertRowWindow.rows(module.rows, limit: ConvertModule.pageLimit)
        let perColumn = ConvertModule.visibleLimit
        HStack(alignment: .top, spacing: Tokens.Spacing.l) {
            RowList(module: module, rows: Array(rows.prefix(perColumn))).frame(maxWidth: .infinity)
            RowList(module: module, rows: Array(rows.dropFirst(perColumn))).frame(maxWidth: .infinity)
        }
    }
}

/// Rows in the order given, newest batch first; finished ones reveal their file on click.
struct RowList: View {
    let module: ConvertModule
    let rows: [ConvertRow]

    var body: some View {
        let hero = module.heroRowID
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                FileRow(row: row, isHero: row.id == hero) { module.open(row) }
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    .motionAppear(index)
            }
        }
        .motion(Motion.morph, value: rows.map(\.id))
    }
}

/// One file in any state: waiting, converting (a ring in the leading slot), done, failed.
/// Finished rows reveal the file on click and drag out as files.
private struct FileRow: View {
    let row: ConvertRow
    let isHero: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if case .converting(let progress) = row.state {
                ResultRow(title: row.name, detail: row.detail) { ring(progress) }
                    .transition(.opacity)
            } else {
                let failed = if case .failed = row.state { true } else { false }
                ResultRow(
                    thumbnail: row.thumbnail, symbol: failed ? "exclamationmark.triangle" : "photo",
                    symbolTint: failed ? .warning : .secondary, title: row.name, detail: row.detail,
                    trailing: row.figure, trailingTint: row.figureTint
                )
                .transition(.opacity)
            }
        }
        .buttonStyle(RowButtonStyle())
        .allowsHitTesting(row.output != nil)
        .fileDragSource(row.output.map { [$0] } ?? [])
        .rowBleed()
        .motion(Motion.morph, value: row.state)
        .help(help)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func ring(_ progress: Double?) -> some View {
        let ring = Group {
            if let progress {
                ProgressRing(progress: progress, size: 16, lineWidth: 2)
            } else {
                SpinnerRing(size: 16)
            }
        }
        if isHero { ring.notchHero(.convert) } else { ring }
    }

    private var help: String {
        // A failure's reason rarely fits the row's detail line; the help shows it whole.
        let reason: [String] = if case .failed(let reason) = row.state { [reason] } else { [] }
        let lines = (row.output != nil ? ["Click to reveal in Finder, or drag out"] : []) + reason + row.notes
        return lines.joined(separator: "\n")
    }
}

/// Inline options, so nothing requires leaving the card.
struct OptionsPanel: View {
    let module: ConvertModule

    var body: some View {
        let o = module.options
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text("Quality").notchStyle(.body)
                Spacer(minLength: Tokens.Spacing.xs)
                GlassIconButton("minus", label: "Lower quality", kind: .plain, size: 20) { change { module.stepQuality(by: -1) } }
                    .disabled(o.lossless || o.quality <= 0)
                Text("\(o.quality)")
                    .notchStyle(.numeric)
                    .contentTransition(.numericText(value: Double(o.quality)))
                    .frame(minWidth: 22)
                GlassIconButton("plus", label: "Higher quality", kind: .plain, size: 20) { change { module.stepQuality(by: 1) } }
                    .disabled(o.lossless || o.quality >= 100)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .opacity(o.lossless ? 0.4 : 1)

            OptionButton(label: "Lossless", value: o.lossless ? "On" : "Off", active: o.lossless) { change { module.toggleLossless() } }
            OptionButton(label: "Max size", value: ConvertSettings.edgeLabel(o.maxPixelEdge), active: o.maxPixelEdge != nil) {
                change { module.cycleMaxEdge() }
            }
            OptionButton(label: "Metadata", value: o.stripMetadata ? "Strip" : "Keep", active: !o.stripMetadata) {
                change { module.toggleStripMetadata() }
            }
        }
        .rowBleed()
    }

    private func change(_ body: () -> Void) { Motion.animate(Motion.quick, body) }
}

private struct OptionButton: View {
    let label: String
    let value: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text(label).notchStyle(.body)
                Spacer(minLength: Tokens.Spacing.xs)
                Text(value)
                    .font(NotchTextStyle.numeric.font)
                    .foregroundStyle(active ? Tokens.Colors.accent : Tokens.Colors.textSecondary)
                    .contentTransition(.numericText())
                Image(systemName: "chevron.up.chevron.down")
                    .font(NotchTextStyle.label.font)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
            .frame(height: 20)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// Settings window pane.
struct ConvertSettingsForm: View {
    let settings: SettingsStore

    var body: some View {
        let lossless = settings.get(ConvertSettings.lossless)
        let quality = Binding<Double>(
            get: { Double(settings.get(ConvertSettings.quality)) },
            set: { settings.set(ConvertSettings.quality, Int($0.rounded())) }
        )
        let keepMetadata = Binding<Bool>(
            get: { !settings.get(ConvertSettings.stripMetadata) },
            set: { settings.set(ConvertSettings.stripMetadata, !$0) }
        )
        Form {
            Section {
                Toggle("Lossless", isOn: settings.binding(ConvertSettings.lossless))
                LabeledContent("Quality") {
                    HStack {
                        Slider(value: quality, in: 0...100, step: Double(ConvertSettings.qualityStep))
                        Text("\(settings.get(ConvertSettings.quality))").monospacedDigit().frame(minWidth: 28, alignment: .trailing)
                    }
                }
                .disabled(lossless)
                Picker("Maximum size", selection: settings.binding(ConvertSettings.maxPixelEdge)) {
                    ForEach(ConvertSettings.maxEdgeChoices, id: \.self) { edge in
                        Text(edge.map { "\($0) px longest edge" } ?? "Original size").tag(edge)
                    }
                }
                Toggle("Keep metadata", isOn: keepMetadata)
            } header: {
                Text("WebP output")
            } footer: {
                Text("Images dropped on the notch are converted with these settings. The WebP is saved next to the original; if that folder can\u{2019}t be written, or the image has no file, it goes to Downloads. Keeping metadata embeds the colour profile and the camera\u{2019}s EXIF data, including location.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
