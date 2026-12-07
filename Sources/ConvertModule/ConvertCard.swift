import ImageEngine
import NotchCore
import SwiftUI

/// The Home widget at two rows or more: a header, then one row per file, in one column one cell wide or two
/// otherwise, each as many rows as the box's height holds.
struct ConvertCard: View {
    let module: ConvertModule
    let columns: Bool
    /// Whole rows in each column (`ConvertLayout.rowsPerColumn`).
    let rowsPerColumn: Int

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
                    ColumnRows(module: module, columns: 2, perColumn: rowsPerColumn).transition(.opacity)
                } else {
                    RowList(module: module, rows: ConvertRowWindow.rows(module.rows, limit: rowsPerColumn)).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .motion(Motion.morph, value: module.showingOptions)
        .motion(Motion.morph, value: running)
        .motion(Motion.quick, value: module.options)
    }
}

/// The widget one row high: the file converting now, else the last result, or the prompt. No options here: they
/// belong to the larger sizes and the tab.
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

/// Up to `perColumn` rows in each of `columns` columns of equal width, read down the first, then the next; a column
/// stays empty until the one before it is full, so the earlier ones never reflow.
struct ColumnRows: View {
    let module: ConvertModule
    let columns: Int
    let perColumn: Int

    var body: some View {
        let rows = ConvertRowWindow.rows(module.rows, limit: columns * perColumn)
        HStack(alignment: .top, spacing: Tokens.Spacing.l) {
            ForEach(0..<columns, id: \.self) { column in
                RowList(module: module, rows: Array(rows.dropFirst(column * perColumn).prefix(perColumn)))
                    .frame(maxWidth: .infinity)
            }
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
                FileRow(
                    row: row, isHero: row.id == hero, options: ConvertSettings.summary(module.options),
                    convertAgain: module.canConvertAgain(row) ? { module.convertAgain(row) } : nil
                ) { module.open(row) }
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    .motionAppear(index)
            }
        }
        .motion(Motion.morph, value: rows.map(\.id))
    }
}

/// One file in any state: waiting, converting (a ring in the leading slot), done, failed.
/// Finished rows reveal the file on click and drag out as files; their context menu converts them again with the
/// current options.
private struct FileRow: View {
    let row: ConvertRow
    let isHero: Bool
    /// The current options, as the context menu names them.
    let options: String
    let convertAgain: (() -> Void)?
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
        .contextMenu {
            if let convertAgain {
                Section(options) { Button("Convert Again", action: convertAgain) }
            }
        }
        .motion(Motion.morph, value: row.state)
        .help(help)
        .accessibilityElement(children: .combine)
    }

    private func ring(_ progress: Double?) -> some View {
        Group {
            if let progress {
                ProgressRing(progress: progress, size: 16, lineWidth: 2)
            } else {
                SpinnerRing(size: 16)
            }
        }
        .notchHero(.convert, if: isHero)
    }

    private var help: String {
        // A failure's reason rarely fits the row's detail line; the help shows it whole.
        let reason: [String] = if case .failed(let reason) = row.state { [reason] } else { [] }
        let lines = (row.output != nil ? ["Click to reveal in Finder, or drag out"] : []) + reason + row.notes
        return lines.joined(separator: "\n")
    }
}

/// Inline options, so nothing requires leaving the card: a stepper for the quality, then native menus.
struct OptionsPanel: View {
    let module: ConvertModule

    var body: some View {
        let o = module.options
        let settings = module.settings
        VStack(spacing: Tokens.Spacing.xs) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text("Quality").notchStyle(.body)
                Spacer(minLength: Tokens.Spacing.xs)
                GlassIconButton("minus", label: "Lower Quality", kind: .plain, size: 20) { change { module.stepQuality(by: -1) } }
                    .disabled(o.lossless || o.quality <= 0)
                Text("\(o.quality)")
                    .notchStyle(.numeric)
                    .contentTransition(.numericText(value: Double(o.quality)))
                    .frame(minWidth: 22)
                GlassIconButton("plus", label: "Higher Quality", kind: .plain, size: 20) { change { module.stepQuality(by: 1) } }
                    .disabled(o.lossless || o.quality >= 100)
            }
            .frame(height: 22)
            .opacity(o.lossless ? 0.4 : 1)

            MenuRow(label: "Lossless", value: settings.binding(ConvertSettings.lossless), choices: [.init(false, "Off"), .init(true, "On")])
            MenuRow(
                label: "Max size", value: settings.binding(ConvertSettings.maxPixelEdge),
                choices: ConvertSettings.maxEdgeChoices.map { .init($0, ConvertSettings.edgeLabel($0)) }
            )
            MenuRow(
                label: "Metadata", value: settings.binding(ConvertSettings.stripMetadata),
                choices: [.init(true, "Strip"), .init(false, "Keep")]
            )
        }
    }

    private func change(_ body: () -> Void) { Motion.animate(Motion.quick, body) }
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
                        Text(edge.map { "\($0) px Longest Edge" } ?? "Original Size").tag(edge)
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
