import Foundation
import Security
import Synchronization

/// The two tokens Niche may keep, each its own Keychain item.
public enum GitHubTokenKind: String, Sendable, CaseIterable {
    /// From "Sign In with GitHub", the OAuth device flow.
    case signedIn
    /// Pasted in Settings.
    case pasted
}

/// Keeps GitHub tokens for when gh is not installed. A protocol so the module is tested with a fake and the Keychain
/// is never touched by a test.
public protocol GitHubTokenStoring: Sendable {
    /// The token, or `nil` for none. May ask macOS for permission (the Keychain prompt after a rebuild), so it is
    /// never called on the main actor.
    func token(_ kind: GitHubTokenKind) -> String?
    /// Whether one is stored, read without the secret, so it never prompts.
    func hasToken(_ kind: GitHubTokenKind) -> Bool
    func save(_ token: String, as kind: GitHubTokenKind) throws
    func remove(_ kind: GitHubTokenKind) throws
}

/// What the module uses when it is given no store: no token, and saving one fails. Tests and the sample start here;
/// `PullRequestsModule.live()` hands in the Keychain.
public struct NoTokenStore: GitHubTokenStoring {
    public struct Unavailable: Error {}
    public init() {}
    public func token(_ kind: GitHubTokenKind) -> String? { nil }
    public func hasToken(_ kind: GitHubTokenKind) -> Bool { false }
    public func save(_ token: String, as kind: GitHubTokenKind) throws { throw Unavailable() }
    public func remove(_ kind: GitHubTokenKind) throws {}
}

/// The token in the login keychain: a generic password, service `dev.bayhill.niche.pull-requests`, never in
/// UserDefaults or a file. The default (file-based) keychain, as the data-protection keychain needs an entitlement a
/// locally signed build does not have.
///
/// Checked by hand on 2026-12-07 with a throwaway item from a small binary signed as `scripts/bundle.sh` signs Niche
/// (hardened runtime, Niche's entitlements): signed with the "Niche Local Signing" identity, a rebuild reads and
/// updates the item without a prompt, but may not delete it (`errSecInvalidOwnerEdit`), so saving updates in place and
/// removing falls back to overwriting the secret and marking the item removed. Signed ad hoc, a rebuild reads the
/// attributes freely and the secret only after macOS asks.
public struct KeychainTokenStore: GitHubTokenStoring {
    public static let service = "dev.bayhill.niche.pull-requests"
    /// The account each token is kept under: the pasted one under `github.com`, as it was first kept.
    static func account(_ kind: GitHubTokenKind) -> String {
        switch kind {
        case .pasted: "github.com"
        case .signedIn: "github.com/sign-in"
        }
    }
    /// `kSecAttrComment` of a kept token, and of one removed by a build that could not delete it.
    static let kept = "token", removed = "removed"

    public struct Failure: Error, Equatable {
        public let status: OSStatus
    }

    /// The Keychain service the items are kept under: `service`, or a throwaway one for the opt-in Keychain test.
    let serviceName: String

    public init() { serviceName = Self.service }

    init(service: String) { serviceName = service }

    // No `kSecAttrAccessible`: in the file-based login keychain, without `kSecUseDataProtectionKeychain`, it has no
    // effect, and the data protection keychain needs an entitlement a local build does not have.
    private func query(_ kind: GitHubTokenKind) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: Self.account(kind),
        ]
    }

    public func token(_ kind: GitHubTokenKind) -> String? {
        var query = query(kind)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let item = found as? [String: Any],
              item[kSecAttrComment as String] as? String != Self.removed, let data = item[kSecValueData as String] as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func hasToken(_ kind: GitHubTokenKind) -> Bool {
        var query = query(kind)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let item = found as? [String: Any] else {
            return false
        }
        return item[kSecAttrComment as String] as? String != Self.removed
    }

    /// Updates the item in place when there is one, which a rebuilt Niche may do, else adds it.
    public func save(_ token: String, as kind: GitHubTokenKind) throws {
        let changes: [String: Any] = [kSecValueData as String: Data(token.utf8), kSecAttrComment as String: Self.kept]
        let updated = SecItemUpdate(query(kind) as CFDictionary, changes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure(status: updated) }
        var query = query(kind)
        query.merge(changes) { _, new in new }
        query[kSecAttrLabel as String] = kind == .pasted
            ? "Niche: GitHub token for Pull requests" : "Niche: GitHub sign-in for Pull requests"
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }

    /// Deletes the item; when this build may not (it was saved by another build), overwrites the secret and marks
    /// the item removed, which reads as no token.
    public func remove(_ kind: GitHubTokenKind) throws {
        let deleted = SecItemDelete(query(kind) as CFDictionary)
        if deleted == errSecSuccess || deleted == errSecItemNotFound { return }
        guard deleted == errSecInvalidOwnerEdit else { throw Failure(status: deleted) }
        let changes: [String: Any] = [kSecValueData as String: Data(Self.removed.utf8), kSecAttrComment as String: Self.removed]
        let overwritten = SecItemUpdate(query(kind) as CFDictionary, changes as CFDictionary)
        guard overwritten == errSecSuccess else { throw Failure(status: overwritten) }
    }
}

/// A store that reads the secret once and keeps it in memory, so the Keychain is asked once a run rather than every
/// minute, and a rebuild prompts once. Saving and removing go through it, so it never answers with a stale token: a
/// read still on its way while one of them finishes is not kept (`State.generation`).
final class CachedTokenStore: GitHubTokenStoring {
    private struct State {
        /// Per kind: absent before the first read; `.some(nil)` once read and found empty.
        var cached: [GitHubTokenKind: String?] = [:]
        /// Bumped by every save and removal; a read that began before one keeps nothing.
        var generation = 0
    }

    private let inner: any GitHubTokenStoring
    private let state = Mutex(State())

    init(_ inner: any GitHubTokenStoring) { self.inner = inner }

    func token(_ kind: GitHubTokenKind) -> String? {
        let (known, generation) = state.withLock { ($0.cached[kind], $0.generation) }
        if let known { return known }
        let token = inner.token(kind)
        state.withLock { if $0.generation == generation { $0.cached[kind] = .some(token) } }
        return token
    }

    /// A cached token answers; a cached "none" does not. A read that failed (a Keychain prompt denied after a
    /// rebuild) is cached as none too, though the item is there, and turning the feature off must still find it to
    /// remove it. So the Keychain is asked, without the secret, which never prompts.
    func hasToken(_ kind: GitHubTokenKind) -> Bool {
        if let known = state.withLock({ $0.cached[kind] }), known != nil { return true }
        return inner.hasToken(kind)
    }

    func save(_ token: String, as kind: GitHubTokenKind) throws {
        try inner.save(token, as: kind)
        state.withLock { $0.generation += 1; $0.cached[kind] = .some(token) }
    }

    func remove(_ kind: GitHubTokenKind) throws {
        try inner.remove(kind)
        state.withLock { $0.generation += 1; $0.cached[kind] = .some(nil) }
    }
}

/// Rules for the tokens, and the OAuth app. Pure.
public enum PullRequestsAuth {
    /// The OAuth app "Sign In with GitHub" uses, registered under bayhill on GitHub with its device flow turned on.
    /// A client id is public, not a secret: the device flow needs no client secret. Empty, the button does not
    /// appear.
    public static let oauthClientID = "Ov23liXYLELix5iAqkw6"

    /// Where Niche's access is revoked after Sign Out: GitHub → Settings → Applications → Authorized OAuth Apps.
    /// Sign Out cannot revoke the token itself, which would take the client secret the device flow does without.
    public static let applicationsURL = URL(string: "https://github.com/settings/applications")!

    /// Where a pasted token is deleted on GitHub, which Remove Token cannot do.
    public static let tokensURL = URL(string: "https://github.com/settings/personal-access-tokens")!

    /// Where a fine-grained token is made.
    public static let newTokenURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    /// The token as pasted, without surrounding spaces, when it looks like one of GitHub's (`github_pat_…`,
    /// `ghp_…`): letters, digits and `_`, 20 to 255 characters. Anything else is refused before it is stored or sent.
    public static func cleaned(_ pasted: String) -> String? {
        let token = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (20...255).contains(token.count), token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        else { return nil }
        return token
    }
}
