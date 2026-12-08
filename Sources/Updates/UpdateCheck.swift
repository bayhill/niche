import Foundation
import NotchCore

/// Whether the installed copy can be updated with one click, and if not, why not.
public enum UpdatePath: Sendable, Equatable {
    /// Built from a commit on main with nothing uncommitted: building the newest main loses nothing. The updater
    /// builds in a copy of its own, so what the clone is doing does not matter.
    case oneClick
    /// Built from a commit main does not have (a feature branch), with nothing uncommitted. The updater adds the newest
    /// main to that commit and builds the result, so the branch's changes stay; it stops when the two change the same
    /// lines.
    case withBranch
    /// Built from a branch that changes the same lines as main: the updater tried to put the two together and could
    /// not, and would fail the same way again. A copy built from a later commit starts afresh.
    case clashesWithMain
    /// Built with uncommitted changes, which no update can keep: the updater cannot see them.
    case builtWithChanges

    /// Why there is no Update button, in one plain line; `nil` when there is one.
    public var reason: String? {
        switch self {
        case .oneClick, .withBranch: nil
        case .clashesWithMain: "Your branch and main change the same lines. Merge main into your branch, then build again."
        case .builtWithChanges: "Built with uncommitted changes; update it from your copy of the code."
        }
    }

    /// What Update does to a copy built from a branch, in one plain line; `nil` when it simply installs main.
    public var note: String? {
        switch self {
        case .withBranch: "Built from your branch. Update keeps your changes and adds these updates."
        case .oneClick, .clashesWithMain, .builtWithChanges: nil
        }
    }

    /// Uncommitted changes first: no update can keep them, whether or not the copy was also built from a branch.
    static func classify(builtOnMain: Bool, builtDirty: Bool) -> UpdatePath {
        if builtDirty { return .builtWithChanges }
        return builtOnMain ? .oneClick : .withBranch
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

    public var canInstall: Bool { path.reason == nil }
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
    /// Nothing could be learnt this time: no network, or git failed.
    case couldNotCheck
    /// The clone this copy was built from is not where it was (moved or deleted), so asking again never helps. `path`
    /// is the clone's folder as a person would write it.
    case cloneMissing(path: String)
    /// The clone is there but has no `origin` to ask about main.
    case noOrigin(path: String)
    /// The clone no longer has the commit this copy was built from (a branch deleted and cleaned up, or history
    /// rewritten), so nothing can be compared and no update can start from it, however often it is asked.
    case buildNotInClone

    public var notice: UpdateNotice? {
        if case .found(let notice) = self { notice } else { nil }
    }

    /// What a check that found no updates says, in one plain line; `nil` when it found some.
    public var line: String? {
        switch self {
        case .found: nil
        case .upToDate: "Niche is up to date."
        case .couldNotCheck: "Could not check for updates."
        case .cloneMissing(let path):
            "The copy of the code Niche was built from is no longer at \(path); build Niche again from your clone."
        case .noOrigin(let path):
            "The copy of the code Niche was built from, at \(path), has no origin; build Niche again from a clone that has one."
        case .buildNotInClone: "The commit this copy was built from is no longer in your clone; build it again."
        }
    }
}

/// Asks the clone whether `origin/main` has pull requests the build lacks. Injected so the app's state can be
/// tested without git.
public protocol UpdateChecking: Sendable {
    func check() async -> UpdateCheckResult
}

/// The public address of a clone's remote, which can be asked about main with no credentials at all.
public enum PublicRemote {
    static let gitHubHosts: Set<String> = ["github.com", "www.github.com", "ssh.github.com"]

    /// `https://github.com/<owner>/<repository>.git` for an origin on GitHub, however it is written (`git@github.com:…`,
    /// `ssh://…`, `https://…`, with or without `.git`, a user or a port); `nil` for any other host, a host alias from
    /// `~/.ssh/config`, or a local path. Nothing of the origin's own (a user name, a token) is carried over.
    public static func gitHubURL(forOrigin origin: String) -> String? {
        let origin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        var authority: Substring
        var path: Substring
        if let scheme = origin.range(of: "://") {
            guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(origin[..<scheme.lowerBound].lowercased()),
                  let slash = origin[scheme.upperBound...].firstIndex(of: "/")
            else { return nil }
            authority = origin[scheme.upperBound..<slash]
            path = origin[slash...]
            if let colon = authority.lastIndex(of: ":"), authority[authority.index(after: colon)...].allSatisfy(\.isNumber) {
                authority = authority[..<colon]
            }
        } else if let colon = origin.firstIndex(of: ":"), !origin[..<colon].contains("/") {
            // The scp form, user@host:path.
            authority = origin[..<colon]
            path = origin[origin.index(after: colon)...]
        } else {
            return nil
        }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        guard gitHubHosts.contains(authority.lowercased()) else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let owner = parts[0]
        let repository = parts[1].hasSuffix(".git") ? parts[1].dropLast(4) : parts[1]
        let isName: (Substring) -> Bool = { name in
            !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
        }
        guard isName(owner), isName(repository) else { return nil }
        return "https://github.com/\(owner)/\(repository).git"
    }

    /// The host of an SSH origin (`user@host:path` or `ssh://user@host[:port]/path`) and the origin written for
    /// another host, for an alias from `~/.ssh/config` (`git@github-work:…`) to be looked up; `nil` for any other
    /// form, or a host that is not a plain name, as `ssh -G` would read an option from one starting with `-`.
    static func sshHost(ofOrigin origin: String) -> (host: String, rewritten: @Sendable (String) -> String)? {
        let origin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        var authority: Substring
        var path: Substring
        if let scheme = origin.range(of: "://") {
            guard ["ssh", "git+ssh", "ssh+git"].contains(origin[..<scheme.lowerBound].lowercased()),
                  let slash = origin[scheme.upperBound...].firstIndex(of: "/")
            else { return nil }
            authority = origin[scheme.upperBound..<slash]
            path = origin[origin.index(after: slash)...]
            if let colon = authority.lastIndex(of: ":") { authority = authority[..<colon] }
        } else if let colon = origin.firstIndex(of: ":"), !origin[..<colon].contains("/") {
            authority = origin[..<colon]
            path = origin[origin.index(after: colon)...]
        } else {
            return nil
        }
        if let at = authority.lastIndex(of: "@") { authority = authority[authority.index(after: at)...] }
        guard let first = authority.first, first != "-", first != ".",
              authority.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) })
        else { return nil }
        let rest = String(path)
        return (String(authority), { host in "ssh://\(host)/\(rest)" })
    }

    /// The `hostname` line of `ssh -G`'s answer: the host an alias stands for.
    static func hostName(fromSSHConfig output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "hostname" { return parts[1].trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}

/// The real check, against the clone the app was built from.
///
/// It runs on its own, when Niche opens, when the Mac wakes and once a day, so it must never make anything ask the
/// user for something. Where the clone's origin is on GitHub, whose repositories can be read by anyone when public, it
/// therefore asks GitHub's https address as nobody: no SSH, so no agent (1Password, Secretive, a hardware key) is asked
/// to approve a key, and no credential helper, so no keychain is opened. Only a repository GitHub will not show to
/// nobody (a private fork), or an origin somewhere else, is asked the way the clone itself asks: `origin`, with the
/// user's own SSH settings.
///
/// It asks for main with `git ls-remote`, which writes nothing, and fetches only when the answer differs from the
/// clone's `origin/main`: over the same address, into `origin/main` and nothing else. The clone is the user's and may
/// be in use, so the fetch leaves `FETCH_HEAD` alone, starts no gc or maintenance and runs no hooks; when the user's
/// own git holds `origin/main` at that moment it simply fails, and the next check asks again. Then it lists main's
/// first-parent merges since the built commit, leaving out any whose merged branch the build already contains (the
/// user's own pull request, merged after they built it).
public struct GitUpdateCheck: UpdateChecking {
    static let mainRef = "refs/heads/main"
    static let trackingRef = "refs/remotes/origin/main"
    /// More than this many is "a lot"; the count shown stops here.
    static let mergeLimit = 100

    /// Where main is asked for.
    enum Remote: Equatable {
        /// A public https address, asked as nobody.
        case anonymous(String)
        /// The clone's `origin`, by its own transport.
        case origin
    }

    /// What asking one remote came to.
    enum Asked: Equatable {
        /// The remote's main, which the clone's `origin/main` now has.
        case main(String)
        /// The remote wants to know who is asking: it is not public after all.
        case refused
        case failed
    }

    let build: BuildInfo
    let git: Git
    /// The address that can be asked as nobody, for an origin; `nil` when there is none.
    let publicURL: @Sendable (String) -> String?

    public init(build: BuildInfo, runner: any CommandRunning = ProcessCommandRunner()) {
        self.init(build: build, git: Git(gitDir: build.gitDir, runner: runner))
    }

    init(build: BuildInfo, git: Git, publicURL: @escaping @Sendable (String) -> String? = PublicRemote.gitHubURL(forOrigin:)) {
        self.build = build; self.git = git; self.publicURL = publicURL
    }

    public func check() async -> UpdateCheckResult {
        let origin = await git.run(["config", "--get", "remote.origin.url"])
        guard origin.succeeded else { return await whyNoOrigin(origin) }
        guard let main = await refreshMain(origin: origin.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .couldNotCheck
        }
        guard main != build.commit, main != build.combinedMain else { return .upToDate }
        guard let onMain = await git.isAncestor(build.commit, of: main) else {
            return await hasBuildCommit() == false ? .buildNotInClone : .couldNotCheck
        }
        guard let merges = await newMerges(main: main) else { return .couldNotCheck }
        guard !merges.isEmpty else { return .upToDate }
        let path = UpdatePath.classify(builtOnMain: onMain, builtDirty: build.dirty)
        return .found(UpdateNotice(mainCommit: main, merges: merges, path: path))
    }

    /// Why the clone named no origin: it has none, or it is not there at all. Git answers "not set" (1) for both, so
    /// it is asked whether there is a repository; anything it cannot say stays "could not check".
    func whyNoOrigin(_ asked: CommandResult) async -> UpdateCheckResult {
        guard asked.status == 1, !asked.timedOut else { return .couldNotCheck }
        let repository = await git.run(["rev-parse", "--git-dir"])
        guard !repository.timedOut, repository.status == 0 || repository.status == 128 else { return .couldNotCheck }
        return repository.status == 0 ? .noOrigin(path: clonePath) : .cloneMissing(path: clonePath)
    }

    /// The clone's folder as a person would write it: the folder its `.git` is in, with `~` for their home.
    var clonePath: String {
        let folder = build.gitDir.lastPathComponent == ".git" ? build.gitDir.deletingLastPathComponent() : build.gitDir
        return ((folder.path(percentEncoded: false) as NSString).standardizingPath as NSString).abbreviatingWithTildeInPath
    }

    /// The remote's main, fetched into `origin/main` when the clone does not have it yet; `nil` on any failure. The
    /// clone's own origin is asked only when there is no public address, or the public one turned nobody away: never
    /// because the network was down, which would bring SSH, and its agent, into every wake without a connection.
    func refreshMain(origin: String) async -> String? {
        if let url = await anonymousURL(forOrigin: origin) {
            switch await ask(.anonymous(url)) {
            case .main(let main): return main
            case .failed: return nil
            case .refused: break
            }
        }
        if case .main(let main) = await ask(.origin) { return main }
        return nil
    }

    /// The public address for `origin`, when git would really use it as it is written: a `url.<base>.insteadOf` that
    /// turns https addresses into SSH ones would make the anonymous question an SSH one after all. An SSH origin whose
    /// host is an alias in `~/.ssh/config` (`git@github-work:…`) is looked up with `ssh -G`, which only reads the
    /// config: it connects to nothing and never asks an agent. An alias for GitHub is then asked as nobody too, rather
    /// than through SSH and its agent (1Password, Secretive) at every check. Only when git reaches origin with the
    /// default ssh: a `core.sshCommand`, `GIT_SSH_COMMAND` or `GIT_SSH` of the user's can read another config
    /// (`ssh -F …`) or be another ssh, and then `/usr/bin/ssh -G` would say where an alias leads for an ssh git never runs.
    func anonymousURL(forOrigin origin: String) async -> String? {
        var url = publicURL(origin)
        if url == nil, let ssh = PublicRemote.sshHost(ofOrigin: origin), !PublicRemote.gitHubHosts.contains(ssh.host.lowercased()),
           await git.sshSettings() == [Git.batchSSH],
           let host = await sshHostName(ssh.host), PublicRemote.gitHubHosts.contains(host.lowercased()) {
            url = publicURL(ssh.rewritten(host))
        }
        guard let url, await git.output(["ls-remote", "--get-url", url]) == url else { return nil }
        return url
    }

    /// The host `alias` stands for in the user's SSH config, from `ssh -G`; `nil` when ssh cannot say.
    func sshHostName(_ alias: String) async -> String? {
        let answer = await git.runner.run(
            URL(filePath: "/usr/bin/ssh"), arguments: ["-G", alias], environment: nil, timeout: .seconds(5)
        )
        guard answer.status == 0, !answer.timedOut else { return nil }
        return PublicRemote.hostName(fromSSHConfig: answer.text)
    }

    /// Asks one remote for main, and fetches it into `origin/main` when the clone does not have that commit there.
    func ask(_ remote: Remote) async -> Asked {
        let name: String
        let settings: [String]
        let environment: [String: String]
        switch remote {
        case .anonymous(let url): (name, settings, environment) = (url, Git.anonymous, Git.anonymousEnvironment)
        case .origin: (name, settings, environment) = ("origin", await git.sshSettings(), [:])
        }
        let listed = await git.run(["ls-remote", "--quiet", name, Self.mainRef], settings: settings, environment: environment)
        guard listed.succeeded else { return Self.wasRefused(listed) ? .refused : .failed }
        guard let main = listed.text.split(whereSeparator: \.isWhitespace).first.map(String.init), BuildInfo.isFullSHA(main)
        else { return .failed }
        let known = await git.output(["rev-parse", "--verify", "--quiet", "\(Self.trackingRef)^{commit}"])
        if known != main {
            // Once: a ref the user's own git holds locked right now fails this check, and the next one asks again.
            let fetched = await git.run(
                ["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head", name, "+\(Self.mainRef):\(Self.trackingRef)"],
                settings: Git.unattended + settings, environment: environment
            )
            guard fetched.succeeded else { return .failed }
        }
        return .main(main)
    }

    /// Whether a remote asked as nobody wanted a name: git then finds no way to ask for one, and says so. (`LC_ALL=C`
    /// keeps its words English.) A time-out or a network that is down is not a refusal.
    static func wasRefused(_ result: CommandResult) -> Bool {
        guard !result.timedOut, result.status != -1 else { return false }
        let said = String(decoding: result.stderr, as: UTF8.self)
        return said.contains("could not read Username") || said.contains("Authentication failed")
    }

    /// Whether the clone has the commit the copy was built from; `nil` when git cannot be asked. Only asked once the
    /// clone has answered about main, so a missing clone is not taken for a missing commit.
    func hasBuildCommit() async -> Bool? {
        let result = await git.run(["cat-file", "-e", "\(build.commit)^{commit}"])
        return result.timedOut ? nil : result.succeeded
    }

    /// Main's merges since the build, newest first, without those whose branch the build already has; `nil` when git
    /// could not list them, which is not the same as there being none. A build the updater combined with main counts
    /// from that main: the branch commit alone never has main's merges.
    func newMerges(main: String) async -> [Merge]? {
        let since = build.combinedMain ?? build.commit
        guard let text = await git.output([
            "log", "--first-parent", "--merges", "--max-count=\(Self.mergeLimit)", MergeLog.format,
            "\(since)..\(main)", "--",
        ]) else { return nil }
        var merges: [Merge] = []
        for merge in MergeLog.parse(text) {
            if await git.isAncestor(merge.mergedTip, of: build.commit) == true { continue }
            merges.append(merge)
        }
        return merges
    }
}
