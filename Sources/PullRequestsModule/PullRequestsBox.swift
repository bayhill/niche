import GitHubSupport
import NotchCore
import SwiftUI

/// How a Home widget smaller than the page lays out Pull requests: every row, scrolling under a header that stays,
/// most urgent first, as the page orders them. Pure.
struct PullRequestsBoxLayout: Equatable, Sendable {
    let fit: HomeFit
    /// Points for rows under the header.
    let rowSpace: CGFloat

    init(_ size: HomeSize) {
        fit = HomeFit(size)
        rowSpace = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - Self.headerHeight - Tokens.Spacing.xs
    }

    /// `SectionHeader`'s height.
    static let headerHeight: CGFloat = 16
    /// A row: the title over the headline (a 12 and an 11 pt line, held to `ResultRow`'s 30 pt), with
    /// `RowButtonStyle`'s 4 pt above and below.
    static let rowHeight: CGFloat = 30 + 8

    /// How many whole rows show before the list is scrolled.
    var visibleRows: Int { max(1, Int(rowSpace / Self.rowHeight)) }

    /// Narrow: the headline alone under the title, and no age.
    var compactRows: Bool { fit == .small || fit == .column }

    /// The header's count of the widget's rows, all open (`PullRequestsModule.homeRows`), as the list scrolls past
    /// what the box holds; `nil` with none.
    static func countText(_ rows: [PullRequestRow]) -> String? {
        rows.isEmpty ? nil : "\(rows.count)"
    }

    /// The row whose mark the wing's glyph flies into: the announced one when it shows before any scroll, else the
    /// first, so the glyph never lands below the fold.
    func heroID(rows: [PullRequestRow], announced: String?) -> String? {
        let visible = rows.prefix(visibleRows)
        if let announced, visible.contains(where: { $0.id == announced }) { return announced }
        return rows.first?.id
    }
}

/// What Pull requests says in place of its rows, the same words in every widget size and on the tab; `nil` when it
/// lists them. Pure.
struct PullRequestsPrompt: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Opens Niche Settings on Pull requests, where the lists are turned on.
        case openNicheSettings
        /// Copies a Terminal command for the user to paste.
        case copy(command: String)
    }

    let symbol: String
    let title: String
    let message: String
    let action: Action?

    /// - Parameters:
    ///   - isEmpty: no rows to show.
    ///   - retry: when it asks again, "Tries again in 2 min.", for a first answer that failed.
    ///   - viaToken: gh is not installed and a pasted token is the way in, so signed out means GitHub refused it.
    ///   - viaSignIn: that token is from "Sign In with GitHub".
    ///   - hidden: an organisation hides its pull requests from the sign-in (`restrictionText`): an empty list says
    ///     so rather than "No open pull requests".
    init?(
        _ status: PullRequestsModule.Status, isEmpty: Bool, retry: String?, viaToken: Bool = false, viaSignIn: Bool = false,
        hidden: String? = nil
    ) {
        switch status {
        case .nothingChosen:
            symbol = "arrow.triangle.pull"
            title = "Choose what to show"
            message = "Turn on yours or those waiting for your review in Niche Settings."
            action = .openNicheSettings
        case .ghMissing:
            symbol = "terminal"
            title = "Install the GitHub CLI"
            message = "Paste the Homebrew command in Terminal, or add a GitHub token in Niche Settings."
            action = .copy(command: GitHubCLI.installCommand)
        case .signedOut where viaToken && viaSignIn:
            symbol = "person.crop.circle.badge.questionmark"
            title = "Sign in to GitHub again"
            message = "Sign out and in again in Niche Settings, as GitHub no longer accepts the sign-in."
            action = .openNicheSettings
        case .signedOut where viaToken:
            symbol = "key"
            title = "Paste a new token"
            message = "GitHub refused the saved token, so paste a new one in Niche Settings."
            action = .openNicheSettings
        case .signedOut:
            symbol = "person.crop.circle.badge.questionmark"
            title = "Sign in to GitHub"
            message = "Copy the command, paste it in Terminal and follow its steps."
            action = .copy(command: PullRequestsCLI.signInCommand)
        case .loading:
            symbol = "arrow.triangle.pull"
            title = "Loading pull requests"
            message = "Yours and those waiting for your review show here."
            action = nil
        case .failed:
            symbol = "wifi.exclamationmark"
            title = "GitHub did not answer"
            message = retry ?? "Tries again soon."
            action = nil
        case .ready where isEmpty && hidden != nil:
            symbol = "eye.slash"
            title = "Pull requests hidden"
            message = hidden ?? ""
            action = nil
        case .ready:
            guard isEmpty else { return nil }
            symbol = "checkmark.circle"
            title = "No open pull requests"
            message = "Yours and those waiting for your review show here."
            action = nil
        }
    }

    /// The button, unless it is Settings and the app cannot open them.
    func action(canOpenSettings: Bool) -> Action? {
        action != .openNicheSettings || canOpenSettings ? action : nil
    }
}

/// A `PullRequestsPrompt` drawn as the kit's state prompt, with "Copied" on its button for a moment after a copy.
struct PullRequestsStatePrompt: View {
    let prompt: PullRequestsPrompt
    let module: PullRequestsModule

    var body: some View {
        StatePrompt(
            symbol: prompt.symbol, title: prompt.title, message: prompt.message,
            action: prompt.action(canOpenSettings: module.canOpenSettings).map(stateAction)
        )
    }

    private func stateAction(_ action: PullRequestsPrompt.Action) -> StateAction {
        switch action {
        case .openNicheSettings:
            StateAction("Open Niche Settings", symbol: "gearshape", prominence: .accent) { module.openSettings() }
        case .copy(let command):
            StateAction(
                module.commandCopied ? "Copied" : "Copy Command", symbol: module.commandCopied ? "checkmark" : "doc.on.doc",
                prominence: .accent
            ) { module.copyCommand(command) }
        }
    }
}

/// The module's view: the compact box in a Home box smaller than the page, the page on its own tab or in a box at
/// least 3×2. Either one counts as the page being on screen while it shows.
struct PullRequestsPanel: View {
    let module: PullRequestsModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        Group {
            if let size, HomeFit(size, fullIsPage: true) != .page {
                PullRequestsBoxContent(module: module, layout: PullRequestsBoxLayout(size), scrolls: scrolls)
            } else {
                PullRequestsPage(module: module, scrolls: scrolls, onHome: size != nil)
            }
        }
        .onAppear { module.pageAppeared() }
        .onDisappear { module.pageDisappeared() }
    }
}

/// The compact box drawn from the module's state: the header, then every row, most urgent first, scrolling past what
/// the box holds. A click on a row opens its pull request.
struct PullRequestsBoxContent: View {
    let module: PullRequestsModule
    let layout: PullRequestsBoxLayout
    /// `false` lays the rows out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true

    var body: some View {
        let status = module.status
        let rows = module.homeRows
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Pull requests", symbol: module.symbol, count: status == .ready ? PullRequestsBoxLayout.countText(rows) : nil)
            if let prompt = module.homePrompt {
                PullRequestsStatePrompt(prompt: prompt, module: module).transition(.opacity)
            } else {
                let heroID = layout.heroID(rows: rows, announced: module.announcedID)
                // No gap: each row's own 4 pt above and below keeps rows apart. Sideways the rows' hover fill bleeds
                // into the card's margin, so their unread dots' column lines up with the header's symbol.
                let list = VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        PullRequestRowView(row: row, isHero: row.id == heroID, compact: layout.compactRows, module: module)
                            .motionAppear(min(index, 6))
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .rowBleed()
                Group {
                    if scrolls {
                        // To the card's edges, which cut the rows; the header stays put above them. Home's arranging
                        // turns hit testing off on the box, so the scroll never takes its drag.
                        ScrollView(.vertical, showsIndicators: false) { list }
                            .scrollEdgeEffectStyle(.soft, for: .vertical)
                            .scrollsToEdges()
                    } else {
                        Color.clear.overlay(alignment: .top) { list.fixedSize(horizontal: false, vertical: true) }.clipped()
                    }
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: status)
        .motion(Motion.morph, value: rows.map(\.id))
    }
}
