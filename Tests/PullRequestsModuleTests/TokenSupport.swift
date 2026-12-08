import Foundation
import Synchronization
@testable import PullRequestsModule

/// A token store in memory, counting how often a secret was read.
final class FakeTokenStore: GitHubTokenStoring {
    private struct State {
        var tokens: [GitHubTokenKind: String] = [:]
        var reads = 0
        var refuses = false
        var deniesReads = false
        var onSave: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    init(_ pasted: String? = nil, signedIn: String? = nil) {
        state.withLock { $0.tokens[.pasted] = pasted; $0.tokens[.signedIn] = signedIn }
    }

    /// The pasted token.
    var stored: String? { stored(.pasted) }
    func stored(_ kind: GitHubTokenKind) -> String? { state.withLock { $0.tokens[kind] } }
    var reads: Int { state.withLock { $0.reads } }
    /// Saving fails, as a Keychain that said no.
    func refuse() { state.withLock { $0.refuses = true } }
    /// Reading a secret answers none though it is stored, as a Keychain prompt that was denied.
    func denyReads() { state.withLock { $0.deniesReads = true } }
    /// Runs as a save begins, before it is kept: for what happens while the Keychain is still busy.
    func whileSaving(_ hook: @escaping @Sendable () -> Void) { state.withLock { $0.onSave = hook } }

    func token(_ kind: GitHubTokenKind) -> String? {
        state.withLock { $0.reads += 1; return $0.deniesReads ? nil : $0.tokens[kind] }
    }
    func hasToken(_ kind: GitHubTokenKind) -> Bool { state.withLock { $0.tokens[kind] != nil } }
    func save(_ token: String, as kind: GitHubTokenKind) throws {
        state.withLock { $0.onSave }?()
        try state.withLock { s in
            if s.refuses { throw NoTokenStore.Unavailable() }
            s.tokens[kind] = token
        }
    }
    func remove(_ kind: GitHubTokenKind) throws { state.withLock { $0.tokens[kind] = nil } }
}

/// Answers HTTP requests from what the test set, and records every one.
final class FakeTransport: HTTPTransport {
    struct Reply: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body = Data()
    }

    private struct State {
        var requests: [URLRequest] = []
        var answer: @Sendable (URLRequest) -> Reply = { _ in Reply(status: 500) }
    }

    private let state = Mutex(State())

    var requests: [URLRequest] { state.withLock { $0.requests } }
    func answer(_ reply: @escaping @Sendable (URLRequest) -> Reply) { state.withLock { $0.answer = reply } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let reply = state.withLock { s in
            s.requests.append(request)
            return s.answer(request)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/2", headerFields: reply.headers)!
        return (reply.body, response)
    }
}

/// A request's JSON body, for the GraphQL calls made with a token.
func jsonBody(_ request: URLRequest) -> [String: Any]? {
    request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}
