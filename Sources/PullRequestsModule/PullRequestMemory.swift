import CryptoKit
import Foundation
import NotchCore

/// The least that is kept on disk between launches, so the first answer after one can say what changed while Niche
/// was closed: per pull request its id, number, repository (`owner/name`, which can name a private repository), list,
/// state, headline and when it last changed; the review requests already seen, by id; and which rows are unread, by
/// id. No titles, no bodies, no people's names. The account is kept only as a hash of its login, to tell whether the next answer is the same
/// account's.
public struct PullRequestMemory: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public enum State: String, Codable, Sendable { case open, merged }

        public var id: String
        public var number: Int
        public var repository: String
        public var list: PullRequestList
        public var state: State
        public var headline: Headline
        /// Its last update when open; when it merged.
        public var changedAt: Date
    }

    /// The file's format; another is ignored.
    public static let currentVersion = 1
    /// An older memory is ignored: what changed over a longer time is better read on the page than summed up.
    public static let maximumAge: TimeInterval = 7 * 24 * 60 * 60

    public var version = currentVersion
    public var savedAt: Date
    /// SHA-256 of the account's login, in lower case (`accountHash`).
    public var account: String
    /// The lists that were turned on: a list that was off has no entries, which says nothing about it.
    public var lists: [PullRequestList]
    public var entries: [Entry]
    /// The review requests already seen (`PullRequestTracker.seenRequests`); `nil` in a file from before they were
    /// kept, which is read as none.
    public var requests: [PullRequestTracker.SeenRequest]?
    /// The pull requests whose rows are unread (`PullRequestTracker.unread`), sorted; `nil` in a file from before
    /// they were kept, which is read as none.
    public var unread: [String]?

    /// What the tracker holds now, as a memory. A pull request in both lists is kept as yours.
    public init(_ tracker: PullRequestTracker, savedAt: Date) {
        self.savedAt = savedAt
        account = Self.accountHash(tracker.viewer ?? "")
        lists = PullRequestList.allCases.filter { tracker.lists[$0] != nil }
        var seen = Set<String>()
        var entries: [Entry] = []
        for list in [PullRequestList.authored, .toReview] {
            for pr in tracker.lists[list] ?? [] where seen.insert(pr.id).inserted {
                entries.append(Entry(
                    id: pr.id, number: pr.number, repository: pr.repository, list: list, state: .open,
                    headline: PullRequestStatus.headline(pr, in: list), changedAt: pr.updatedAt
                ))
            }
        }
        for merged in tracker.merged where seen.insert(merged.id).inserted {
            let pr = merged.pullRequest
            entries.append(Entry(
                id: pr.id, number: pr.number, repository: pr.repository, list: .authored, state: .merged,
                headline: .merged, changedAt: merged.mergedAt
            ))
        }
        self.entries = entries
        requests = tracker.seenRequests
        unread = tracker.unread.sorted()
    }

    /// Whether this memory says the same as another, whenever each was saved.
    public func sameContent(as other: PullRequestMemory) -> Bool {
        account == other.account && lists == other.lists && entries == other.entries && requests == other.requests
            && unread == other.unread
    }

    /// A hash of a login (SHA-256, unsalted), so the file does not spell out the name and still tells one account from
    /// another. Unsalted, it does not hide a login from someone who guesses it: the README says so plainly.
    public static func accountHash(_ login: String) -> String {
        SHA256.hash(data: Data(login.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The memory's JSON file, the only file the module writes. As `ColourFiles` keeps Colour's history.
public enum PullRequestFiles {
    /// `<appSupport>/PullRequests/memory.json`.
    public static func storeURL(in directories: AppDirectories) -> URL {
        directories.appSupport.appending(path: "PullRequests", directoryHint: .isDirectory).appending(path: "memory.json")
    }

    /// The saved memory, or `nil` when the file is missing, unreadable, of another version, or older than
    /// `PullRequestMemory.maximumAge`: then the first answer is a silent baseline, as on a first run, and a file that
    /// is there but ignored is deleted. One of another account is read, and replaced by the first answer
    /// (`PullRequestRecall.changes` says nothing about it).
    public static func load(from url: URL, now: Date) -> PullRequestMemory? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let memory = try? decoder.decode(PullRequestMemory.self, from: data),
              memory.version == PullRequestMemory.currentVersion,
              now.timeIntervalSince(memory.savedAt) <= PullRequestMemory.maximumAge
        else {
            remove(at: url)
            return nil
        }
        return memory
    }

    /// Deletes the file; nothing when there is none.
    public static func remove(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func save(_ memory: PullRequestMemory, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(memory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// What changed while Niche was closed, from the memory and the first answer after launch. Pure.
public struct PullRequestRecall: Sendable, Equatable {
    public var needsAction = 0
    public var toReview = 0
    public var readyToMerge = 0
    public var merged = 0
    public var closed = 0
    /// The pull requests counted, to mark their rows.
    public var ids: Set<String> = []

    public var isEmpty: Bool { ids.isEmpty }

    /// Yours that were open and are not in the first answer's list: these are looked up, to tell merged from closed.
    /// Only ids GitHub would give: one bad id in the file would fail the whole lookup.
    public static func missing(_ memory: PullRequestMemory, in tracker: PullRequestTracker) -> [String] {
        guard memory.lists.contains(.authored), let authored = tracker.lists[.authored] else { return [] }
        let present = Set(authored.map(\.id))
        return memory.entries
            .filter { $0.list == .authored && $0.state == .open && !present.contains($0.id) && PullRequestsCLI.isNodeID($0.id) }
            .map(\.id)
    }

    /// What changed, by the same rules the tracker follows while running: a merge or a close by someone else, a
    /// headline of yours that turned to one in Needs action or to Ready to merge (not from Open, which only means
    /// GitHub had not yet worked out whether it merges, nor from No reviewer yet without an approval), a review request that is new
    /// (`PullRequestTracker.isNewRequest`) and not on one of yours.
    /// Nothing for another account, or for a list that was off then or is off now.
    /// - Parameters:
    ///   - tracker: after the first answer was observed.
    ///   - left: the lookup of `missing(_:in:)`.
    public static func changes(
        since memory: PullRequestMemory, now tracker: PullRequestTracker, left: [LeftPullRequest]
    ) -> PullRequestRecall {
        var recall = PullRequestRecall()
        guard let viewer = tracker.viewer, memory.account == PullRequestMemory.accountHash(viewer) else { return recall }
        let was = Dictionary(memory.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        if memory.lists.contains(.authored), let authored = tracker.lists[.authored] {
            for pr in authored {
                guard let before = was[pr.id], before.list == .authored, before.state == .open else { continue }
                let headline = PullRequestStatus.headline(pr, in: .authored)
                guard headline != before.headline else { continue }
                // Pushing fixes to changes asked for is your own doing, quiet as it is while Niche runs.
                if before.headline == .changesRequested, headline == .changesPushed { continue }
                // A review not yet asked for is yours to ask: the row says it, and nothing is said at launch.
                if headline == .noReviewer { continue }
                if PullRequestStatus.group(headline, isDraft: pr.isDraft) == .needsAction {
                    recall.needsAction += 1
                    recall.ids.insert(pr.id)
                } else if headline == .readyToMerge, before.headline != .open,
                          before.headline != .noReviewer || pr.review == .approved {
                    recall.readyToMerge += 1
                    recall.ids.insert(pr.id)
                }
            }
            for found in left {
                guard let before = was[found.id], before.list == .authored, before.state == .open else { continue }
                switch found.outcome {
                case .merged(let by) where by != viewer:
                    recall.merged += 1
                    recall.ids.insert(found.id)
                case .closed(let by) where by != viewer:
                    recall.closed += 1
                    recall.ids.insert(found.id)
                default: break
                }
            }
        }
        if memory.lists.contains(.toReview), let toReview = tracker.lists[.toReview] {
            let yours = Set(tracker.lists[.authored]?.map(\.id) ?? [])
            let seen = Dictionary((memory.requests ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            for pr in toReview where was[pr.id] == nil && !yours.contains(pr.id) && !pr.isAuthored(by: viewer)
                && PullRequestTracker.isNewRequest(pr, seen: seen[pr.id], viewer: viewer) {
                recall.toReview += 1
                recall.ids.insert(pr.id)
            }
        }
        return recall
    }

    /// Something in it asks something of you, as `PullRequestEvent.Kind.needsYou` has it: it stays longer.
    public var needsYou: Bool { needsAction + toReview + readyToMerge > 0 }

    /// "1 needs action, 2 to review, 2 merged", "2 need action": what needs you first, then the news.
    public var summary: String {
        [
            (needsAction, needsAction == 1 ? "needs action" : "need action"), (toReview, "to review"),
            (readyToMerge, "ready to merge"), (merged, "merged"), (closed, "closed"),
        ]
        .filter { $0.0 > 0 }
        .map { "\($0.0) \($0.1)" }
        .joined(separator: ", ")
    }

    /// The one note beside the notch: "While Niche was closed" and the summary. Never a title, whatever the setting.
    public var announcement: PullRequestAnnouncement? {
        guard !isEmpty else { return nil }
        return PullRequestAnnouncement(
            pullRequestID: nil, glyph: .symbol("arrow.triangle.pull", needsYou ? .warning : .primary),
            leadingText: "While Niche was closed", trailingText: summary, needsYou: needsYou,
            accessibilityLabel: "While Niche was closed: \(summary)"
        )
    }
}
