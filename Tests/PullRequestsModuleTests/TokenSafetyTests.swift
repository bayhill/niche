import Foundation
import NotchCore
import NotchCoreTesting
import Testing
@testable import PullRequestsModule

/// What turning Pull requests off, signing out and removing a token leave behind, and what Settings says about it.
@MainActor @Suite struct TokenSafetyTests {
    /// Off leaves nothing behind: both tokens go with the memory, and Settings says where on GitHub to revoke them,
    /// after a relaunch too, until hidden. Quitting Niche, with the feature still on, keeps them.
    @Test func turningOffRemovesBothTokensAndSaysWhereToRevoke() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        CoreSettings.setEnabled(.pullRequests, true, in: h.env.settings)
        try h.tokens.save("ghp_invented0123456789abcd", as: .pasted)
        try h.tokens.save("gho_invented0123456789abcdef", as: .signedIn)
        await h.start()
        #expect(h.module.hasToken && h.module.isSignedIn)

        h.module.stop()
        #expect(h.tokens.stored(.pasted) != nil && h.tokens.stored(.signedIn) != nil, "quitting keeps them")
        #expect(h.module.settingsNotice(h.env.settings) == nil)

        await h.start()
        CoreSettings.setEnabled(.pullRequests, false, in: h.env.settings)
        h.module.stop()
        #expect(h.tokens.stored(.pasted) == nil && h.tokens.stored(.signedIn) == nil)
        #expect(!h.module.hasToken && !h.module.isSignedIn)
        #expect(!FileManager.default.fileExists(atPath: PullRequestFiles.storeURL(in: h.env.directories).path))
        #expect(PullRequestsModule.revokeReminders(in: h.env.settings) == [.signedIn, .pasted])

        // A module that never started, as after a relaunch with the feature off, still shows it from the settings.
        let relaunched = PullRequestsModule.live()
        #expect(relaunched.settingsNotice(h.env.settings) != nil)
        PullRequestsModule.hideRevokeReminders(in: h.env.settings)
        #expect(relaunched.settingsNotice(h.env.settings) == nil)
        #expect(PullRequestsAuth.tokensURL.absoluteString == "https://github.com/settings/personal-access-tokens")
    }

    /// Remove Token cannot delete the token on GitHub either: Settings says where, until a token is saved again.
    @Test func removingATokenSaysWhereToDeleteIt() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        try h.tokens.save("ghp_invented0123456789abcd", as: .pasted)
        await h.start()
        await h.module.removeToken()
        #expect(PullRequestsModule.revokeReminders(in: h.env.settings) == [.pasted])
        #expect(!h.module.showsRevokeHint, "that one is the sign-in's")
        #expect(await h.module.saveToken("ghp_another0123456789abcde"))
        #expect(PullRequestsModule.revokeReminders(in: h.env.settings).isEmpty)
    }

    /// A pasted classic token works, but is not the read-only kind Settings asks for: GitHub names its scopes, and
    /// Settings says so. A fine-grained one has none; the sign-in's scopes are known and not pointed out.
    @Test func aPastedClassicTokenIsPointedOut() async throws {
        let answer = Data(GraphQL.list(viewer: "you", authored: [PRJSON(number: 1)], toReview: []).utf8)
        for (kind, header, classic) in [
            (GitHubTokenKind.pasted, "repo, read:org", true),
            (.pasted, nil, false),
            (.pasted, "", false),
            (.signedIn, "repo, read:org", false),
        ] as [(GitHubTokenKind, String?, Bool)] {
            let h = try Harness(); defer { h.cleanUp() }
            h.installed.on = false
            try h.tokens.save(kind == .pasted ? "ghp_invented0123456789abcd" : "gho_invented0123456789abcdef", as: kind)
            h.web.answer { _ in .init(status: 200, headers: header.map { ["X-OAuth-Scopes": $0] } ?? [:], body: answer) }
            await h.start()
            await waitUntil { h.module.status == .ready }
            #expect(h.module.pastedTokenIsClassic == classic, "\(kind) \(header ?? "none")")
            if classic {
                await h.module.removeToken()
                #expect(!h.module.pastedTokenIsClassic)
            }
        }
    }

    /// The token never follows a redirect: the session answers every one with no request.
    @Test func theTransportRefusesRedirects() async throws {
        let refuser = URLSessionTransport.RefusesRedirects()
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://api.github.com/graphql")!)
        let response = try #require(HTTPURLResponse(
            url: URL(string: "https://api.github.com/graphql")!, statusCode: 301, httpVersion: nil,
            headerFields: ["Location": "https://example.com/elsewhere"]
        ))
        let next = await refuser.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: URL(string: "https://example.com/elsewhere")!)
        )
        #expect(next == nil)
        task.cancel()
    }

    /// Only what can be an organisation's login is named: GitHub's own rule, letters, digits and hyphens, 1 to 39.
    @Test func onlyAnOrganisationLoginIsNamed() throws {
        let odd = try PullRequestDecoder.snapshot(Data(GraphQL.restricted(["acme approves nothing; see"], authored: []).utf8))
        #expect(odd.restrictedOrganizations.isEmpty)
        let long = try PullRequestDecoder.snapshot(Data(GraphQL.restricted([String(repeating: "a", count: 40)], authored: []).utf8))
        #expect(long.restrictedOrganizations.isEmpty)
        let fine = try PullRequestDecoder.snapshot(Data(GraphQL.restricted(["acme-labs-2"], authored: []).utf8))
        #expect(fine.restrictedOrganizations == ["acme-labs-2"])
    }
}

/// The real Keychain, under a throwaway service. Opt-in, as it writes to the login keychain and macOS may ask first:
/// `NICHE_KEYCHAIN=1 swift test --filter KeychainRoundTripTests`.
@Suite struct KeychainRoundTripTests {
    static var enabled: Bool { ProcessInfo.processInfo.environment["NICHE_KEYCHAIN"] != nil }

    @Test(.enabled(if: KeychainRoundTripTests.enabled, "writes to the login keychain; set NICHE_KEYCHAIN to run it"))
    func savesReadsAndRemoves() throws {
        let store = KeychainTokenStore(service: "dev.bayhill.niche.tests.\(UUID().uuidString)")
        defer { for kind in GitHubTokenKind.allCases { try? store.remove(kind) } }
        for kind in GitHubTokenKind.allCases {
            #expect(!store.hasToken(kind) && store.token(kind) == nil)
            try store.save("ghp_invented0123456789abcd", as: kind)
            #expect(store.hasToken(kind))
            #expect(store.token(kind) == "ghp_invented0123456789abcd")
            try store.save("ghp_replaced0123456789abcd", as: kind)
            #expect(store.token(kind) == "ghp_replaced0123456789abcd", "saved again: updated in place")
            try store.remove(kind)
            #expect(!store.hasToken(kind) && store.token(kind) == nil)
            try store.remove(kind)
        }
        #expect(store.token(.pasted) == nil && store.token(.signedIn) == nil, "the two are kept apart")
    }

    /// An item this build may not delete is overwritten and marked removed: it then reads as no token.
    @Test(.enabled(if: KeychainRoundTripTests.enabled, "writes to the login keychain; set NICHE_KEYCHAIN to run it"))
    func anItemMarkedRemovedReadsAsNone() throws {
        let service = "dev.bayhill.niche.tests.\(UUID().uuidString)"
        let store = KeychainTokenStore(service: service)
        defer { try? store.remove(.pasted) }
        try store.save("ghp_invented0123456789abcd", as: .pasted)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: KeychainTokenStore.account(.pasted),
        ]
        let marked: [String: Any] = [
            kSecValueData as String: Data(KeychainTokenStore.removed.utf8), kSecAttrComment as String: KeychainTokenStore.removed,
        ]
        #expect(SecItemUpdate(query as CFDictionary, marked as CFDictionary) == errSecSuccess)
        #expect(!store.hasToken(.pasted))
        #expect(store.token(.pasted) == nil)
    }
}
