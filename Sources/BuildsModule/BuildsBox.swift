import NotchCore
import SwiftUI

/// Which of the compact layouts a Home box gets.
enum BuildsBoxFit: Equatable, Sendable {
    /// 1×1: the first row, its name over its state and age.
    case small
    /// One row of Home, two cells or more: the first row, with its branch and workflow at the right.
    case strip
    /// Two rows: the first rows, one under the other.
    case column

    init(_ size: HomeSize) {
        self = size.rows >= 2 ? .column : size.columns >= 2 ? .strip : .small
    }

    /// How many of the page's rows the box shows.
    var rowCount: Int { self == .column ? 3 : 1 }

    /// The rows the box shows: the page's first ones, so the latest run that matters leads (work in flight, then
    /// failures, then the most recent; `BuildBoard.rows`).
    func rows(_ rows: [BuildRow]) -> [BuildRow] { Array(rows.prefix(rowCount)) }

    /// The shown row whose mark the wing's glyph flies into: the announced one when it is shown, else the first.
    static func heroID(shown: [BuildRow], announced: String?) -> String? {
        if let announced, shown.contains(where: { $0.id == announced }) { return announced }
        return shown.first?.id
    }
}

/// What the box says in place of the rows; `nil` when it lists them. Pure.
enum BuildsBoxMessage: Equatable, Sendable {
    case noRepositories
    case ghMissing
    case signedOut

    init?(_ status: BuildsModule.Status) {
        switch status {
        case .noRepositories: self = .noRepositories
        case .ghMissing: self = .ghMissing
        case .signedOut: self = .signedOut
        case .ready: return nil
        }
    }

    var symbol: String {
        switch self {
        case .noRepositories: "folder.badge.plus"
        case .ghMissing: "terminal"
        case .signedOut: "person.crop.circle.badge.questionmark"
        }
    }

    /// The next step, on one line short enough for a single cell; the page explains it.
    var title: String {
        switch self {
        case .noRepositories: "Add a repository in Settings"
        case .ghMissing: "Install the GitHub CLI"
        case .signedOut: "Sign in to the GitHub CLI"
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
            BuildsBoxContent(
                status: module.status, rows: module.rows, announcedID: module.announcedRepositoryID,
                fit: BuildsBoxFit(size), open: module.open
            )
            .onAppear { module.pageAppeared() }
        } else {
            BuildsPage(module: module, scrolls: scrolls)
        }
    }
}

/// The compact box drawn from the module's state: the header, then the latest runs. A click on a row opens its run.
struct BuildsBoxContent: View {
    let status: BuildsModule.Status
    let rows: [BuildRow]
    /// The repository whose run is beside the notch, if any.
    var announcedID: String?
    let fit: BuildsBoxFit
    let open: (BuildRow) -> Void

    var body: some View {
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Builds", symbol: "hammer")
            if let message = BuildsBoxMessage(status) {
                EmptyState(symbol: message.symbol, title: message.title, compact: true)
                    .transition(.opacity)
            } else {
                let shown = fit.rows(rows)
                let heroID = BuildsBoxFit.heroID(shown: shown, announced: announcedID)
                VStack(spacing: Tokens.Spacing.xs) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                        BuildBoxRow(row: row, isHero: row.id == heroID, showsDetails: fit == .strip) { open(row) }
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

/// One repository in two lines: the status mark, the name, and under it the state and how long ago; with
/// `showsDetails`, the branch and the workflow at the right.
private struct BuildBoxRow: View {
    let row: BuildRow
    let isHero: Bool
    let showsDetails: Bool
    let open: () -> Void

    static let detailsWidth: CGFloat = 150

    var body: some View {
        Button(action: open) {
            HStack(spacing: Tokens.Spacing.s) {
                StatusMark(content: row.content)
                    .frame(width: 18, height: 18)
                    .modifier(HeroIf(active: isHero))
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.repository.name).notchStyle(.title).lineLimit(1).truncationMode(.middle)
                    state
                }
                Spacer(minLength: 0)
                if showsDetails, let run = row.run {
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
                AgeText(date: run.state.isActive ? run.createdAt : run.updatedAt)
            }
            .motion(Motion.quick, value: run.state)
        case .loading:
            Text("Loading runs").notchStyle(.caption).lineLimit(1)
        case .noRuns:
            Text("No workflow runs yet").notchStyle(.caption).lineLimit(1)
        case .problem(let problem):
            Text(problem.message(host: row.repository.host)).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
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
