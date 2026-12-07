import Foundation
import NotchCore
import NotchCoreTesting
import Synchronization
import Testing
@testable import PullRequestsModule

/// "Sign In with GitHub": the device flow's requests, its polling, and where its token stands among the others.
@Suite struct DeviceFlowTests {
    private let now = Date(timeIntervalSince1970: 1_772_359_200)

    private func form(_ request: URLRequest) -> [String: String] {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        var fields: [String: String] = [:]
        for pair in body.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            fields[parts[0]] = parts.count > 1 ? parts[1].removingPercentEncoding : ""
        }
        return fields
    }

    @Test func theRequestsAreGitHubsDeviceFlow() {
        let code = PullRequestDeviceFlow.codeRequest(clientID: "Iv1.invented")
        #expect(code.httpMethod == "POST")
        #expect(code.url?.absoluteString == "https://github.com/login/device/code")
        #expect(code.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(code.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(code.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(String(decoding: code.httpBody ?? Data(), as: UTF8.self) == "client_id=Iv1.invented&scope=repo%20read%3Aorg")
        #expect(form(code) == ["client_id": "Iv1.invented", "scope": "repo read:org"])

        let token = PullRequestDeviceFlow.tokenRequest(clientID: "Iv1.invented", deviceCode: "3584d83530557fdd1f46af8289938c8ef79f9dc5")
        #expect(token.httpMethod == "POST")
        #expect(token.url?.absoluteString == "https://github.com/login/oauth/access_token")
        #expect(token.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(form(token) == [
            "client_id": "Iv1.invented", "device_code": "3584d83530557fdd1f46af8289938c8ef79f9dc5",
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ])
    }

    @Test func readsTheCodeAndOnlySendsYouToGitHub() throws {
        let answer = #"{"device_code":"3584d835","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#
        let code = try #require(PullRequestDeviceFlow.code(Data(answer.utf8), now: now))
        #expect(code.userCode == "WDJB-MJHT")
        #expect(code.verificationURL.absoluteString == "https://github.com/login/device")
        #expect(code.expiresAt == now.addingTimeInterval(900))
        #expect(code.interval == .seconds(5))
        let elsewhere = answer.replacingOccurrences(of: "https://github.com", with: "https://example.com")
        #expect(PullRequestDeviceFlow.code(Data(elsewhere.utf8), now: now) == nil)
        #expect(PullRequestDeviceFlow.code(Data(#"{"error":"device_flow_disabled"}"#.utf8), now: now) == nil)
    }

    @Test func readsEachPollAnswer() {
        func poll(_ json: String) -> PullRequestDeviceFlow.Poll { PullRequestDeviceFlow.poll(Data(json.utf8)) }
        #expect(poll(#"{"error":"authorization_pending"}"#) == .pending)
        #expect(poll(#"{"error":"slow_down","interval":10}"#) == .slowDown)
        #expect(poll(#"{"error":"expired_token"}"#) == .expired)
        #expect(poll(#"{"error":"access_denied"}"#) == .denied)
        #expect(poll(#"{"error":"incorrect_device_code"}"#) == .failed)
        #expect(poll(#"{"access_token":"gho_invented0123456789abcdef","token_type":"bearer","scope":"repo,read:org"}"#) == .token("gho_invented0123456789abcdef"))
        #expect(poll(#"{"access_token":"not a token"}"#) == .failed)
        #expect(poll("not json") == .failed)
    }

    @Test func pollingWaitsSlowsDownAndEnds() {
        let code = PullRequestDeviceFlow.Code(
            deviceCode: "d", userCode: "WDJB-MJHT", verificationURL: URL(string: "https://github.com/login/device")!,
            expiresAt: now.addingTimeInterval(900), interval: .seconds(5)
        )
        var polling = PullRequestDeviceFlow.Polling(code)
        #expect(polling.next(after: .pending, at: now) == .wait(.seconds(5)))
        #expect(polling.next(after: .slowDown, at: now) == .wait(.seconds(10)))
        #expect(polling.next(after: .pending, at: now) == .wait(.seconds(10)), "slow_down lasts")
        #expect(polling.next(after: .slowDown, at: now) == .wait(.seconds(15)))
        #expect(polling.next(after: .token("gho_x"), at: now) == .signedIn(token: "gho_x"))
        #expect(polling.next(after: .denied, at: now) == .failed(.denied))
        #expect(polling.next(after: .expired, at: now) == .failed(.expired))
        #expect(polling.next(after: .failed, at: now) == .failed(.refused))
        #expect(polling.next(after: .pending, at: now.addingTimeInterval(900)) == .failed(.expired), "past its time, whatever GitHub says")
    }

    /// gh first, then the sign-in, then a pasted token.
    @Test func theSignInComesAfterGhAndBeforeAPastedToken() async throws {
        let gh = FakeGitHub(), web = FakeTransport(), installed = Installed(true)
        let tokens = FakeTokenStore("ghp_pasted0123456789abcdef", signedIn: "gho_signedin0123456789abcd")
        let cli = GitHubCLIFetcher(runner: gh.runner, isExecutable: { _ in installed.on }, environment: [:], logError: { _ in })
        let source = PullRequestsSource(cli: cli, tokens: tokens, transport: web)
        web.answer { _ in .init(status: 200, body: Data(GraphQL.list(viewer: "you", authored: [], toReview: []).utf8)) }

        _ = await source.list(authored: true, toReview: true, mergedSince: now)
        #expect(web.requests.isEmpty && gh.listCalls.count == 1)

        installed.on = false
        _ = await source.list(authored: true, toReview: true, mergedSince: now)
        #expect(web.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer gho_signedin0123456789abcd")

        try tokens.remove(.signedIn)
        _ = await source.list(authored: true, toReview: true, mergedSince: now)
        #expect(web.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer ghp_pasted0123456789abcdef")
    }
}

/// The sign-in through the module, with the fake transport and the hand-driven clock and sleep. The module is not
/// started, so the sign-in's waits are the only ones.
@MainActor @Suite struct ModuleSignInTests {
    nonisolated static let codeAnswer = #"{"device_code":"dc","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#

    /// Answers the code request, then each poll in turn.
    private func script(_ h: Harness, polls: [String]) {
        let queue = Mutex(polls)
        h.web.answer { request in
            if request.url?.path() == "/login/device/code" { return .init(status: 200, body: Data(Self.codeAnswer.utf8)) }
            let next = queue.withLock { $0.isEmpty ? #"{"error":"authorization_pending"}"# : $0.removeFirst() }
            return .init(status: 200, body: Data(next.utf8))
        }
    }

    /// The app's own OAuth app, registered under bayhill, which the live module signs in with.
    @Test func theAppIsRegistered() {
        #expect(PullRequestsAuth.oauthClientID == "Ov23liXYLELix5iAqkw6")
        #expect(PullRequestDeviceFlow.scope == "repo read:org")
    }

    @Test func theButtonIsHiddenWithoutAClientID() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        #expect(!h.module.canSignIn)
        h.module.startSignIn()
        await settle()
        #expect(h.module.signIn == .idle)
        #expect(h.web.requests.isEmpty)
        #expect(!PullRequestsModule.sample().canSignIn)
    }

    @Test func signsInAfterPendingAndSlowDown() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        #expect(h.module.canSignIn)
        script(h, polls: [#"{"error":"authorization_pending"}"#, #"{"error":"slow_down"}"#, #"{"access_token":"gho_invented0123456789abcdef"}"#])
        h.module.startSignIn()
        await waitUntil { h.sleeper.pending == 1 }
        #expect(h.module.signIn == .waiting(userCode: "WDJB-MJHT", url: URL(string: "https://github.com/login/device")!))
        #expect(h.outside.opened == [URL(string: "https://github.com/login/device")!])
        h.module.copySignInCode()
        #expect(h.outside.copied == ["WDJB-MJHT"])

        for _ in 0..<2 {
            let before = h.sleeper.requested.count
            h.sleeper.wake()
            await waitUntil { h.sleeper.requested.count > before && h.sleeper.pending == 1 }
        }
        #expect(h.sleeper.requested == [.seconds(5), .seconds(5), .seconds(10)], "slow_down adds five seconds")
        h.sleeper.wake()
        await waitUntil { h.module.isSignedIn }
        #expect(h.module.signIn == .idle)
        #expect(h.tokens.stored(.signedIn) == "gho_invented0123456789abcdef")
        #expect(h.tokens.stored(.pasted) == nil)

        await h.module.signOut()
        #expect(!h.module.isSignedIn && h.tokens.stored(.signedIn) == nil)
    }

    /// Cancelled while the Keychain kept the token: the token is in use, so Sign Out is offered.
    @Test func aCancelAsTheTokenIsSavedStillSignsIn() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        script(h, polls: [#"{"access_token":"gho_invented0123456789abcdef"}"#])
        let entered = Installed(false)
        let proceed = DispatchSemaphore(value: 0)
        h.tokens.whileSaving { entered.on = true; proceed.wait() }
        h.module.startSignIn()
        await waitUntil { h.sleeper.pending == 1 }
        h.sleeper.wake()
        await waitUntil { entered.on }
        h.module.cancelSignIn()
        proceed.signal()
        await waitUntil { h.module.isSignedIn }
        #expect(h.module.isSignedIn, "Sign Out is offered")
        #expect(h.module.signIn == .idle)
        #expect(h.tokens.stored(.signedIn) == "gho_invented0123456789abcdef")
    }

    /// Signing out of the sign-in that was the way in deletes the memory on disk, which was that account's.
    @Test func signingOutDeletesTheMemory() async throws {
        let h = try Harness(); defer { h.cleanUp() }
        h.installed.on = false
        try h.tokens.save("gho_invented0123456789abcdef", as: .signedIn)
        h.web.answer { _ in .init(status: 200, body: Data(GraphQL.list(viewer: "you", authored: [PRJSON(number: 1)], toReview: []).utf8)) }
        await h.start()
        await waitUntil { h.module.status == .ready && h.sleeper.pending == 1 }
        let url = PullRequestFiles.storeURL(in: h.env.directories)
        #expect(FileManager.default.fileExists(atPath: url.path))
        await h.module.signOut()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// Sign Out cannot revoke the token, so Settings says where on GitHub to do it, until the next sign-in starts.
    @Test func signingOutSaysWhereToRevoke() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        try h.tokens.save("gho_invented0123456789abcdef", as: .signedIn)
        await h.start()
        #expect(!h.module.showsRevokeHint)
        await h.module.signOut()
        #expect(h.module.showsRevokeHint)
        #expect(PullRequestsAuth.applicationsURL.absoluteString == "https://github.com/settings/applications")
        script(h, polls: [])
        h.module.startSignIn()
        #expect(!h.module.showsRevokeHint)
        h.module.cancelSignIn()
    }

    /// An organisation that restricts OAuth apps hides its pull requests from the sign-in: the page names it, and an
    /// empty list says so rather than "No open pull requests". Through gh the same answer names nobody.
    @Test func anOrganisationRestrictingOAuthAppsIsNamed() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        h.installed.on = false
        try h.tokens.save("gho_invented0123456789abcdef", as: .signedIn)
        h.web.answer { _ in .init(status: 200, body: Data(GraphQL.restricted(["acme"]).utf8)) }
        await h.start()
        await waitUntil { h.module.status == .ready && h.sleeper.pending == 1 }
        let text = "acme hides its pull requests from Niche: it restricts OAuth apps. An owner can approve Niche, or use gh or a token."
        #expect(h.module.restrictionText == text)
        #expect(h.module.prompt?.title == "Pull requests hidden")
        #expect(h.module.prompt?.message == text)
        #expect(h.module.homePrompt?.message == text)

        h.web.answer { _ in .init(status: 200, body: Data(GraphQL.restricted(["acme", "globex"], authored: [PRJSON(number: 1)]).utf8)) }
        await h.nextRound()
        #expect(h.module.prompt == nil, "rows show, with the line above them")
        #expect(h.module.restrictionText?.hasPrefix("acme and globex hide their pull requests from Niche: they restrict") == true)

        await h.module.signOut()
        #expect(h.module.restrictionText == nil, "a pasted token or gh is not Niche's OAuth app")
    }

    @Test func deniedOrExpiredEndsTheWait() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        script(h, polls: [#"{"error":"access_denied"}"#])
        h.module.startSignIn()
        await waitUntil { h.sleeper.pending == 1 }
        h.sleeper.wake()
        await waitUntil { h.module.signIn != .waiting(userCode: "WDJB-MJHT", url: URL(string: "https://github.com/login/device")!) }
        #expect(h.module.signIn == .failed(.denied))
        #expect(h.tokens.stored(.signedIn) == nil)

        // Pending until the code's fifteen minutes are up.
        script(h, polls: [])
        h.module.startSignIn()
        await waitUntil { h.sleeper.pending == 1 }
        h.clock.advance(900)
        h.sleeper.wake()
        await waitUntil { h.module.signIn == .failed(.expired) }
        #expect(h.module.signIn == .failed(.expired))
    }

    @Test func cancellingStopsPolling() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        script(h, polls: [])
        h.module.startSignIn()
        await waitUntil { h.sleeper.pending == 1 }
        h.module.cancelSignIn()
        await waitUntil { h.sleeper.pending == 0 }
        #expect(h.module.signIn == .idle)
        #expect(h.web.requests.count == 1, "only the code was asked for")
    }

    @Test func noCodeSaysSo() async throws {
        let h = try Harness(oauthClientID: "Iv1.invented"); defer { h.cleanUp() }
        h.web.answer { _ in .init(status: 200, body: Data(#"{"error":"device_flow_disabled"}"#.utf8)) }
        h.module.startSignIn()
        await waitUntil { h.module.signIn == .failed(.noCode) }
        #expect(h.module.signIn == .failed(.noCode))
    }
}
