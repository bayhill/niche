import GitHubSupport
import NotchCore
import SwiftUI

/// The Pull requests page: a header with when it was updated and a refresh button, as Builds has, then the groups by
/// what each pull request needs, as GitHub's Inbox has them (`PullRequestGroup`), each a list of rows. More than fit
/// scroll. The same on its tab and in a Home box of 3×2 or more, but for Recently merged, which only the tab shows.
struct PullRequestsPage: View {
    let module: PullRequestsModule
    /// `false` lays the rows out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    /// In a Home box of 3×2 or more rather than on its own tab: Recently merged is left out.
    var onHome = false

    var body: some View {
        let status = module.status
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader(module.title, symbol: module.symbol) {
                if status == .ready { updated.transition(.opacity) }
            }
            if let line = module.problemLine {
                Text(line).notchStyle(.footnote).lineLimit(1).transition(.opacity)
            }
            if let line = module.restrictionText, !(onHome ? module.homeSections : module.sections).isEmpty {
                Text(line).notchStyle(.footnote).lineLimit(2).transition(.opacity)
            }

            ZStack {
                if let prompt = onHome ? module.homePrompt : module.prompt {
                    PullRequestsStatePrompt(prompt: prompt, module: module).transition(.opacity)
                } else {
                    SectionList(module: module, scrolls: scrolls, onHome: onHome).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .motion(Motion.morph, value: status)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .motion(Motion.quick, value: module.problemLine)
        .motion(Motion.morph, value: status == .ready)
    }

    /// When it was updated, and the refresh button.
    private var updated: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            UpdatedText(lastFetched: module.lastFetched, fetching: module.isFetching)
            GlassIconButton("arrow.clockwise", label: "Refresh", kind: .plain, size: 20) { module.refreshNow() }
                .disabled(module.isFetching)
        }
    }
}

private struct SectionList: View {
    let module: PullRequestsModule
    let scrolls: Bool
    let onHome: Bool

    var body: some View {
        let sections = onHome ? module.homeSections : module.sections
        // The announced row, unless it has none (closed without merging): then the first, so the glyph lands.
        let ids = sections.flatMap { $0.rows.map(\.id) }
        let hero = module.announcedID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        let list = VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 2) {
                    // The count at the heading's size, quieter, as Mail and Reminders show theirs.
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(section.group.title).notchStyle(.title).lineLimit(1)
                        Text(section.countText)
                            .font(NotchTextStyle.title.font)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(section.accessibilityLabel)
                    .accessibilityAddTraits(.isHeader)
                    // A little air under the heading, so it reads as the group's title and not as its first row.
                    .padding(.bottom, Tokens.Spacing.xs)
                    ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                        PullRequestRowView(row: row, isHero: row.id == hero, compact: false, module: module)
                            .motionAppear(min(index, 6))
                            .transition(.asymmetric(insertion: .identity, removal: .opacity))
                    }
                }
            }
            if let cut = module.cutText { Text(cut).notchStyle(.footnote).lineLimit(1) }
        }
        // More air under the page's header than between its parts, so the first group reads as under the page.
        .padding(.top, Tokens.Spacing.s)
        .motion(Motion.morph, value: sections.flatMap { $0.rows.map(\.id) })
        if scrolls {
            // To the panel's edges, which cut the rows.
            ScrollView(.vertical, showsIndicators: false) { list }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollsToEdges(.panel(spacing: Tokens.Spacing.s))
        } else {
            Color.clear.overlay(alignment: .top) { list.fixedSize(horizontal: false, vertical: true) }.clipped()
        }
    }
}

/// One pull request: a blue dot while something on it is unread, its headline as a mark, the title over the headline
/// (and, with room, where it is), and how long ago it changed. A click opens it in the browser, which reads it.
struct PullRequestRowView: View {
    let row: PullRequestRow
    let isHero: Bool
    /// Narrow: the headline alone under the title, and no age.
    let compact: Bool
    let module: PullRequestsModule

    var body: some View {
        Button { module.open(row) } label: {
            // The dot's column is kept whether or not it shows, so a row read does not shift; the dot sits on the
            // title's line, as Mail's does, whatever the row's height.
            HStack(alignment: .pullRequestTitle, spacing: UnreadDot.gap) {
                UnreadDot(isUnread: row.isUnread)
                HStack(spacing: Tokens.Spacing.s) {
                    PullRequestMark(row: row)
                        .frame(width: 18, height: 18)
                        .notchHero(.pullRequests, if: isHero)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.pullRequest.title).notchStyle(.body).lineLimit(1).truncationMode(.tail)
                            .alignmentGuide(.pullRequestTitle) { $0[VerticalAlignment.center] }
                        HStack(spacing: Tokens.Spacing.xs) {
                            Text(row.label)
                                .font(NotchTextStyle.caption.font)
                                .foregroundStyle(row.headline.tint.color)
                                .lineLimit(1)
                                .contentTransition(.opacity)
                                .layoutPriority(1)
                            if !compact {
                                Text(row.pullRequest.reference).notchStyle(.caption).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .motion(Motion.quick, value: row.label)
                    }
                    .frame(minHeight: 30)
                    Spacer(minLength: 0)
                    if !compact { AgeText(since: row.pullRequest.updatedAt) }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .contextMenu {
            Button("Open") { module.open(row) }
            Button("Copy Link") { module.copyLink(row) }
        }
        .help(row.pullRequest.reference)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
        .accessibilityHint(row.pullRequest.url == nil ? "" : "Opens the pull request in the browser")
        .accessibilityAddTraits(.isButton)
    }
}

extension VerticalAlignment {
    private enum PullRequestTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// The middle of a row's title line, which the unread dot sits on.
    static let pullRequestTitle = VerticalAlignment(PullRequestTitle.self)
}

/// Mail's unread dot: the accent, in a column of its own at the start of the row that stays when the dot goes.
/// Silent to VoiceOver: the row's label says "Unread".
struct UnreadDot: View {
    let isUnread: Bool

    /// The dot's size, as Mail draws its own beside a 12 pt title.
    static let size: CGFloat = 8
    /// Between the dot's column and the row's mark.
    static let gap: CGFloat = Tokens.Spacing.xs

    var body: some View {
        StatusDot(.accent, size: Self.size)
            .scaleEffect(isUnread ? 1 : 0.4)
            .opacity(isUnread ? 1 : 0)
            .frame(width: Self.size, height: Self.size)
            .motion(Motion.quick, value: isUnread)
            .accessibilityHidden(true)
    }
}

/// A row's headline at a glance: its shape and tint are `Headline.mark`'s, which the headline's words take too, so
/// the two always say the same thing. Silent to VoiceOver: the row's label says the headline.
struct PullRequestMark: View {
    let row: PullRequestRow

    var body: some View {
        let mark = row.headline.mark
        ZStack {
            switch mark.shape {
            case .dot:
                // GitHub's pending dot, pulsing; Reduce Motion stills it.
                StatusDot(mark.tint.role, pulsing: true, size: 8)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            case .symbol(let name):
                // One identity per headline, so a change swaps the mark with the transition rather than in place.
                symbol(name, mark.tint.color).id(row.headline)
            }
        }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
        .motion(Motion.morph, value: row.headline)
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(NotchTextStyle.title.font)
            .foregroundStyle(color)
            .accessibilityHidden(true)
            .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// Settings pane: which lists, what is said beside the notch, the account, and a token for when gh is not installed.
/// Above the Pull requests settings, whether the feature is on or off: the tokens Niche removed that GitHub still
/// honours, and where to revoke them, as Niche cannot.
struct PullRequestsRevokeNotice: View {
    let settings: SettingsStore

    var body: some View {
        let kinds = PullRequestsModule.revokeReminders(in: settings)
        GroupBox {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.slash").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    if kinds.contains(.signedIn) {
                        Text("Niche removed its GitHub sign-in, but GitHub still lets it in until you revoke it under Settings → Applications → Authorized OAuth Apps.")
                        Link("Open Authorized OAuth Apps", destination: PullRequestsAuth.applicationsURL)
                    }
                    if kinds.contains(.pasted) {
                        Text("Niche removed its token, but the token still works until you delete it on GitHub.")
                        Link("Open Tokens on GitHub", destination: PullRequestsAuth.tokensURL)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Hide") { PullRequestsModule.hideRevokeReminders(in: settings) }
            }
            .padding(4)
        }
    }
}

struct PullRequestsSettings: View {
    let module: PullRequestsModule
    /// The token as it is typed; never kept anywhere but the Keychain once saved.
    @State private var draft = ""
    @State private var refused = false

    var body: some View {
        Form {
            Section("Show") {
                Toggle("Pull requests you opened", isOn: Binding(
                    get: { module.showsAuthored }, set: { module.setShows(.authored, $0) }
                ))
                Toggle("Pull requests waiting for your review", isOn: Binding(
                    get: { module.showsReviewRequests }, set: { module.setShows(.toReview, $0) }
                ))
            }
            Section {
                Toggle("Show changes beside the notch", isOn: Binding(
                    get: { module.showsBesideNotch }, set: { module.setShowsBesideNotch($0) }
                ))
                Toggle("Show titles beside the notch", isOn: Binding(
                    get: { module.showsTitlesInNotch }, set: { module.setShowsTitlesInNotch($0) }
                ))
                .disabled(!module.showsBesideNotch)
            } header: {
                Text("Beside the notch")
            } footer: {
                Text(
                    "Failed checks, requested changes and review requests stay for 30 seconds, good news for 8. "
                        + "With titles off, a count shows instead, so repository work stays private while you share "
                        + "your screen."
                )
            }
            Section {
                Text(accountLine)
            } header: {
                Text("Account")
            } footer: {
                Text(accountFooter)
            }
            if module.canSignIn {
                Section {
                    signInRows
                } header: {
                    Text("Sign in with GitHub")
                } footer: {
                    Text(
                        "Only used when the GitHub CLI is not installed. GitHub asks you to allow read and write access "
                            + "to your private repositories, as it has no read-only choice for them; Niche only reads. "
                            + "The sign-in is kept in the Keychain."
                    )
                }
            }
            Section {
                if module.hasToken {
                    LabeledContent("Token", value: "Saved in the Keychain")
                    if module.pastedTokenIsClassic {
                        Label(
                            "This is a classic token, which can reach every repository its scopes allow. A fine-grained token with read-only access to pull requests is safer.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundStyle(.secondary)
                    }
                    Button("Remove Token") { Task { await module.removeToken() } }
                } else {
                    SecureField("Token", text: $draft)
                        .onSubmit(save)
                    Button("Save Token", action: save)
                        .disabled(draft.isEmpty)
                }
            } header: {
                Text("GitHub token")
            } footer: {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text(
                        refused
                            ? "That does not look like a GitHub token, or the Keychain did not keep it."
                            : "Only used when the GitHub CLI is not installed. Create a fine-grained token with read-only "
                                + "access to pull requests, then paste it here. It is kept in the Keychain."
                    )
                    Link("Create a Token on GitHub", destination: PullRequestsAuth.newTokenURL)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var signInRows: some View {
        switch module.signIn {
        case .asking:
            LabeledContent("GitHub", value: "Asking for a code")
        case .waiting(let code, let url):
            LabeledContent("Enter this code on GitHub") {
                Text(code).notchStyle(.numeric).textSelection(.enabled)
            }
            HStack {
                Button("Copy Code") { module.copySignInCode() }
                Link("Open GitHub", destination: url)
                Spacer()
                Button("Cancel") { module.cancelSignIn() }
            }
        case .idle, .failed:
            if module.isSignedIn {
                LabeledContent("GitHub", value: "Signed in")
                Button("Sign Out") { Task { await module.signOut() } }
            } else {
                if case .failed(let failure) = module.signIn { Text(failure.message) }
                Button("Sign In with GitHub") { module.startSignIn() }
            }
        }
    }

    private func save() {
        let pasted = draft
        Task {
            let saved = await module.saveToken(pasted)
            refused = !saved
            if saved { draft = "" }
        }
    }

    /// Which way it reads, in the order it tries them (`PullRequestsSource`), and what it keeps.
    private var accountFooter: String {
        let without = module.canSignIn
            ? "Without it, with Sign In with GitHub, else with the token below, from api.github.com. "
            : "Without it, with the token below, from api.github.com. "
        return "Read with the GitHub CLI (gh) and its own sign-in when it is installed, from github.com. " + without
            + "To say what changed while Niche was closed, it keeps each pull request's number, repository and status "
            + "on this Mac, never its title."
    }

    private var accountLine: String {
        if let viewer = module.viewer {
            if !module.usesToken { return "Signed in as \(viewer) through the GitHub CLI" }
            return module.isSignedIn ? "Signed in as \(viewer) with GitHub" : "Signed in as \(viewer) with a GitHub token"
        }
        switch module.status {
        case .signedOut where module.usesToken && module.isSignedIn:
            return "GitHub no longer accepts the sign-in. Sign out and sign in again below."
        case .signedOut where module.usesToken: return "GitHub refused the saved token. Paste a new one below."
        case .ghMissing: return "The GitHub CLI is not installed. Run \(GitHubCLI.installCommand) in Terminal, or paste a token below."
        case .signedOut: return "Not signed in. Run \(PullRequestsCLI.signInCommand) in Terminal."
        default: return "Not checked yet"
        }
    }
}

extension MarkTint {
    /// The kit's colour: a role's, or merged's purple (`Tokens.Colors.merged`), as GitHub marks a merged pull request.
    var color: Color {
        switch self {
        case .kit(let role): role.color
        case .merged: Tokens.Colors.merged
        }
    }
}
