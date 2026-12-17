import AppKit
import NotchCore
import SwiftUI
import UniformTypeIdentifiers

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
            let rows = PhonesCardLayout.rows(card, room: PhonesCardModel.maxRows)
            PhonesCardLayout.list(scrolls: PhonesCardLayout.scrolls(card, room: PhonesCardModel.maxRows)) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    PhoneRowView(
                        row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0,
                        detailLines: 1, perform: perform
                    )
                    .motionAppear(min(index, 6))
                }
            }
            if card.emptyTitle == nil || !card.rows.isEmpty { Spacer(minLength: 0) }
            if let servers = card.servers {
                ServerLineView(line: servers, perform: perform).transition(.opacity)
            }
        }
        .motion(Motion.morph, value: card)
    }
}

/// The one-column card: the build in the header, then a phone for each cell of height (two at 1×2, three at 1×3),
/// each its name with Restart App at the right, its state line, and its buttons under them.
struct PhonesColumnContent: View {
    let card: PhonesCardModel
    var maxRows = 2
    let perform: (CardAction) -> Void

    /// One stacked phone for each row of cells, at most the rows the card's model holds; more scroll under them.
    static func maxRows(rows: Int) -> Int { min(max(rows, 2), PhonesCardModel.maxRows) }

    /// What the column lists: every row, as `PhonesCardLayout.rows` orders them.
    static func rows(_ card: PhonesCardModel, maxRows: Int = 2) -> [PhonesCardModel.Row] {
        PhonesCardLayout.rows(card, room: maxRows)
    }

    var body: some View {
        GlassCard {
            if let build = card.build {
                BuildStatus(line: build, isHero: true, markWidth: DeviceMark.cardWidth, perform: perform).transition(.opacity)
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
            PhonesCardLayout.list(scrolls: PhonesCardLayout.scrolls(card, room: maxRows)) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    StackedPhoneRow(
                        row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0,
                        detailLines: 1, keepsLines: false, perform: perform
                    )
                    // A narrow column's phones a little further apart than the card's lines: each is two lines and
                    // its buttons, and they ran together.
                    .padding(.top, index == 0 ? 0 : Tokens.Spacing.xs)
                    .motionAppear(min(index, 6))
                }
            }
            // A list that scrolls is the card's last child, so it runs to the card's bottom edge: a spacer after it
            // would leave the card's gap under it, and the list would stop short.
            if !PhonesCardLayout.scrolls(card, room: maxRows), card.emptyTitle == nil || !rows.isEmpty {
                Spacer(minLength: 0)
            }
        }
        .motion(Motion.morph, value: card)
    }
}

/// How a card lists more phones than its box holds: all of them, scrolling, as the Claude and pull request cards do.
enum PhonesCardLayout {
    /// The rows in the order listed. While they fit, the phones, then a failed build's row (with Ask Claude to Fix
    /// It) in the last place; once they scroll, that row first, so the list's end never hides it.
    static func rows(_ card: PhonesCardModel, room: Int) -> [PhonesCardModel.Row] {
        let phones = card.rows.filter { !$0.isStacked }, builds = card.rows.filter(\.isStacked)
        return scrolls(card, room: room) ? builds + phones : phones + builds
    }

    /// More rows than the box has room for.
    static func scrolls(_ card: PhonesCardModel, room: Int) -> Bool { card.rows.count > room }

    /// The rows, in a list that scrolls to the card's edges when they do not fit, else as they are.
    @MainActor
    static func list<Rows: View>(scrolls: Bool, @ViewBuilder rows: () -> Rows) -> PhonesRowList<Rows> {
        PhonesRowList(scrolls: scrolls, rows: rows())
    }
}

struct PhonesRowList<Rows: View>: View {
    let scrolls: Bool
    let rows: Rows

    var body: some View {
        if scrolls {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) { rows }
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .scrollsToEdges()
        } else {
            rows
        }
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
                BuildStatus(line: build, isHero: true, markWidth: DeviceMark.cardWidth, perform: perform).transition(.opacity)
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
/// it, which is the menu of its projects while it is live; then any buttons. Run (while it runs nothing) sits at the
/// right beside Restart App.
private struct StackedPhoneRow: View {
    let row: PhonesCardModel.Row
    let isHero: Bool
    let detailLines: Int
    /// Takes every one of `detailLines` even when the column is short of room: only for the column's lone row, as
    /// two rows with their buttons fill it.
    let keepsLines: Bool
    let perform: (CardAction) -> Void

    /// The column the mark takes: a device's picture is wider than a dot.
    /// One column for every row's mark, a picture or a dot, and the build line's: so dots and names line up.
    private var markWidth: CGFloat { DeviceMark.cardWidth }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: Tokens.Spacing.s) {
                if row.device != nil {
                    DeviceMark(row: row, height: DeviceMark.cardHeight, width: markWidth).notchHero(.phones, if: isHero)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Tokens.Spacing.s) {
                        if row.device == nil {
                            PhoneMark(mark: row.mark).frame(width: markWidth).notchHero(.phones, if: isHero)
                        }
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Tokens.Spacing.xs)
                    }
                    // Live with other projects to run: the state line is the menu of them, as on the page.
                    Group {
                        if row.hasLiveMenu {
                            LiveMenu(row: row, lines: detailLines, keepsLines: keepsLines, perform: perform)
                        } else {
                            Text(row.detail).notchStyle(.caption).lineLimit(detailLines).truncationMode(.tail)
                                .fixedSize(horizontal: false, vertical: keepsLines)
                        }
                    }
                    .padding(.leading, row.device == nil ? markWidth + Tokens.Spacing.s : 0)
                }
                // At the row's end, centred on it, as on the page: Run for a phone not live, and Restart.
                if row.offersRun { RunMenu(row: row, perform: perform) }
                if let restart = row.restart { RestartIcon(restart: restart, size: 22, perform: perform) }
                if let dismiss = row.dismiss {
                    GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 22) { perform(dismiss) }
                }
            }
            Group {
                // Switch To, for a phone out of date, on the button line (`menuOnButtonLine`).
                let switchTo = row.menuOnButtonLine
                if !row.buttons.isEmpty || switchTo {
                    HStack(spacing: Tokens.Spacing.xs) {
                        ForEach(row.buttons) { button in
                            GlassButton(button.title, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                                .lineLimit(1)
                                .help(button.help ?? "")
                        }
                        if switchTo { RunMenu(row: row, perform: perform) }
                    }
                    .padding(.top, Tokens.Spacing.xs)
                }
            }
            .padding(.leading, markWidth + Tokens.Spacing.s)
        }
        // The whole status line, which the row may cut, with a tool's own error line when there is one.
        .help(row.help.map { "\(row.detail)\n\($0)" } ?? row.detail)
        .accessibilityElement(children: .contain)
        .accessibilityHint(row.help ?? "")
    }
}

/// A row's mark: a status dot, or a symbol for a build.
private struct PhoneMark: View {
    let mark: PhonesCardModel.Row.Mark

    var body: some View {
        switch mark {
        case .dot(.off, _):
            // Not live: a ring, empty, rather than a dot. It reads as "nothing on it", not as an error; the dark
            // fill keeps it clear on a picture's wallpaper.
            Circle().strokeBorder(TintRole.secondary.color, lineWidth: 1.5)
                .background(Circle().fill(DeviceColors.ringFill))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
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
    /// The glyph's column, lined up with the phones' dots under it (their 14 points), so the text starts where their
    /// names do; its own width beside a card's title.
    var markWidth: CGFloat?
    let perform: (CardAction) -> Void

    var body: some View {
        // A little room after the ring, so the text does not sit on it.
        HStack(spacing: Tokens.Spacing.s) {
            glyph.frame(width: markWidth).notchHero(.phones, if: isHero)
            // A running build's time is never cut: a long device name gives way to it.
            if let (name, time) = line.nameAndTime {
                HStack(spacing: 0) {
                    Text(name).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    Text(time).notchStyle(.caption).lineLimit(1).fixedSize().contentTransition(.numericText())
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(line.text).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    .contentTransition(.numericText())
            }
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
        case .stopped:
            Image(systemName: "stop.circle").font(NotchTextStyle.caption.font)
                .foregroundStyle(TintRole.secondary.color)
        case .done:
            Image(systemName: "checkmark.circle.fill").font(NotchTextStyle.caption.font)
                .foregroundStyle(TintRole.success.color)
                .symbolEffect(.bounce, value: line.text)
        }
    }
}

/// A dev server's mark: the ring of the first build running for it (a spinner past its estimate or with none), else
/// a dot for whether a phone is live on it.
private struct ServerMark: View {
    let server: PhonesPageModel.Server

    var body: some View {
        switch server.builds.first?.state {
        case .running(let progress?)?: ProgressRing(progress: progress, size: 11, lineWidth: 2)
        case .running(nil)?: SpinnerRing(size: 11)
        default: StatusDot(server.tone.tint, pulsing: false)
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
                        mark.frame(width: DeviceMark.cardWidth).notchHero(.phones, if: isHero)
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: Tokens.Spacing.xs)
                        buttons
                    }
                    // One line, as every device's: a longer reason is cut, and the tooltip gives all of it.
                    Text(row.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                        .padding(.leading, DeviceMark.cardWidth + Tokens.Spacing.s)
                }
            } else {
                HStack(spacing: Tokens.Spacing.s) {
                    if row.device != nil {
                        DeviceMark(row: row, height: DeviceMark.cardHeight, width: DeviceMark.cardWidth)
                            .notchHero(.phones, if: isHero)
                    } else {
                        mark.frame(width: DeviceMark.cardWidth).notchHero(.phones, if: isHero)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        if row.hasLiveMenu {
                            LiveMenu(row: row, lines: detailLines, keepsLines: detailLines > 1, perform: perform)
                        } else {
                            Text(row.detail).notchStyle(.caption).lineLimit(detailLines).truncationMode(.tail)
                                .fixedSize(horizontal: false, vertical: detailLines > 1)
                        }
                    }
                    Spacer(minLength: Tokens.Spacing.xs)
                    buttons
                }
                .frame(minHeight: 30)
                .frame(height: detailLines == 1 ? 30 : nil)
            }
        }
        // The whole status line, which the row may cut, with a tool's own error line when there is one.
        .help(row.help.map { "\(row.detail)\n\($0)" } ?? row.detail)
        .accessibilityElement(children: .contain)
        .accessibilityHint(row.help ?? "")
    }

    @ViewBuilder private var buttons: some View {
        ForEach(row.buttons) { button in
            GlassButton(button.title, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
                .help(button.help ?? "")
        }
        // A live phone's projects are in its state line's menu; Run only while it runs nothing.
        if row.liveFrom == nil { RunMenu(row: row, perform: perform).layoutPriority(1) }
        // At the end, after what switches the phone elsewhere.
        if let restart = row.restart { RestartIcon(restart: restart, size: 22, perform: perform).layoutPriority(1) }
        if let dismiss = row.dismiss {
            GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 22) { perform(dismiss) }
                .layoutPriority(1)
        }
    }

    private var mark: some View { PhoneMark(mark: row.mark) }
}

/// The app servers in one line.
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
                GlassButton(button.title, prominence: button.prominent ? .accent : .standard) {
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
                PageList(scrolls: scrolls) { phones }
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

    /// The glyph flies into the first build when there is one, a line of its own or in its server's row, else into
    /// the first phone.
    private var heroIsBuild: Bool { !page.builds.isEmpty || heroServer != nil }

    /// The server whose mark the glyph flies into: the first building one, when no build has a line of its own.
    private var heroServer: Int? { page.builds.isEmpty ? page.servers.first { !$0.builds.isEmpty }?.port : nil }

    /// The devices the Mac reaches now; all of them are, so no heading. With none, the empty state takes the whole column.
    @ViewBuilder private var phones: some View {
        if let empty = page.emptyTitle {
            StatePrompt(symbol: "iphone.gen3", title: empty, message: page.emptyMessage)
                .frame(maxWidth: .infinity, minHeight: emptyHeight)
                .notchHero(.phones, if: !heroIsBuild)
                .transition(.opacity)
        }
        ForEach(Array(page.connected.enumerated()), id: \.element.id) { index, row in
            PagePhoneRow(row: row, isHero: !heroIsBuild && index == 0, perform: perform)
                .motionAppear(min(index, 6))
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
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                ServerMark(server: server).frame(width: 14).notchHero(.phones, if: server.port == heroServer)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Tokens.Spacing.xs) {
                        Text(server.title).notchStyle(.body).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        // How long its build has run, at the line's end: the one thing looked at again and again.
                        if let elapsed = server.elapsed {
                            Text(elapsed).notchStyle(.caption).monospacedDigit().fixedSize()
                                .contentTransition(.numericText())
                        }
                        // A build long overdue may be stuck: the one way to clear it.
                        if let stuck = server.builds.first(where: \.canDismiss) {
                            GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 16) {
                                perform(.dismissBuild(sessionID: stuck.sessionID, platform: stuck.platform))
                            }
                        }
                    }
                    // What builds for it, above where it stands: the build is what is happening.
                    ForEach(server.building, id: \.self) { line in
                        // The port is never cut: a long device name gives way to it.
                        let port = ", port \(server.port)"
                        if line.hasSuffix(port) {
                            HStack(spacing: 0) {
                                Text(line.dropLast(port.count)).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                                Text(port).notchStyle(.caption).lineLimit(1).fixedSize()
                            }
                            .accessibilityElement(children: .combine)
                        } else {
                            Text(line).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                        }
                    }
                    if !server.detail.isEmpty {
                        Text(server.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    }
                }
                // The warning is read with the lines it explains: a hint on the containing row isn't read at all.
                .accessibilityElement(children: .combine)
                .accessibilityHint(server.help ?? "")
                Spacer(minLength: 0)
            }
            .frame(minHeight: 30)
            .help(server.help ?? "")
            .accessibilityElement(children: .contain)
        }
        // Nothing at all: centered, as the devices column's empty state. Under builds: one line.
        if page.builds.isEmpty, page.servers.isEmpty {
            StatePrompt(symbol: "server.rack", title: PhonesCopy.noServerTitle, message: PhonesCopy.noServerMessage)
                .frame(maxWidth: .infinity, minHeight: page.pluginNote == nil ? emptyHeight : nil)
                .transition(.opacity)
        } else if page.servers.isEmpty {
            Text(PhonesCopy.noServer).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
        }
        if let note = page.pluginNote {
            Text(note).notchStyle(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One phone (or a failed build) on the page: the mark, the name, two lines for where it stands, and its buttons on a
/// line of their own, as many as fit.
private struct PagePhoneRow: View {
    let row: PhonesCardModel.Row
    let isHero: Bool
    let perform: (CardAction) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.s) {
            // A device: its picture, with its state as a dot on the corner. A build's warning row: the mark.
            if row.device != nil {
                HStack(alignment: .center, spacing: Tokens.Spacing.s) {
                    DeviceMark(row: row, height: DeviceMark.pageHeight, width: DeviceMark.pageWidth)
                        .notchHero(.phones, if: isHero)
                    lines
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                    mark.frame(width: 14).notchHero(.phones, if: isHero)
                    lines
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // At the row's end, centred on it: Run for a phone not live, then Restart, which acts on the device.
            if row.liveFrom == nil { RunMenu(row: row, perform: perform) }
            if let restart = row.restart { RestartIcon(restart: restart, size: 24, perform: perform) }
            if let dismiss = row.dismiss {
                GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 16) { perform(dismiss) }
            }
        }
        // The whole status line, which the row may cut, with a tool's own error line when there is one.
        .help(row.help.map { "\(row.detail)\n\($0)" } ?? row.detail)
        .accessibilityElement(children: .contain)
        .modifier(DeviceMenu(items: row.deviceMenu, perform: perform))
    }

    /// The name and how the Mac reaches it, the status line, and a line of buttons when there are any.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                // How the Mac reaches it, apart from whether its app is live: "cable" beside "not live" is no
                // contradiction here.
                if let link = row.link {
                    Text(link).notchStyle(.caption).lineLimit(1).fixedSize().accessibilityLabel("Connected by \(link)")
                }
            }
            // Live with other projects to run: the status line is the menu of them, the one it is live from
            // chosen. Otherwise the line alone. One line either way, so every device takes the same height: a
            // longer line is cut, and the row's tooltip and VoiceOver still give all of it.
            if row.hasLiveMenu {
                LiveMenu(row: row, lines: 1, keepsLines: false, perform: perform)
            } else if !row.detail.isEmpty {
                Text(row.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
            }
            if hasButtonLine {
                // As many buttons as fit, and last the first one alone, its title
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
    }

    /// Only buttons get a line of their own: a live phone's projects are in its status line's menu, and a phone
    /// not live has Run at the row's end.
    private var hasButtonLine: Bool { !row.buttons.isEmpty }

    /// The buttons. The menu of what the phone can run and Restart App are on the name's line. `fixed` keeps each button's whole title; otherwise it is cut short to the room there is.
    private func buttonLine(_ list: [PhonesCardModel.Button], fixed: Bool) -> some View {
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(list) { button in
                GlassButton(button.title, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                    .lineLimit(1)
                    .fixedSize(horizontal: fixed, vertical: fixed)
                    .help(button.help ?? "")
            }
        }
    }

    private var mark: some View { PhoneMark(mark: row.mark) }
}

/// A device row's right-click menu (Hide; Disconnect for Android over Wi‑Fi), and the same as VoiceOver actions.
/// Nothing on a row without one, such as a build's.
private struct DeviceMenu: ViewModifier {
    let items: [PhonesCardModel.Button]
    let perform: (CardAction) -> Void

    func body(content: Content) -> some View {
        if items.isEmpty {
            content
        } else {
            content
                .contentShape(Rectangle())
                .contextMenu {
                    ForEach(items) { item in Button(item.title) { perform(item.action) } }
                }
                .accessibilityActions {
                    ForEach(items) { item in Button(item.title) { perform(item.action) } }
                }
        }
    }
}

/// Settings › Test devices: build tracking, and Show Hidden Devices while any device is hidden. In the sample module,
/// which offers no build tracking, nothing below the switch until a device is hidden.
struct PhonesSettings: View {
    let module: PhonesModule

    var body: some View {
        let hidden = module.hiddenPhones.count
        if !module.offersBuildTracking && hidden == 0 {
            Color.clear
        } else {
            form(hidden: hidden)
        }
    }

    private func form(hidden: Int) -> some View {
        Form {
            if module.offersBuildTracking { BuildTrackingSection(module: module) }
            if hidden > 0 {
                Section {
                    LabeledContent(PhonesCopy.Hidden.count(hidden)) {
                        Button(PhonesCopy.Hidden.show) { module.showHiddenPhones() }
                    }
                } header: {
                    Text(PhonesCopy.Hidden.title)
                } footer: {
                    Text(PhonesCopy.Hidden.footer).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { module.reloadBuildTracking() }
    }
}

/// Setting up build tracking: the build-watch plugin, from the app's copy, which Niche then keeps up to date. One
/// button, what it changes under a disclosure, and a warning while an older copy loaded another way takes its place.
private struct BuildTrackingSection: View {
    let module: PhonesModule

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: Tokens.Spacing.s) {
                    if module.isChangingPlugin { ProgressView().controlSize(.small) }
                    switch module.pluginStatus {
                    case .installed:
                        Button("Remove Build Tracking") { Task { await module.removeBuildTracking() } }
                    case .notInstalled, .cliNotFound:
                        Button("Set Up Build Tracking") { Task { await module.setUpBuildTracking() } }
                            .disabled(module.pluginStatus == .cliNotFound)
                    }
                }
                .disabled(module.isChangingPlugin)
            } label: {
                Text("Build tracking")
                Text(module.pluginStatus == .installed
                     ? "Set up. Niche keeps the plugin up to date as Niche updates."
                     : "Shows each Claude Code session\u{2019}s app builds and which project a phone runs.")
            }
            if module.pluginStatus == .cliNotFound {
                Label("Install Claude Code to set up build tracking.", systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
            }
            ForEach(module.pluginLoadedTheOldWay, id: \.self) { folder in
                Label {
                    Text("Claude Code also loads the plugin from \(folder), named in CLAUDE_CODE_PLUGIN_DIRS. That copy takes the place of the one Niche keeps up to date: remove it from that setting in ~/.claude/settings.json, then restart your sessions.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .symbolRenderingMode(.multicolor)
            }
            if let result = module.pluginResult {
                Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                if !result.log.isEmpty {
                    SettingsDisclosure("Details") {
                        Text(result.log.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            SettingsDisclosure("What this changes") {
                Text("Setting up build tracking adds Niche\u{2019}s build-watch plugin to Claude Code. It follows app builds a session runs and writes their progress, and the session\u{2019}s folder and dev server, to a status file for Niche; nothing goes over the network. From then on Niche replaces the plugin with the copy it carries each time it starts, so the two stay in step.")
                    .foregroundStyle(.secondary)
                if let plan = module.pluginPlan {
                    ClaudePluginPlanView(plan: plan, removing: "Remove Build Tracking")
                }
            }
        }
    }
}

/// A column's rows, scrolling when they run over the card. The scroll view runs to the card's edges, so the rows are
/// cut by the card, as a list is by its window, rather than short of it.
private struct PageList<Content: View>: View {
    let scrolls: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: Tokens.Spacing.s) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
        if scrolls {
            ScrollView(.vertical, showsIndicators: false) { stack }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollsToEdges()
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

/// The other projects a phone can run: "Switch To" as a menu, "Run" as a menu with two or more to choose from and a
/// plain button with one (`runsAtOnce`). Nothing for a row with no choices.
private struct RunMenu: View {
    let row: PhonesCardModel.Row
    let perform: (CardAction) -> Void

    var body: some View {
        if row.runsAtOnce, let title = row.menuTitle, let only = row.choices.first {
            GlassButton(title) { perform(only.action) }
                .lineLimit(1)
                .fixedSize()
                .help(row.menuHelp ?? "")
                // The project, which the button's own word doesn't name.
                .accessibilityLabel("\(title) \(only.title)")
                .accessibilityHint(row.menuHelp ?? "")
        } else if let title = row.menuTitle, !row.choices.isEmpty {
            GlassMenuButton(title, header: row.menuHeader, choices: row.choices.map { choice in
                GlassMenuButton.Choice(choice.title, id: "\(choice.action)") { perform(choice.action) }
            })
            .help(row.menuHelp ?? "")
            .accessibilityHint(row.menuHelp ?? "")
        }
    }
}

/// A device's picture with its state as the row's mark on the picture's corner.
struct DeviceMark: View {
    let row: PhonesCardModel.Row
    let height: CGFloat
    /// The column it takes; the dot keeps one place in it, whatever the device's width.
    let width: CGFloat
    /// On the Home card: as tall as a row's two lines, in a column the build's ring over it shares.
    static let cardHeight: CGFloat = 30
    static let cardWidth: CGFloat = 22
    /// On the page.
    static let pageHeight: CGFloat = 34
    static let pageWidth: CGFloat = 26

    var body: some View {
        DevicePicture(id: row.id, isTablet: row.isTablet, modelCode: row.modelCode, asleep: row.mark == .dot(.off, pulsing: false), height: height)
            .frame(width: width, height: height)
            .overlay(alignment: .bottomTrailing) { PhoneMark(mark: row.mark).offset(x: 1, y: -1) }
    }
}

/// The colours a device's picture is drawn in. Not tokens: they belong to a drawn device, not to Niche's surfaces.
private enum DeviceColors {
    /// Behind the not-live ring, so it stays clear on a wallpaper.
    static let ringFill = Color(white: 0.1)
    /// A faint light rim around a picture, so a black frame shows its shape on the dark card.
    static let rim = Color.white.opacity(0.35)
    /// A drawn device's screen when its wallpaper could not be made.
    static let emptyScreen = Color(white: 0.15)
    /// A drawn device's frame, and the faint light edge round it.
    static let bezel = Color(white: 0.08)
    static let bezelEdge = Color.white.opacity(0.3)
}

/// A device's picture: for an iPhone or iPad, the one macOS draws for its model in Finder (found by its model code);
/// for Android, or a model macOS does not know, a plain outline of a phone or a tablet, drawn the same size.
struct DevicePicture: View {
    let id: String
    let isTablet: Bool
    let modelCode: String?
    /// Not live: its screen as a device's asleep, its wallpaper grey and dark.
    var asleep = false
    let height: CGFloat

    /// A tablet's wallpaper for a tablet, and for an iPhone that opens out to a near-square screen (the duo): the
    /// phone ones are drawn for a tall, narrow screen and lose their shape cropped that wide.
    private var wallpaper: Wallpaper { .for(id: id, tablet: isTablet || modelCode.map(Self.opensWide) == true) }

    /// Whether macOS draws this model as an iPhone that opens wide: its type is a kind of `com.apple.iphone-duo`.
    @MainActor private static var opensWideCache: [String: Bool] = [:]
    @MainActor static func opensWide(_ code: String) -> Bool {
        if let known = opensWideCache[code] { return known }
        let wide = typeOpensWide(code)
        opensWideCache[code] = wide
        return wide
    }

    private static func typeOpensWide(_ code: String) -> Bool {
        guard let type = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
              let duo = UTType("com.apple.iphone-duo") else { return false }
        return type.conforms(to: duo)
    }

    var body: some View {
        if let image = modelCode.flatMap({ Self.picture(for: $0, wallpaper: wallpaper, asleep: asleep) }) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                // A faint light rim, so a black frame still shows its shape on the dark card.
                .shadow(color: DeviceColors.rim, radius: 0.6)
                .frame(height: height)
                .accessibilityHidden(true)
        } else {
            // The size Finder's pictures draw a device at inside their square: about two thirds of it high.
            let shape = RoundedRectangle(cornerRadius: height * (isTablet ? 0.06 : 0.09), style: .continuous)
            Group {
                if let wall = asleep ? wallpaper.asleep : wallpaper.image {
                    Image(decorative: wall, scale: 1).resizable().interpolation(.high)
                } else {
                    DeviceColors.emptyScreen
                }
            }
            .clipShape(shape)
            // A dark bezel with a faint light edge, so the shape reads before the wallpaper.
            .overlay(shape.strokeBorder(DeviceColors.bezel, lineWidth: 1.5))
            .overlay(shape.strokeBorder(DeviceColors.bezelEdge, lineWidth: 0.5))
            .frame(width: height * (isTablet ? 0.52 : 0.34), height: height * 0.68)
            .frame(height: height)
            .accessibilityHidden(true)
        }
    }

    /// Finder's picture of a device model with the wallpaper on its screen, kept once made: the lookup reads a
    /// bundle on disk.
    @MainActor private static var cache: [String: NSImage?] = [:]
    @MainActor static func picture(for code: String, wallpaper: Wallpaper, asleep: Bool = false) -> NSImage? {
        let key = "\(code) \(wallpaper) \(asleep)"
        if let known = cache[key] { return known }
        let type = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
        // An unknown code still gets an icon, the generic document one: only a type macOS declares has a picture.
        let image = type.flatMap { $0.isDynamic ? nil : NSWorkspace.shared.icon(for: $0) }
            .map { withWallpaper($0, asleep ? wallpaper.asleep : wallpaper.image) }
        cache[key] = image
        return image
    }

    /// Pictures and wallpapers are drawn in sRGB, so their colours are the same on a wide-colour display.
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// The picture with the wallpaper on its screen. Finder draws the screen a bright blue, which beside the page's
    /// coloured dots read as a state: only strongly blue pixels change, each to the wallpaper's pixel at the same
    /// place in the screen; the frame keeps its colour.
    private static func withWallpaper(_ icon: NSImage, _ wallpaper: CGImage?) -> NSImage {
        // Twice the largest size a picture shows at (Retina), so a camera hole stays round and corners smooth.
        let side = 256
        // At that size: with no size asked for, an icon gives its 32-point version.
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: Self.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return icon }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return icon }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        func isScreen(_ i: Int) -> Bool {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            return pixels[i + 3] > 0 && b > 90 && b - max(r, g) > 40
        }
        // The screen's bounds, to lay the wallpaper over.
        var minX = side, minY = side, maxX = -1, maxY = -1
        for y in 0..<side {
            for x in 0..<side where isScreen((y * side + x) * 4) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX else { return icon }
        // A little past the strongly blue pixels, to take in the screen's soft edge, which the loop below blends.
        minX = max(0, minX - 2); minY = max(0, minY - 2); maxX = min(side - 1, maxX + 2); maxY = min(side - 1, maxY + 2)
        let width = maxX - minX + 1, height = maxY - minY + 1
        // The wallpaper at the screen's size, or a dark screen when it could not be drawn.
        var wall = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: wall.count, by: 4) { wall[i] = 30; wall[i + 1] = 30; wall[i + 2] = 34; wall[i + 3] = 255 }
        if let wallpaper {
            wall.withUnsafeMutableBytes { buffer in
                guard let fit = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: Self.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }
                fit.interpolationQuality = .high
                // Fill, cropping the wallpaper's sides or ends rather than stretching it.
                let scale = max(CGFloat(width) / CGFloat(wallpaper.width), CGFloat(height) / CGFloat(wallpaper.height))
                let w = CGFloat(wallpaper.width) * scale, h = CGFloat(wallpaper.height) * scale
                fit.draw(wallpaper, in: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h))
            }
        }
        for y in minY...maxY {
            for x in minX...maxX {
                let i = (y * side + x) * 4
                // Inside the screen's bounds, its soft edge too, where the screen meets the frame or a camera:
                // a pixel only partly blue takes the wallpaper only as far as it is blue, so no blue fleck stays
                // in a corner and a round camera stays round.
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                guard pixels[i + 3] > 0, b > 50, b - max(r, g) > 15 else { continue }
                let share = isScreen(i) ? 1 : min(1, Double(b - max(r, g) - 15) / 25)
                let j = ((y - minY) * width + (x - minX)) * 4
                // At the pixel's own coverage: the colours are premultiplied.
                let scale = Double(pixels[i + 3]) / 255
                for k in 0..<3 {
                    let own = Double(pixels[i + k])
                    pixels[i + k] = UInt8(own + (Double(wall[j + k]) * scale - own) * share)
                }
            }
        }
        guard let result = context.makeImage() else { return icon }
        return NSImage(cgImage: centred(result, pixels: pixels, side: side) ?? result, size: NSSize(width: side, height: side))
    }

    /// The picture moved sideways so the device's own body, not Finder's square, is in the middle: some sit off
    /// centre in it (a camera bump, side buttons, a fold's hinge), which shows in a column of devices.
    private static func centred(_ image: CGImage, pixels: UnsafeMutablePointer<UInt8>, side: Int) -> CGImage? {
        var minX = side, maxX = -1
        for y in 0..<side {
            for x in 0..<side where pixels[(y * side + x) * 4 + 3] > 128 {
                minX = min(minX, x); maxX = max(maxX, x)
            }
        }
        guard maxX >= minX else { return nil }
        let shift = CGFloat(side) / 2 - CGFloat(minX + maxX + 1) / 2
        guard abs(shift) >= 1,
              let moved = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: Self.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        moved.draw(image, in: CGRect(x: shift.rounded(), y: 0, width: CGFloat(side), height: CGFloat(side)))
        return moved.makeImage()
    }
}

extension PhonesCardModel.BuildLine {
    /// A running build's line cut in two before its time, "Android for Pixel 8" and " · 1:06", so the name, not the
    /// time, is what a narrow line cuts short.
    var nameAndTime: (String, String)? {
        guard let elapsed else { return nil }
        let time = " · \(elapsed)"
        guard text.hasSuffix(time) else { return nil }
        return (String(text.dropLast(time.count)), time)
    }
}

extension PhonesCardModel.Row {
    /// Live, with other projects to run: its status line is the menu of them.
    var hasLiveMenu: Bool { liveFrom != nil && !choices.isEmpty }
}

/// A live phone's status line ("Live from develop ⌄"), as the menu of the projects it can run: the one it is live
/// from chosen, the others to restart the app with. The whole line opens it.
private struct LiveMenu: View {
    let row: PhonesCardModel.Row
    /// As the plain status line it stands in for: the card's `detailLines`, and whether it keeps them all. The page
    /// has room for two.
    var lines = 2
    var keepsLines = true
    let perform: (CardAction) -> Void

    var body: some View {
        // Each item by its place, never its name: two servers can share one ("main" in two worktrees). The current
        // one is -1, so choosing it does nothing.
        Menu {
            Picker(row.menuHeader ?? "", selection: Binding(
                get: { -1 },
                set: { index in if row.choices.indices.contains(index) { perform(row.choices[index].action) } }
            )) {
                Text(row.liveFrom ?? "").tag(-1)
                ForEach(Array(row.choices.enumerated()), id: \.offset) { index, choice in Text(choice.title).tag(index) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: Tokens.Spacing.xs) {
                // As many lines as the plain status line gets: on the page "· may need a restart" wraps, not cut; a
                // card short of room keeps its rows in the box instead.
                Text(row.detail).notchStyle(.caption).lineLimit(lines).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: keepsLines)
                Image(systemName: "chevron.down").font(NotchTextStyle.footnote.font).imageScale(.small)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(row.menuHelp ?? "")
        .accessibilityHint(row.menuHelp ?? "")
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
