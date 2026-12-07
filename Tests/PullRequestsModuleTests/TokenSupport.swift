import Foundation
import Synchronization
@testable import PullRequestsModule

/// A token store in memory, counting how often the secret was read.
final class FakeTokenStore: GitHubTokenStoring {
    private struct State {
        var token: String?
        var reads = 0
        var refuses = false
    }

    private let state = Mutex(State())

    init(_ token: String? = nil) { state.withLock { $0.token = token } }

    var stored: String? { state.withLock { $0.token } }
    var reads: Int { state.withLock { $0.reads } }
    /// Saving fails, as a Keychain that said no.
    func refuse() { state.withLock { $0.refuses = true } }

    func token() -> String? { state.withLock { $0.reads += 1; return $0.token } }
    func hasToken() -> Bool { state.withLock { $0.token != nil } }
    func save(_ token: String) throws {
        try state.withLock { s in
            if s.refuses { throw NoTokenStore.Unavailable() }
            s.token = token
        }
    }
    func remove() throws { state.withLock { $0.token = nil } }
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
