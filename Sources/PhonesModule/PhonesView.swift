import NotchCore
import SwiftUI

/// The wide card on Home: the header with the build's state, up to three rows (phones, and a failed
/// build's reason), then the app servers when there is room. Everything truncates; nothing grows the card.
struct PhonesCard: View {
    let module: PhonesModule

    var body: some View {
        // Ticks once a second, so a build's time and a start's wait run on between readings.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            PhonesCardContent(card: module.card, perform: module.perform)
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
            SectionHeader("Phones", symbol: "iphone.gen3") {
                if let build = card.build {
                    BuildStatus(line: build, isHero: true, perform: perform).transition(.opacity)
                }
            }
            if let empty = card.emptyTitle {
                EmptyState(symbol: "iphone.gen3", title: empty, compact: true)
                    .frame(height: 30)
                    .hero(card.build == nil)
                    .transition(.opacity)
            }
            ForEach(Array(card.rows.enumerated()), id: \.element.id) { index, row in
                PhoneRowView(row: row, isHero: card.build == nil && card.emptyTitle == nil && index == 0, perform: perform)
                    .motionAppear(index)
            }
            Spacer(minLength: 0)
            if let servers = card.servers {
                ServerLineView(line: servers, perform: perform).transition(.opacity)
            }
        }
        .motion(Motion.morph, value: card)
    }
}

private extension View {
    /// `.notchHero(.phones)` on the one element the wing's glyph flies into, and nothing on the others.
    @ViewBuilder func hero(_ isHero: Bool) -> some View {
        if isHero { notchHero(.phones) } else { self }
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
            glyph.frame(width: markWidth).hero(isHero)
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
            SpinnerRing(size: 11, lineWidth: 2)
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
    let perform: (CardAction) -> Void

    var body: some View {
        Group {
            if row.isStacked {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Tokens.Spacing.s) {
                        mark.frame(width: 14).hero(isHero)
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
                    mark.frame(width: 14).hero(isHero)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                        Text(row.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: Tokens.Spacing.xs)
                    buttons
                }
                .frame(height: 30)
            }
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityHint(row.help ?? "")
    }

    @ViewBuilder private var buttons: some View {
        ForEach(row.buttons) { button in
            GlassButton(button.title, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        ShowControl(row: row, perform: perform).layoutPriority(1)
        // At the end, after what switches the phone elsewhere.
        if let restart = row.restart {
            GlassIconButton("arrow.clockwise", label: restart.title, kind: .plain, size: 22, tint: .secondary) { perform(restart.action) }
                .layoutPriority(1)
        }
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
    let perform: (CardAction) -> Void

    var body: some View {
        HStack(spacing: Tokens.Spacing.s) {
            StatusDot(line.tone.tint, pulsing: line.tone == .working, size: 6).frame(width: 14)
            Text(line.text).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Tokens.Spacing.xs)
            if let button = line.button {
                GlassButton(button.title) { perform(button.action) }.lineLimit(1).fixedSize().layoutPriority(1)
            }
        }
        .frame(height: 28)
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

    var body: some View {
        // Ticks once a second, so a build's time and a start's wait run on between readings.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            PhonesPageContent(page: module.page, perform: module.perform, scrolls: scrolls)
        }
        .onAppear { module.cardAppeared() }
        .onDisappear { module.cardDisappeared() }
    }
}

/// The page drawn from its model; `perform` runs a button's action.
struct PhonesPageContent: View {
    let page: PhonesPageModel
    let perform: (CardAction) -> Void
    var scrolls = true

    var body: some View {
        HStack(alignment: .top, spacing: PanelLayout.gap) {
            GlassCard {
                SectionHeader("Phones", symbol: "iphone.gen3") {
                    if let count = page.phoneCount {
                        Text(count).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
                    }
                }
                PageList(scrolls: scrolls) { phones }
            }
            GlassCard {
                SectionHeader("Builds and app servers", symbol: "server.rack") {
                    if let count = page.serverCount {
                        Text(count).notchStyle(.caption).lineLimit(1).contentTransition(.numericText())
                    }
                }
                PageList(scrolls: scrolls) { servers }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.morph, value: page)
    }

    /// The glyph flies into the first build when there is one, else into the first phone.
    private var heroIsBuild: Bool { !page.builds.isEmpty }

    @ViewBuilder private var phones: some View {
        if let empty = page.emptyTitle {
            EmptyState(symbol: "iphone.gen3", title: empty, compact: true)
                .frame(maxWidth: .infinity, minHeight: 30)
                .hero(!heroIsBuild)
                .transition(.opacity)
        }
        ForEach(Array(page.phones.enumerated()), id: \.element.id) { index, row in
            PagePhoneRow(row: row, isHero: !heroIsBuild && page.emptyTitle == nil && index == 0, perform: perform)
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
            HStack(spacing: Tokens.Spacing.s) {
                StatusDot(server.tone.tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.title).notchStyle(.body).lineLimit(1).truncationMode(.middle)
                    Text(server.detail).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 30)
            .accessibilityElement(children: .combine)
        }
        ForEach(Array(page.starts.enumerated()), id: \.offset) { _, line in
            ServerLineView(line: line, perform: perform)
        }
        if page.servers.isEmpty, page.starts.isEmpty {
            Text(PhonesCopy.noServer).notchStyle(.caption).lineLimit(1)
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
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
            mark.frame(width: 14).hero(isHero)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(row.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if hasButtonLine == false, let restart = row.restart { restartButton(restart) }
                    if let dismiss = row.dismiss {
                        GlassIconButton("xmark", label: "Dismiss", kind: .plain, size: 16) { perform(dismiss) }
                    }
                }
                Text(row.detail).notchStyle(.caption).lineLimit(2).truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if hasButtonLine {
                    HStack(spacing: Tokens.Spacing.xs) {
                        if !row.buttons.isEmpty {
                            ViewThatFits(in: .horizontal) {
                                ForEach((1...row.buttons.count).reversed(), id: \.self) { count in
                                    buttons(Array(row.buttons.prefix(count)))
                                }
                            }
                        }
                        ShowControl(row: row, perform: perform)
                        // At the end, after what switches the phone elsewhere.
                        if let restart = row.restart { restartButton(restart) }
                    }
                    .padding(.top, Tokens.Spacing.xs)
                }
            }
            Spacer(minLength: 0)
        }
        .help(row.help ?? "")
        .accessibilityElement(children: .contain)
    }

    private var hasButtonLine: Bool { !row.buttons.isEmpty || !row.choices.isEmpty || row.showing != nil }

    private func restartButton(_ restart: PhonesCardModel.Button) -> some View {
        GlassIconButton("arrow.clockwise", label: restart.title, kind: .plain, size: 16, tint: .secondary) {
            perform(restart.action)
        }
    }

    private func buttons(_ list: [PhonesCardModel.Button]) -> some View {
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(list) { button in
                GlassButton(button.title, prominence: button.prominent ? .accent : .standard) { perform(button.action) }
                    .lineLimit(1)
                    .fixedSize()
            }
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

// MARK: - Settings

struct PhonesSettings: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("Show on Home, in place of Now Playing and Convert", isOn: settings.binding(PhonesModule.showOnHomeKey))
            } footer: {
                Text(
                    "Off: Phones has a tab of its own. On: a compact card takes the place of Now Playing and Convert on "
                        + "Home while a phone or an app session is there. Both keep working: drops still convert, and "
                        + "what is playing still shows beside the notch."
                )
            }
        }
        .formStyle(.grouped)
    }
}

/// What a phone shows, on the right of its row: the name of the window it is live on, a menu of the others when
/// there are any; for a phone on none, "Show" with a menu of two or more. Nothing for a row with neither.
private struct ShowControl: View {
    let row: PhonesCardModel.Row
    let perform: (CardAction) -> Void

    var body: some View {
        // Just the name: where the phone is live needs no "Showing" in front, and the name gets the room.
        if let showing = row.showing {
            if row.choices.isEmpty {
                Text(showing).notchStyle(.caption).lineLimit(1).fixedSize().accessibilityLabel("Showing \(showing)")
            } else {
                menu(showing).accessibilityLabel("Showing \(showing). Show another window's app")
            }
        } else if !row.choices.isEmpty {
            menu("Show").accessibilityLabel("Show a branch")
        }
    }

    private func menu(_ title: String) -> some View {
        GlassMenuButton(title, choices: row.choices.map { choice in
            GlassMenuButton.Choice(choice.title, id: "\(choice.action)") { perform(choice.action) }
        })
    }
}
