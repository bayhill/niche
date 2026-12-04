import NotchCore
import SwiftUI

/// How a Home widget lays out Builds: the kit's fit for its shape, and as many rows as its height holds.
struct BuildsBoxLayout: Equatable, Sendable {
    let fit: HomeFit
    /// Points left for rows under the header.
    let rowSpace: CGFloat

    init(_ size: HomeSize) {
        fit = HomeFit(size)
        rowSpace = PanelLayout.boxSize(for: size).height - 2 * Tokens.Spacing.m - Self.headerHeight - Tokens.Spacing.xs
    }

    /// `SectionHeader`'s height.
    static let headerHeight: CGFloat = 16

    /// A row's height with its details where `details` puts them, `RowButtonStyle`'s 4 pt above and below included:
    /// the name over the state (a 12 and an 11 pt line, held to `ResultRow`'s 30 pt), then an 11 pt line, with its
    /// 1 pt gap, for each line of details under them.
    static func rowHeight(_ details: BuildBoxDetails) -> CGFloat {
        let detailLines: CGFloat = switch details {
        case .none, .trailing: 0
        case .belowJoined: 1
        case .below: 2
        }
        return 30 + detailLines * 14 + 8
    }

    /// How many of the page's rows the widget shows: as many plain rows as fit.
    var rowCount: Int { max(1, Int(rowSpace / Self.rowHeight(.none))) }

    /// The rows the widget shows: the page's first ones, so the latest run that matters leads (work in flight, then
    /// failures, then the most recent; `BuildBoard.rows`).
    func rows(_ rows: [BuildRow]) -> [BuildRow] { Array(rows.prefix(rowCount)) }

    /// Where a row's branch and workflow go: at the right where the widget is two cells wide; in one column, under
    /// the state, a line each or sharing one, whichever of those the shown rows have height for; else nowhere.
    func details(total: Int) -> BuildBoxDetails {
        switch fit {
        case .small: return .none
        case .strip, .large, .page: return .trailing
        case .column:
            let shown = CGFloat(min(total, rowCount))
            return [.below, .belowJoined].first { shown * Self.rowHeight($0) <= rowSpace } ?? .none
        }
    }

    /// The header's count when some repositories are only on the page: "1 of 4"; `nil` when all show.
    func countText(total: Int) -> String? {
        total > rowCount ? "\(rowCount) of \(total)" : nil
    }

    /// The shown row whose mark the wing's glyph flies into: the announced one when it is shown, else the first.
    static func heroID(shown: [BuildRow], announced: String?) -> String? {
        if let announced, shown.contains(where: { $0.id == announced }) { return announced }
        return shown.first?.id
    }
}

/// Where a box row shows its run's branch and workflow.
enum BuildBoxDetails: Equatable, Sendable {
    case none
    /// At the right of the name, in a column of their own.
    case trailing
    /// Under the state, one line each.
    case below
    /// Under the state, on one line together.
    case belowJoined

    var isBelow: Bool { self == .below || self == .belowJoined }
}

/// What Builds says in place of its rows, the same words in every widget size and on the tab; `nil` when it lists
/// them. Pure.
struct BuildsPrompt: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// Opens Niche Settings on Builds, where repositories are added.
        case openNicheSettings
        /// Copies a Terminal command for the user to paste.
        case copy(command: String)
    }

    let symbol: String
    let title: String
    let message: String
    let action: Action

    /// - Parameter hosts: the repositories' hosts, which name what to sign in to.
    init?(_ status: BuildsModule.Status, hosts: [String]) {
        switch status {
        case .noRepositories:
            symbol = "folder.badge.plus"
            title = "Add a repository"
            message = "CI runs for the branch checked out in each repository show here."
            action = .openNicheSettings
        case .ghMissing:
            symbol = "terminal"
            title = "Install the GitHub CLI"
            message = "Builds reads runs through it. Copy the Homebrew command and paste it in Terminal."
            action = .copy(command: GitHubCLI.installCommand)
        case .signedOut:
            symbol = "person.crop.circle.badge.questionmark"
            title = "Sign in to GitHub"
            message = "Copy the command, paste it in Terminal and follow its steps."
            action = .copy(command: GitHubCLI.signInCommand(hosts: hosts))
        case .ready:
            return nil
        }
    }

    /// The button where it fits: none for Settings when the app cannot open them, and none in a single cell, where
    /// "Open Niche Settings" leaves the title too little room; a double-click opens the tab, which has it.
    func action(in size: HomeSize?, canOpenSettings: Bool) -> Action? {
        guard action == .openNicheSettings else { return action }
        return canOpenSettings && size != .small ? action : nil
    }
}

/// A `BuildsPrompt` drawn as the kit's state prompt, with "Copied" on its button for a moment after a copy.
struct BuildsStatePrompt: View {
    let prompt: BuildsPrompt
    let module: BuildsModule
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        StatePrompt(
            symbol: prompt.symbol, title: prompt.title, message: prompt.message,
            action: prompt.action(in: size, canOpenSettings: module.canOpenSettings).map(stateAction)
        )
    }

    private func stateAction(_ action: BuildsPrompt.Action) -> StateAction {
        switch action {
        case .openNicheSettings:
            StateAction("Open Niche Settings", prominence: .accent) { module.openSettings() }
        case .copy(let command):
            StateAction(module.commandCopied ? "Copied" : "Copy Command", prominence: .accent) { module.copyCommand(command) }
        }
    }
}

/// The module's view: the compact box in a Home box smaller than the whole grid, the page on its own tab or across
/// all of Home.
struct BuildsPanel: View {
    let module: BuildsModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let size, size != .full {
            BuildsBoxContent(module: module, layout: BuildsBoxLayout(size))
                .onAppear { module.pageAppeared() }
        } else {
            BuildsPage(module: module, scrolls: scrolls)
        }
    }
}

/// The compact box drawn from the module's state: the header, then the latest runs. A click on a row opens its run.
struct BuildsBoxContent: View {
    let module: BuildsModule
    let layout: BuildsBoxLayout

    var body: some View {
        let status = module.status
        let rows = module.rows
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Builds", symbol: "hammer", count: status == .ready ? layout.countText(total: rows.count) : nil)
            if let prompt = module.prompt {
                BuildsStatePrompt(prompt: prompt, module: module).transition(.opacity)
            } else {
                let shown = layout.rows(rows)
                let heroID = BuildsBoxLayout.heroID(shown: shown, announced: module.announcedRepositoryID)
                let details = layout.details(total: rows.count)
                // No gap: each row's own 4 pt above and below keeps rows apart.
                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                        BuildBoxRow(row: row, isHero: row.id == heroID, details: details) { module.open(row) }
                            .motionAppear(index)
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
                .transition(.opacity)
            }
        }
        .motion(Motion.morph, value: status)
        .motion(Motion.morph, value: rows.map(\.id))
    }
}

/// One repository in two lines: the status mark, the name, and under it the state and how long ago; the branch and
/// the workflow at the right or under them, as `details` says.
private struct BuildBoxRow: View {
    let row: BuildRow
    let isHero: Bool
    let details: BuildBoxDetails
    let open: () -> Void

    static let detailsWidth: CGFloat = 150

    var body: some View {
        Button(action: open) {
            HStack(alignment: details.isBelow ? .top : .center, spacing: Tokens.Spacing.s) {
                StatusMark(content: row.content)
                    .frame(width: 18, height: 18)
                    .modifier(HeroIf(active: isHero))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.repository.name).notchStyle(.body).lineLimit(1).truncationMode(.middle)
                    state
                    if let run = row.run {
                        switch details {
                        case .below:
                            BranchLabel(branch: run.branch)
                            Text(run.workflow).notchStyle(.caption).lineLimit(1)
                        case .belowJoined:
                            HStack(spacing: Tokens.Spacing.s) {
                                BranchLabel(branch: run.branch).layoutPriority(1)
                                Text(run.workflow).notchStyle(.caption).lineLimit(1)
                            }
                        case .none, .trailing:
                            EmptyView()
                        }
                    }
                }
                .frame(minHeight: 30)
                Spacer(minLength: 0)
                if details == .trailing, let run = row.run {
                    VStack(alignment: .leading, spacing: 1) {
                        BranchLabel(branch: run.branch)
                        Text(run.workflow).notchStyle(.caption).lineLimit(1)
                    }
                    .frame(width: Self.detailsWidth, alignment: .leading)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .disabled(row.run?.url == nil)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(row.run?.url == nil ? "" : "Opens the run in the browser")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var state: some View {
        switch row.content {
        case .run(let run):
            HStack(spacing: Tokens.Spacing.xs) {
                Text(run.state.label)
                    .font(NotchTextStyle.caption.font)
                    .foregroundStyle(BuildRowView.tint(run.state).color)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                RunTime(run: run)
            }
            .motion(Motion.quick, value: run.state)
        case .loading:
            Text("Loading runs").notchStyle(.caption).lineLimit(1)
        case .noRuns:
            Text("No workflow runs yet").notchStyle(.caption).lineLimit(1)
        case .problem(let problem):
            Text(problem.message(host: row.repository.host))
                .notchStyle(.caption)
                // As many lines as the row's details would have taken, so the row keeps its height.
                .lineLimit(details == .below ? 3 : details == .belowJoined ? 2 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: details.isBelow)
        }
    }

    private var help: String {
        guard let run = row.run else {
            if case .problem(let problem) = row.content { return problem.message(host: row.repository.host) }
            return row.repository.slug
        }
        return "\(row.repository.slug), \(run.branch), \(run.workflow)"
    }

    private var accessibilityText: String {
        let repository = row.repository.slug
        switch row.content {
        case .run(let run): return "\(repository), \(run.branch), \(run.workflow), \(run.state.label)"
        case .loading: return "\(repository), loading"
        case .noRuns: return "\(repository), no workflow runs"
        case .problem(let problem): return "\(repository), \(problem.message(host: row.repository.host))"
        }
    }
}
