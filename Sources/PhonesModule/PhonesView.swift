import NotchCore
import SwiftUI

/// The wide card on Home: the header with the build's state, up to three rows (phones, and a failed
/// build's reason), then the app servers when there is room. Everything truncates; nothing grows the card.
struct PhonesCard: View {
    let module: PhonesModule
    var size: HomeSize = .large

    var body: some View {
        // Ticks once a second, so a build's time and a start's wait run on between readings.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            switch HomeFit(size, fullIsPage: true) {
            case .large, .page: PhonesCardContent(card: module.card, perform: module.perform)
            case .column:
                PhonesColumnContent(card: module.card, maxRows: PhonesColumnContent.maxRows(rows: size.rows), perform: module.perform)
            // 1×1 is below its minimums; were it given, the strip's one row is what fits.
            case .strip, .small: PhonesStripContent(card: module.card, perform: module.perform)
            }
        }
        .onAppear { module.cardAppeared() }
        .onDisappear { module.cardDisappeared() }
    }
}

/// The card drawn from its model; `perform` runs a button's action.
struct PhonesCardContent: View {
    let card: PhonesCardModel
    let perform: (CardAction) -> Void

    var body: some View {
        GlassCard {
            SectionHeader(PhonesCopy.title, symbol: "iphone.gen3") {
                if let build = card.build {
                    BuildStatus(line: build, isHero: true, perform: perform).transition(.opacity)
                }
            }
            if let empty = card.emptyTitle {
                Group {
                    // Alone, the state before any content: the whole box under the header, with the message. Above a
                    // build's row it is one line among the rows, as a prompt's stack would push the row out of the box.
                    if card.rows.isEmpty {
                        StatePrompt(symbol: "iphone.gen3", title: empty, message: card.emptyMessage)
                    } else {
                        EmptyState(symbol: "iphone.gen3", title: empty, compact: true).frame(height: 30)
                    }
                }
                .notchHero(.phones, if: card.build == nil)
                .transition(.opacity)
            }
            ForEach(Array(card.rows.enumerated()), id: \.element.id) { index, row in
                PhoneRowView(
                    row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0,
                    detailLines: HomeFit.large.phoneDetailLines(rows: card.rows.count), perform: perform
                )
                .motionAppear(index)
            }
            if card.emptyTitle == nil || !card.rows.isEmpty { Spacer(minLength: 0) }
            if let servers = card.servers {
                ServerLineView(line: servers, perform: perform).transition(.opacity)
            }
        }
        .motion(Motion.morph, value: card)
    }
}

extension HomeFit {
    /// Lines for a phone's state: more when it is the box's only row, which leaves the room, so a reason such as
    /// "Unlock it and check the cable" is not cut (three in the narrow column, two beside the 2×2's buttons); one
    /// otherwise. A failed build's row has two wherever it is.
    func phoneDetailLines(rows: Int) -> Int {
        guard rows == 1 else { return 1 }
        return self == .column ? 3 : 2
    }
}

/// The one-column card: the build in the header, then a phone for each cell of height (two at 1×2, three at 1×3),
/// each its name with Restart App at the right, its state line, and its buttons under them.
struct PhonesColumnContent: View {
    let card: PhonesCardModel
    var maxRows = 2
    let perform: (CardAction) -> Void

    /// One stacked phone for each row of cells, at most the rows the card's model holds; more are on the tab.
    static func maxRows(rows: Int) -> Int { min(max(rows, 2), PhonesCardModel.maxRows) }

    /// The first rows, except that a failed build's row (with Ask Claude to Fix It) takes the last place.
    static func rows(_ card: PhonesCardModel, maxRows: Int = 2) -> [PhonesCardModel.Row] {
        let phones = card.rows.filter { !$0.isStacked }
        guard let build = card.rows.first(where: \.isStacked) else { return Array(phones.prefix(maxRows)) }
        return Array(phones.prefix(maxRows - 1)) + [build]
    }

    var body: some View {
        GlassCard {
            if let build = card.build {
                BuildStatus(line: build, isHero: true, perform: perform).transition(.opacity)
            } else {
                SectionHeader(PhonesCopy.title, symbol: "iphone.gen3")
            }
            let rows = Self.rows(card, maxRows: maxRows)
            if let empty = card.emptyTitle {
                Group {
                    // Alone, the state before any content, its title only: the column's two lines of message would
                    // cut every one of its sentences. Above a build's row, the symbol over the title alone, which
                    // shrinks to leave the row its room: a prompt's stack does not.
                    if rows.isEmpty {
                        StatePrompt(symbol: "iphone.gen3", title: empty)
                    } else {
                        EmptyState(symbol: "iphone.gen3", title: empty)
                    }
                }
                .notchHero(.phones, if: card.build == nil)
                .transition(.opacity)
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                StackedPhoneRow(
                    row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0,
                    detailLines: row.isStacked ? 2 : HomeFit.column.phoneDetailLines(rows: rows.count),
                    keepsLines: rows.count == 1, perform: perform
                )
                .motionAppear(index)
            }
            if card.emptyTitle == nil || !rows.isEmpty { Spacer(minLength: 0) }
        }
        .motion(Motion.morph, value: card)
    }
}

/// The 2×1 card: one row of Home. With a build, the build over the first phone; without, the first two phones.
struct PhonesStripContent: View {
    let card: PhonesCardModel
    let perform: (CardAction) -> Void

    var body: some View {
        // Two phone rows fill the box only with nothing between them; a build's line over one phone keeps a gap.
        GlassCard(spacing: card.build == nil ? 0 : Tokens.Spacing.xs) {
            if let build = card.build {
                BuildStatus(line: build, isHero: true, perform: perform).transition(.opacity)
            }
            if let empty = card.emptyTitle {
                // One row of Home: the prompt draws its title alone, beside its button if it had one.
                StatePrompt(symbol: "iphone.gen3", title: empty).notchHero(.phones, if: card.build == nil).transition(.opacity)
            }
            let rows = card.rows.filter { !$0.isStacked }.prefix(card.build == nil ? 2 : 1)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                PhoneRowView(row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0, perform: perform)
                    .motionAppear(index)
            }
            // The prompt takes the room under the build itself.
            if card.emptyTitle == nil { Spacer(minLength: 0) }
        }
        .motion(Motion.morph, value: card)
    }
}

/// One phone in a narrow column: the mark, its name, and Restart App (or dismiss) at the right; the state line under
/// it; then the buttons and the menu of what it can run: Switch To, or Run while it runs nothing.
private struct StackedPhoneRow: View {
    let row: PhonesCardModel.Row
    let isHero: Bool
    let detailLines: Int
    /// Takes every one of `detailLines` even when the column is short of room: only for the column's lone row, as
    /// two rows with their buttons fill it.
    let keepsLines: Bool
    let perform: (CardAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Tokens.Spacing.s) {
                PhoneMark(mark: row.mark).frame(width: 14).notchHero(.phones, if: isHero)
                Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: Tokens.Spacing.xs)
                if let restart = row.restart { RestartIcon(restart: restart, size: 22, perform: perform) }
                if let dismiss = row.dismiss {
                    GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 22) { perform(dismiss) }
                }
            }
            Group {
                Text(row.detail).notchStyle(.caption).lineLimit(detailLines).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: keepsLines)
                if !row.buttons.isEmpty || !row.choices.isEmpty {
                    HStack(spacing: Tokens.Spacing.xs) {
                        ForEach(row.buttons) { button in
                            GlassButton(button.title, symbol: button.symbol, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                                .lineLimit(1)
                                .help(button.help ?? "")
                        }
                        RunMenu(row: row, perform: perform)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.leading, 14 + Tokens.Spacing.s)
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityHint(row.help ?? "")
    }
}

/// A row's mark: a status dot, or a symbol for a build.
private struct PhoneMark: View {
    let mark: PhonesCardModel.Row.Mark

    var body: some View {
        switch mark {
        case .dot(let tone, let pulsing):
            StatusDot(tone.tint, pulsing: pulsing)
        case .symbol(let symbol, let tone):
            Image(systemName: symbol).font(NotchTextStyle.body.font).foregroundStyle(tone.tint.color)
        }
    }
}

extension PhonesCardModel.Tone {
    var tint: TintRole {
        switch self {
        case .live: .success
        case .other, .problem: .warning
        case .working: .accent
        case .off: .secondary
        }
    }
}

/// The header's build: a ring while it runs, a mark once it ended, the phase and the time.
private struct BuildStatus: View {
    let line: PhonesCardModel.BuildLine
    let isHero: Bool
    /// The glyph's column, lined up with the rows' marks on the page; its own width in the card's header.
    var markWidth: CGFloat?
    let perform: (CardAction) -> Void

    var body: some View {
        HStack(spacing: markWidth == nil ? Tokens.Spacing.xs : Tokens.Spacing.s) {
            glyph.frame(width: markWidth).notchHero(.phones, if: isHero)
            Text(line.text).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                .contentTransition(.numericText())
            if line.canDismiss {
                GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 16) {
                    perform(.dismissBuild(sessionID: line.sessionID, platform: line.platform))
                }
            }
        }
    }

    @ViewBuilder private var glyph: some View {
        switch line.state {
        case .running(let progress?):
            ProgressRing(progress: progress, size: 11, lineWidth: 2)
        case .running(nil):
            SpinnerRing(size: 11)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(NotchTextStyle.caption.font)
                .foregroundStyle(TintRole.warning.color)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(NotchTextStyle.caption.font)
                .foregroundStyle(TintRole.success.color)
                .symbolEffect(.bounce, value: line.text)
        }
    }
}

/// One phone, or a failed build: a mark, two lines, the buttons at the end. A stacked row (a failed build) puts its
/// detail under the title and the buttons, across the whole row, so the reason is not cut beside them.
private struct PhoneRowView: View {
    let row: PhonesCardModel.Row
    let isHero: Bool
    /// Lines for the state beside the buttons; the row grows from 30 pt for a second.
    var detailLines = 1
    let perform: (CardAction) -> Void

    var body: some View {
        Group {
            if row.isStacked {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Tokens.Spacing.s) {
                        mark.frame(width: 14).notchHero(.phones, if: isHero)
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Tokens.Spacing.xs)
                        buttons
                    }
                    // Two lines at most: the longest reason fits the card's width in two.
                    Text(row.detail).notchStyle(.caption).lineLimit(2).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 14 + Tokens.Spacing.s)
                }
            } else {
                HStack(spacing: Tokens.Spacing.s) {
                    mark.frame(width: 14).notchHero(.phones, if: isHero)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Text(row.detail).notchStyle(.caption).lineLimit(detailLines).truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: detailLines > 1)
                    }
                    Spacer(minLength: Tokens.Spacing.xs)
                    buttons
                }
                .frame(minHeight: 30)
                .frame(height: detailLines == 1 ? 30 : nil)
            }
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityHint(row.help ?? "")
    }

    @ViewBuilder private var buttons: some View {
        ForEach(row.buttons) { button in
            GlassButton(button.title, symbol: button.symbol, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .help(button.help ?? "")
        }
        RunMenu(row: row, perform: perform).layoutPriority(1)
        // At the end, after what switches the phone elsewhere.
        if let restart = row.restart { RestartIcon(restart: restart, size: 22, perform: perform).layoutPriority(1) }
        if let dismiss = row.dismiss {
            GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 22) { perform(dismiss) }
                .layoutPriority(1)
        }
    }

    @ViewBuilder private var mark: some View {
        switch row.mark {
        case .dot(let tone, let pulsing):
            StatusDot(tone.tint, pulsing: pulsing)
        case .symbol(let symbol, let tone):
            Image(systemName: symbol).font(NotchTextStyle.body.font).foregroundStyle(tone.tint.color)
        }
    }
}

/// The app servers in one line, or the session that has none, with Start one.
private struct ServerLineView: View {
    let line: PhonesCardModel.ServerLine
    /// One on the card, where the line has a fixed place; two on the page, which has the room.
    var lines = 1
    let perform: (CardAction) -> Void

    var body: some View {
        HStack(spacing: Tokens.Spacing.s) {
            StatusDot(line.tone.tint, pulsing: line.tone == .working, size: 6).frame(width: 14)
            Text(line.text).notchStyle(.caption).lineLimit(lines).truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: lines > 1)
            Spacer(minLength: Tokens.Spacing.xs)
            if let button = line.button {
                GlassButton(button.title, symbol: button.symbol, prominence: button.prominent ? .accent : .standard) {
                    perform(button.action)
                }
                .lineLimit(1).fixedSize().layoutPriority(1)
                .help(button.help ?? "")
                .contentTransition(.numericText())
            }
        }
        .frame(minHeight: 28)
        .frame(height: lines == 1 ? 28 : nil)
        .help(line.help ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityHint(line.help ?? "")
    }
}

// MARK: - The page

/// The tab: two cards side by side, the phones on the left, the builds and the app servers on the right. Each lists
/// everything and scrolls when it runs over.
struct PhonesPage: View {
    let module: PhonesModule
    /// `false` lays the lists out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid

    var body: some View {
        let height = PanelLayout.roomSize(box: size, tabGrid: tabGrid).height
        // Ticks once a second, so a build's time and a start's wait run on between readings.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            PhonesPageContent(
                page: module.page, perform: module.perform, emptyHeight: PhonesPageContent.emptyHeight(forPageHeight: height),
                scrolls: scrolls
            )
        }
        .onAppear { module.cardAppeared() }
        .onDisappear { module.cardDisappeared() }
    }
}

/// The page drawn from its model; `perform` runs a button's action.
struct PhonesPageContent: View {
    let page: PhonesPageModel
    let perform: (CardAction) -> Void
    /// The empty phones list's height (`emptyHeight(forPageHeight:)`).
    var emptyHeight = Self.emptyHeight(forPageHeight: PanelLayout.pageSize.height)
    var scrolls = true
    /// "How it works" takes the second column: asked for with its button, and there unasked while nothing is listed.
    @State private var showsGuide = false

    var body: some View {
        HStack(alignment: .top, spacing: PanelLayout.gap) {
            GlassCard {
                SectionHeader(PhonesCopy.title, symbol: "iphone.gen3") {
                    if let count = page.phoneCount {
                        Text(count).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
                    }
                }
                phones
            }
            GlassCard {
                if page.isFirstRun || showsGuide {
                    SectionHeader(PhonesCopy.Guide.title, symbol: "questionmark.circle") {
                        // With nothing listed there is nothing to go back to.
                        if !page.isFirstRun {
                            GlassIconButton("xmark", label: PhonesCopy.Guide.close, kind: .plain, size: 16) { showsGuide = false }
                        }
                    }
                    PageList(scrolls: scrolls) { guide }
                } else {
                    SectionHeader("Builds and dev servers", symbol: "server.rack") {
                        if let count = page.serverCount {
                            Text(count).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
                        }
                        GlassIconButton("questionmark.circle", label: PhonesCopy.Guide.open, kind: .plain, size: 16) { showsGuide = true }
                    }
                    PageList(scrolls: scrolls) { servers }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: page)
        .motion(Motion.morph, value: showsGuide)
    }

    /// What the module is for, then its three parts, numbered.
    @ViewBuilder private var guide: some View {
        Text(PhonesCopy.Guide.intro).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(PhonesCopy.Guide.steps.enumerated()), id: \.offset) { index, step in
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                Text("\(index + 1)").notchStyle(.label).frame(width: 14)
                Text(step).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The empty phones list's height in a page `height` tall: about the column's under its header, so the empty
    /// state sits in its middle. 120 pt on today's page.
    static func emptyHeight(forPageHeight height: CGFloat) -> CGFloat { max(0, height - 64) }

    /// The height of one phone's slot in the list, and the gap under it, from the rows' own heights: the tallest of
    /// them, so every row gets the same slot and a list of whole slots never shows a row cut. `nil` until a row has
    /// been measured.
    static func phonePitch(rowHeights: [CGFloat]) -> CGFloat? {
        guard let tallest = rowHeights.max(), tallest > 0 else { return nil }
        return tallest + Tokens.Spacing.s
    }

    /// Whole phone slots of `pitch` that fit a list `height` tall, at least one: the list is that many slots tall, less
    /// the gap under the last, so no phone is cut at its foot. On today's page, about 120 pt, two phones without
    /// buttons fit, or one where any phone has a button line; more on a taller tab.
    static func wholePhoneRows(forHeight height: CGFloat, pitch: CGFloat) -> Int {
        guard pitch > 0 else { return 1 }
        return max(1, Int(((height + Tokens.Spacing.s) / pitch).rounded(.down)))
    }

    /// The glyph flies into the first build when there is one, else into the first phone.
    private var heroIsBuild: Bool { !page.builds.isEmpty }

    @ViewBuilder private var phones: some View {
        if page.phones.isEmpty {
            // The empty state keeps the whole column, so it sits in its middle.
            PageList(scrolls: scrolls) {
                if let empty = page.emptyTitle {
                    StatePrompt(symbol: "iphone.gen3", title: empty, message: page.emptyMessage)
                        .frame(maxWidth: .infinity, minHeight: emptyHeight)
                        .notchHero(.phones, if: !heroIsBuild)
                        .transition(.opacity)
                }
            }
        } else {
            PhoneList(rows: page.phones, heroIsFirst: !heroIsBuild && page.emptyTitle == nil, scrolls: scrolls, perform: perform)
        }
    }

    @ViewBuilder private var servers: some View {
        ForEach(Array(page.builds.enumerated()), id: \.element.id) { index, build in
            // A failed build's row says all its line would; a running one keeps its ring above a warning.
            let rowOnly = build.line.state == .failed && build.row != nil
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                if !rowOnly { BuildStatus(line: build.line, isHero: index == 0, markWidth: 14, perform: perform) }
                if let row = build.row { PagePhoneRow(row: row, isHero: rowOnly && index == 0, perform: perform) }
            }
            .transition(.opacity)
        }
        ForEach(page.servers) { server in
            HStack(spacing: Tokens.Spacing.s) {
                StatusDot(server.tone.tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.title).notchStyle(.body).lineLimit(1).truncationMode(.middle)
                    Text(server.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if let reload = server.reload {
                    GlassButton(reload.title, symbol: reload.symbol, prominence: reload.prominent ? .accent : .standard) {
                        perform(reload.action)
                    }
                    .lineLimit(1).fixedSize().layoutPriority(1)
                    .help(reload.help ?? "")
                    .contentTransition(.numericText())
                }
            }
            .frame(height: 30)
            .accessibilityElement(children: .contain)
        }
        ForEach(Array(page.starts.enumerated()), id: \.offset) { _, line in
            // Two lines: beside its button, one cuts "didn't start" from the reason.
            ServerLineView(line: line, lines: 2, perform: perform)
        }
        if page.servers.isEmpty, page.starts.isEmpty {
            Text(PhonesCopy.noServer).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
        }
        if let note = page.pluginNote {
            Text(note).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The phones on the page: every phone in a slot of the same height, the tallest row's, and the list as tall as the
/// whole slots that fit, scrolling past them. Scrolling settles on a slot, so at rest no phone is cut at the top or the
/// foot of the list, whatever the tab's or the widget's height.
private struct PhoneList: View {
    let rows: [PhonesCardModel.Row]
    let heroIsFirst: Bool
    let scrolls: Bool
    let perform: (CardAction) -> Void
    /// Each row's own height, by its id, measured before it is put in its slot.
    @State private var heights: [String: CGFloat] = [:]

    var body: some View {
        let pitch = PhonesPageContent.phonePitch(rowHeights: rows.compactMap { heights[$0.id] })
        let stack = VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                PagePhoneRow(row: row, isHero: heroIsFirst && index == 0, perform: perform)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[row.id] = $0 }
                    .frame(height: pitch.map { $0 - Tokens.Spacing.s }, alignment: .top)
                    .motionAppear(min(index, 6))
            }
        }
        if scrolls {
            GeometryReader { proxy in
                // A row taller than the whole list is cut rather than pushing out of the card.
                let height = pitch.map { pitch in
                    let fit = PhonesPageContent.wholePhoneRows(forHeight: proxy.size.height, pitch: pitch)
                    return min(CGFloat(fit) * pitch - Tokens.Spacing.s, proxy.size.height)
                }
                ScrollView(.vertical) {
                    // On the stack itself, so each row is a place to settle, not the list as a whole.
                    list(stack.scrollTargetLayout())
                }
                .scrollIndicators(.never)
                .scrollTargetBehavior(.viewAligned)
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .rowBleed()
                .frame(height: height, alignment: .top)
            }
        } else {
            Color.clear.overlay(alignment: .topLeading) { list(stack).fixedSize(horizontal: false, vertical: true).rowBleed() }.clipped()
        }
    }
}

extension PhoneList {
    /// Room at the sides for the buttons' glass, given back by the bleed around the list, so the rows still line up
    /// with the header. A scroll view clips to its bounds: it is the list that bleeds, not each row.
    fileprivate func list(_ stack: some View) -> some View {
        stack.padding(.horizontal, RowButtonStyle.inset).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One phone (or a failed build) on the page: the mark, the name, two lines for where it stands, and its buttons on a
/// line of their own, as many as fit.
private struct PagePhoneRow: View {
    let row: PhonesCardModel.Row
    let isHero: Bool
    let perform: (CardAction) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
            mark.frame(width: 14).notchHero(.phones, if: isHero)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                    // How the Mac reaches it, apart from whether its app is live: "cable" beside "not live" is no
                    // contradiction here.
                    if let link = row.link {
                        Text(link).notchStyle(.caption).lineLimit(1).fixedSize().accessibilityLabel("Connected by \(link)")
                    }
                    Spacer(minLength: 0)
                    if let dismiss = row.dismiss {
                        GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 16) { perform(dismiss) }
                    }
                }
                Text(row.detail).notchStyle(.caption).lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if hasButtonLine {
                    // As many buttons as fit beside the menu and Restart App, and last the first one alone, its title
                    // cut short ("Run" and a long branch), so the line never runs past the column's edge.
                    ViewThatFits(in: .horizontal) {
                        if !row.buttons.isEmpty {
                            ForEach((1...row.buttons.count).reversed(), id: \.self) { count in
                                buttonLine(Array(row.buttons.prefix(count)), fixed: true)
                            }
                        }
                        buttonLine(Array(row.buttons.prefix(1)), fixed: false)
                    }
                    .padding(.top, Tokens.Spacing.xs)
                }
            }
            Spacer(minLength: 0)
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .contain)
    }

    private var hasButtonLine: Bool { !row.buttons.isEmpty || !row.choices.isEmpty || row.restart != nil }

    /// The buttons, the menu of what the phone can run, and Restart App at the end, after what switches the phone
    /// elsewhere. `fixed` keeps each button's whole title; otherwise it is cut short to the room there is.
    private func buttonLine(_ list: [PhonesCardModel.Button], fixed: Bool) -> some View {
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(list) { button in
                GlassButton(button.title, symbol: button.symbol, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                    .lineLimit(1)
                    .fixedSize(horizontal: fixed, vertical: fixed)
                    .help(button.help ?? "")
            }
            RunMenu(row: row, perform: perform).layoutPriority(1)
            if let restart = row.restart { RestartIcon(restart: restart, size: 24, perform: perform).layoutPriority(1) }
        }
    }

    @ViewBuilder private var mark: some View {
        switch row.mark {
        case .dot(let tone, let pulsing): StatusDot(tone.tint, pulsing: pulsing)
        case .symbol(let symbol, let tone): Image(systemName: symbol).font(NotchTextStyle.body.font).foregroundStyle(tone.tint.color)
        }
    }
}

/// A column's rows, scrolling when they run over the card.
private struct PageList<Content: View>: View {
    let scrolls: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: Tokens.Spacing.s) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        if scrolls {
            ScrollView(.vertical, showsIndicators: false) { stack }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            Color.clear.overlay(alignment: .topLeading) { stack.fixedSize(horizontal: false, vertical: true) }.clipped()
        }
    }
}

// MARK: - Panel

/// The page on its own tab and in any box at least 3×2, the page's size; the card shaped by the kit's fit everywhere
/// else (2×2 and 2×3 the full card, one column the column, one row the strip).
struct PhonesPanel: View {
    let module: PhonesModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        switch HomeFit(size, fullIsPage: true) {
        case .page: PhonesPage(module: module, scrolls: scrolls)
        default: PhonesCard(module: module, size: size ?? .large)
        }
    }
}

/// The other projects a phone can run, as a menu: "Switch To" for a phone live on one, "Run" for a phone on none
/// with two or more to choose from. Nothing for a row with no choices.
private struct RunMenu: View {
    let row: PhonesCardModel.Row
    let perform: (CardAction) -> Void

    var body: some View {
        if let title = row.menuTitle, !row.choices.isEmpty {
            GlassMenuButton(title, header: row.menuHeader, choices: row.choices.map { choice in
                GlassMenuButton.Choice(choice.title, id: "\(choice.action)") { perform(choice.action) }
            })
            .help(row.menuHelp ?? "")
            .accessibilityHint(row.menuHelp ?? "")
        }
    }
}

/// A live or stale phone's one button, Restart App, as the reload arrow: a quiet plain icon, in the accent while the
/// phone is flagged (its dev server restarted under it, or it came back on its own), so it reads as the thing to press.
/// Its label is its accessibility label; the project it reconnects to is the hint.
private struct RestartIcon: View {
    let restart: PhonesCardModel.Button
    let size: CGFloat
    let perform: (CardAction) -> Void

    var body: some View {
        GlassIconButton(
            "arrow.clockwise", label: restart.title, kind: .plain, size: size, tint: restart.prominent ? .accent : .secondary
        ) {
            perform(restart.action)
        }
        .accessibilityHint(restart.help ?? "")
    }
}
