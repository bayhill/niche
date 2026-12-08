import Foundation

/// What `scripts/bundle.sh` wrote into Info.plist about where this copy was built from.
///
/// `gitDir` holds the user's name (it is under their home folder): log it only with `privacy: .private`.
public struct BuildInfo: Sendable, Equatable {
    /// The commit that was checked out, as a full SHA.
    public var commit: String
    /// The clone's shared git directory (`git rev-parse --git-common-dir`), absolute. A linked worktree's own
    /// directory is never recorded, since worktrees are removed once their branch is merged.
    public var gitDir: URL
    /// The branch that was checked out; `nil` on a detached HEAD.
    public var branch: String?
    /// The checkout had uncommitted changes, so the commit does not describe the build.
    public var dirty: Bool
    /// The main the updater added to `commit` when it updated a copy built from a branch; `nil` for any other build.
    /// The combined commit lives only in the updater's own copy of the code, so the clone is asked about these two.
    public var combinedMain: String?

    public init(commit: String, gitDir: URL, branch: String? = nil, dirty: Bool = false, combinedMain: String? = nil) {
        self.commit = commit; self.gitDir = gitDir; self.branch = branch; self.dirty = dirty
        self.combinedMain = combinedMain
    }

    /// Read from an Info.plist dictionary; `nil` when the commit or the git directory is missing or malformed (a
    /// build from outside a checkout, `swift run`, or an older bundle.sh), and the app then says nothing about updates.
    public init?(infoDictionary info: [String: Any]) {
        guard let commit = info["NicheBuildCommit"] as? String, Self.isFullSHA(commit),
              let dir = info["NicheGitDir"] as? String, dir.hasPrefix("/")
        else { return nil }
        let branch = (info["NicheBuildBranch"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let main = (info["NicheBuildMain"] as? String).flatMap { Self.isFullSHA($0) ? $0.lowercased() : nil }
        self.init(
            commit: commit.lowercased(), gitDir: URL(filePath: dir, directoryHint: .isDirectory), branch: branch,
            dirty: info["NicheBuildDirty"] as? Bool ?? false, combinedMain: main
        )
    }

    /// The running app's, if it was bundled from a checkout.
    public static var current: BuildInfo? { Bundle.main.infoDictionary.flatMap(BuildInfo.init(infoDictionary:)) }

    static func isFullSHA(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy(\.isHexDigit)
    }
}
