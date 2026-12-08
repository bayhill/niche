import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PullRequestsModule

/// A pasted token: the requests sent with it, when it is used, and where it is kept.
@Suite struct TokenTests {
    private let since = Date(timeIntervalSince1970: 1_772_359_200)

    @Test func theListGoesToGitHubsGraphQLWithTheToken() async throws {
        let web = FakeTransport()
        web.answer { _ in .init(status: 200, body: Data(GraphQL.list(viewer: "you", authored: [PRJSON(number: 1)], toReview: []).utf8)) }
        let api = GitHubAPIFetcher(token: "github_pat_invented0123456789", transport: web, logError: { _ in })
        let snapshot = try await api.list(authored: true, toReview: false, mergedSince: since).get()
        #expect(snapshot.authored?.pullRequests.map(\.id) == ["PR_1"])

        let request = try #require(web.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.github.com/graphql")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer github_pat_invented0123456789")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(jsonBody(request))
        #expect(body["query"] as? String == PullRequestsCLI.listQuery)
        let variables = try #require(body["variables"] as? [String: Any])
        #expect(variables["authored"] as? String == PullRequestsCLI.authoredSearch)
        #expect(variables["toReview"] as? String == PullRequestsCLI.toReviewSearch)
        #expect(variables["merged"] as? String == "is:pr author:@me is:merged merged:>=2026-03-01T10:00:00Z")
        #expect(variables["withAuthored"] as? Bool == true)
        #expect(variables["withToReview"] as? Bool == false)
    }

    @Test func theLookupSendsItsIdsAsVariables() async throws {
        let web = FakeTransport()
        web.answer { _ in .init(status: 200, body: Data(GraphQL.lookup([("PR_9", "MERGED", "sam")]).utf8)) }
        let api = GitHubAPIFetcher(token: "ghp_invented0123456789abcd", transport: web, logError: { _ in })
        let left = try await api.lookUp(["PR_9"]).get()
        #expect(left == [LeftPullRequest(id: "PR_9", outcome: .merged(by: "sam"))])
        let body = try #require(web.requests.first.flatMap(jsonBody))
        #expect(body["query"] as? String == PullRequestsCLI.lookupQuery)
        #expect((body["variables"] as? [String: Any])?["ids"] as? [String] == ["PR_9"])
        #expect(await api.lookUp(["PR 9"]) == .failure(.failed), "an id that is not GitHub's is never sent")
        #expect(web.requests.count == 1)
    }

    @Test func aRefusedTokenIsSignedOutAndOtherErrorsFail() async {
        let web = FakeTransport()
        let api = GitHubAPIFetcher(token: "ghp_invented0123456789abcd", transport: web, logError: { _ in })
        web.answer { _ in .init(status: 401, body: Data(#"{"message":"Bad credentials"}"#.utf8)) }
        #expect(await api.list(authored: true, toReview: true, mergedSince: since) == .failure(.signedOut))
        web.answer { _ in .init(status: 502) }
        #expect(await api.list(authored: true, toReview: true, mergedSince: since) == .failure(.failed))
        web.answer { _ in .init(status: 200, body: Data(Recorded.errorsOnly.utf8)) }
        #expect(await api.list(authored: true, toReview: true, mergedSince: since) == .failure(.unreadable))
    }

    @Test func theFeedIsAskedWithItsETag() async throws {
        let web = FakeTransport()
        let api = GitHubAPIFetcher(token: "ghp_invented0123456789abcd", transport: web, logError: { _ in })
        web.answer { _ in .init(status: 304, headers: ["ETag": #""abc""#, "X-Poll-Interval": "90"]) }
        #expect(await api.notifications(etag: #"W/"abc""#) == .unchanged(pollInterval: .seconds(90)))
        let request = try #require(web.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.github.com/notifications?per_page=1")
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == #"W/"abc""#)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer ghp_invented0123456789abcd")

        web.answer { _ in .init(status: 200, headers: ["Etag": #"W/"def""#]) }
        #expect(await api.notifications(etag: nil) == .changed(etag: #"W/"def""#, pollInterval: .seconds(60)))
        #expect(web.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
        // A fine-grained token may not read notifications: the feed stands aside.
        web.answer { _ in .init(status: 403) }
        #expect(await api.notifications(etag: #"W/"def""#) == .unavailable)
    }

    /// gh first; the token only when gh is not installed, and only then is the secret read.
    @Test func ghComesFirstThenTheToken() async throws {
        let gh = FakeGitHub(), web = FakeTransport(), installed = Installed(true)
        let tokens = FakeTokenStore("ghp_invented0123456789abcd")
        gh.list(authored: [PRJSON(number: 1)])
        web.answer { _ in .init(status: 200, body: Data(GraphQL.list(viewer: "you", authored: [PRJSON(number: 2)], toReview: []).utf8)) }
        let cli = GitHubCLIFetcher(runner: gh.runner, isExecutable: { _ in installed.on }, environment: [:], logError: { _ in })
        let source = PullRequestsSource(cli: cli, tokens: tokens, transport: web)

        #expect(try await source.list(authored: true, toReview: true, mergedSince: since).get().authored?.pullRequests.map(\.id) == ["PR_1"])
        #expect(web.requests.isEmpty && tokens.reads == 0, "with gh installed the token is never read")

        installed.on = false
        #expect(try await source.list(authored: true, toReview: true, mergedSince: since).get().authored?.pullRequests.map(\.id) == ["PR_2"])
        #expect(web.requests.count == 1)

        try tokens.remove(.pasted)
        #expect(await source.list(authored: true, toReview: true, mergedSince: since) == .failure(.ghMissing))
        #expect(await source.notifications(etag: nil) == .unavailable)
    }

    @Test func theCacheReadsTheSecretOnce() throws {
        let inner = FakeTokenStore("ghp_invented0123456789abcd")
        let cache = CachedTokenStore(inner)
        #expect(cache.token(.pasted) == "ghp_invented0123456789abcd")
        #expect(cache.token(.pasted) == "ghp_invented0123456789abcd")
        #expect(inner.reads == 1)
        try cache.remove(.pasted)
        #expect(cache.token(.pasted) == nil && !cache.hasToken(.pasted) && inner.stored == nil)
        try cache.save("ghp_another0123456789abcdef", as: .pasted)
        #expect(cache.token(.pasted) == "ghp_another0123456789abcdef" && inner.reads == 1)
        #expect(cache.token(.signedIn) == nil && inner.reads == 2, "each kind is its own")
    }

    /// A secret that could not be read (the Keychain prompt was denied) is cached as none, but the item is still
    /// there: the cache says so, so turning the feature off finds it and removes it.
    @Test func aTokenThatCouldNotBeReadIsStillFoundToRemove() throws {
        let inner = FakeTokenStore("ghp_invented0123456789abcd")
        inner.denyReads()
        let cache = CachedTokenStore(inner)
        #expect(cache.token(.pasted) == nil)
        #expect(cache.hasToken(.pasted), "stored, though not readable")
        try cache.remove(.pasted)
        #expect(!cache.hasToken(.pasted) && inner.stored == nil)
    }

    /// A read still on its way while a save finishes answers with what it read, but does not keep it: the next read
    /// is the saved token.
    @Test func aReadDuringASaveKeepsNothingStale() throws {
        let racing = RacingStore("ghp_old0123456789abcdefghij")
        let cache = CachedTokenStore(racing)
        racing.duringNextRead { try? cache.save("ghp_new0123456789abcdefghij", as: .pasted) }
        #expect(cache.token(.pasted) == "ghp_old0123456789abcdefghij")
        #expect(cache.token(.pasted) == "ghp_new0123456789abcdefghij")
        // The same under a removal: the old secret is answered once, never kept.
        let other = RacingStore("ghp_old0123456789abcdefghij")
        let removing = CachedTokenStore(other)
        other.duringNextRead { try? removing.remove(.pasted) }
        #expect(removing.token(.pasted) == "ghp_old0123456789abcdefghij")
        #expect(removing.token(.pasted) == nil)
    }

    @Test func onlyWhatLooksLikeAGitHubTokenIsKept() {
        #expect(PullRequestsAuth.cleaned("  github_pat_11ABCDEFG0123456789_abcdef \n") == "github_pat_11ABCDEFG0123456789_abcdef")
        #expect(PullRequestsAuth.cleaned("ghp_invented0123456789abcd") == "ghp_invented0123456789abcd")
        for bad in ["", "short", "ghp_has space 0123456789", "ghp_newline\r\nX-Evil: 1", "ghp_ünïcode0123456789abcd", String(repeating: "a", count: 256)] {
            #expect(PullRequestsAuth.cleaned(bad) == nil, "\(bad)")
        }
    }

    @Test func theKeychainStoreUsesTheModulesService() {
        #expect(KeychainTokenStore.service == "dev.bayhill.niche.pull-requests")
        #expect(KeychainTokenStore.account(.pasted) == "github.com")
        #expect(KeychainTokenStore.account(.signedIn) != KeychainTokenStore.account(.pasted))
    }
}

/// The token through the module: Settings saves and removes it, and the prompts know it.
@MainActor @Suite struct ModuleTokenTests {
    @Test func withoutGhAPastedTokenIsTheWayIn() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.installed.on = false
        await h.start()
        await h.waitForSleep()
        #expect(h.module.status == .ghMissing)
        #expect(h.module.prompt?.message == "Paste the Homebrew command in Terminal, or add a GitHub token in Niche Settings.")
        #expect(!h.module.hasToken)

        #expect(await h.module.saveToken("not a token") == false)
        #expect(h.tokens.stored == nil)

        h.web.answer { _ in .init(status: 200, body: Data(GraphQL.list(viewer: "you", authored: [PRJSON(number: 1)], toReview: []).utf8)) }
        #expect(await h.module.saveToken(" ghp_invented0123456789abcd\n"))
        #expect(h.tokens.stored == "ghp_invented0123456789abcd")
        #expect(h.module.hasToken && h.module.usesToken)
        await waitUntil { h.module.status == .ready && h.sleeper.pending == 1 }
        #expect(h.module.rows.map(\.id) == ["PR_1"])
        #expect(h.gh.calls.isEmpty, "gh is not there to run")
        #expect(h.web.requests.contains { $0.url?.host() == "api.github.com" })

        // GitHub refuses it: the prompt sends you to Settings, not to Terminal.
        h.web.answer { _ in .init(status: 401) }
        await h.module.removeToken()
        #expect(h.tokens.stored == nil && !h.module.hasToken)
        _ = await h.module.saveToken("ghp_revoked0123456789abcdef")
        await waitUntil { h.module.status == .signedOut }
        #expect(h.module.prompt?.title == "Paste a new token")
        #expect(h.module.prompt?.action == .openNicheSettings)
    }

    @Test func aKeychainThatSaysNoKeepsNothing() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.tokens.refuse()
        await h.start()
        #expect(await h.module.saveToken("ghp_invented0123456789abcd") == false)
        #expect(!h.module.hasToken)
    }

    @Test func theSampleNeverStoresAToken() async throws {
        let env = try TestEnvironment(); defer { env.cleanUp() }
        let module = PullRequestsModule.sample()
        await module.start(env.context(for: .pullRequests))
        #expect(await module.saveToken("ghp_invented0123456789abcd") == false)
        module.stop()
    }
}

/// A store whose next read runs a hook after it has read the secret and before it answers, as a save from elsewhere
/// finishing while a Keychain read is on its way.
final class RacingStore: GitHubTokenStoring {
    private let inner: FakeTokenStore
    private let hook = Mutex<(@Sendable () -> Void)?>(nil)

    init(_ pasted: String?) { inner = FakeTokenStore(pasted) }

    func duringNextRead(_ run: @escaping @Sendable () -> Void) { hook.withLock { $0 = run } }

    func token(_ kind: GitHubTokenKind) -> String? {
        let value = inner.token(kind)
        hook.withLock { h in defer { h = nil }; return h }?()
        return value
    }
    func hasToken(_ kind: GitHubTokenKind) -> Bool { inner.hasToken(kind) }
    func save(_ token: String, as kind: GitHubTokenKind) throws { try inner.save(token, as: kind) }
    func remove(_ kind: GitHubTokenKind) throws { try inner.remove(kind) }
}
