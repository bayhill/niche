import Foundation
import NotchCore

/// Whether the installed copy can be updated with one click, and if not, why not.
public enum UpdatePath: Sendable, Equatable {
    /// Built from a commit on main with nothing uncommitted: building the newest main loses nothing. The updater
    /// builds in a copy of its own, so what the clone is doing does not matter.
    case oneClick
    /// Built from a commit main does not have (a feature branch). Installing main would take its changes away.
    case builtFromBranch
    /// Built with uncommitted changes, which installing main would take away.
    case builtWithChanges

    /// Why there is no Update button, in one plain line; `nil` when there is one.
    public var reason: String? {
        switch self {
        case .oneClick: nil
        case .builtFromBranch: "Built from a branch; update it from your copy of the code."
        case .builtWithChanges: "Built with uncommitted changes; update it from your copy of the code."
        }
    }

    /// A branch first: its changes would go whether or not it was also built with uncommitted ones.
    static func classify(builtOnMain: Bool, builtDirty: Bool) -> UpdatePath {
        if !builtOnMain { return .builtFromBranch }
        if builtDirty { return .builtWithChanges }
        return .oneClick
    }
}

/// Pull requests merged into the clone's `origin/main` that the installed copy does not have.
public struct UpdateNotice: Sendable, Equatable {
    /// `origin/main` when it was checked.
    public var mainCommit: String
    /// Newest first; never empty.
    public var merges: [Merge]
    public var path: UpdatePath

    public init(mainCommit: String, merges: [Merge], path: UpdatePath) {
        self.mainCommit = mainCommit; self.merges = merges; self.path = path
    }

    public var canInstall: Bool { path == .oneClick }
    /// The newest merge: a new one is a new update, worth telling about once.
    public var newestMerge: String { merges.first?.commit ?? mainCommit }

    /// "1 update" or "3 updates".
    public var countText: String { merges.count == 1 ? "1 update" : "\(merges.count) updates" }
}

/// What one check learnt.
public enum UpdateCheckResult: Equatable, Sendable {
    /// Main has pull requests this copy lacks.
    case found(UpdateNotice)
    /// Main has nothing this copy lacks.
    case upToDate
    /// Nothing could be learnt: no network, no clone, or a commit the clone does not know.
    case couldNotCheck

    public var notice: UpdateNotice? {
        if case .found(let notice) = self { notice } else { nil }
    }
}

/// Asks the clone whether `origin/main` has pull requests the build lacks. Injected so the app's state can be
/// tested without git.
public protocol UpdateChecking: Sendable {
    func check() async -> UpdateCheckResult
}

/// The real check, against the clone the app was built from.
///
/// It asks the remote for main with `git ls-remote`, which writes nothing, and fetches only when the answer differs
/// from the clone's `origin/main`. Then it lists main's first-parent merges since the built commit, leaving out any
/// whose merged branch the build already contains (the user's own pull request, merged after they built it).
public struct GitUpdateCheck: UpdateChecking {
    static let mainRef = "refs/heads/main"
    static let trackingRef = "refs/remotes/origin/main"
    /// More than this many is "a lot"; the count shown stops here.
    static let mergeLimit = 100

    let build: BuildInfo
    let git: Git

    public init(build: BuildInfo, runner: any CommandRunning = ProcessCommandRunner()) {
        self.init(build: build, git: Git(gitDir: build.gitDir, runner: runner))
    }

    init(build: BuildInfo, git: Git) {
        self.build = build; self.git = git
    }

    public func check() async -> UpdateCheckResult {
        guard let main = await refreshMain() else { return .couldNotCheck }
        guard main != build.commit else { return .upToDate }
        guard let onMain = await git.isAncestor(build.commit, of: main) else { return .couldNotCheck }
        let merges = await newMerges(main: main)
        guard !merges.isEmpty else { return .upToDate }
        let path = UpdatePath.classify(builtOnMain: onMain, builtDirty: build.dirty)
        return .found(UpdateNotice(mainCommit: main, merges: merges, path: path))
    }

    /// The remote's main, fetched into `origin/main` when the clone does not have it yet; `nil` on any failure.
    func refreshMain() async -> String? {
        guard let line = await git.output(["ls-remote", "--quiet", "origin", Self.mainRef]),
              let remote = line.split(whereSeparator: \.isWhitespace).first.map(String.init),
              BuildInfo.isFullSHA(remote)
        else { return nil }
        let known = await git.output(["rev-parse", "--verify", "--quiet", "\(Self.trackingRef)^{commit}"])
        if known != remote {
            let fetched = await git.run([
                "fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "origin", "+\(Self.mainRef):\(Self.trackingRef)",
            ])
            guard fetched.succeeded else { return nil }
        }
        return remote
    }

    /// Main's merges since the build, newest first, without those whose branch the build already has.
    func newMerges(main: String) async -> [Merge] {
        guard let text = await git.output([
            "log", "--first-parent", "--merges", "--max-count=\(Self.mergeLimit)", MergeLog.format,
            "\(build.commit)..\(main)", "--",
        ]) else { return [] }
        var merges: [Merge] = []
        for merge in MergeLog.parse(text) {
            if await git.isAncestor(merge.mergedTip, of: build.commit) == true { continue }
            merges.append(merge)
        }
        return merges
    }
}
