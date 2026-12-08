import Foundation
import GitHubSupport
import NotchCore

/// Sends one HTTP request. A protocol so the requests sent with a token are tested without the network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// The app's transport: an ephemeral session with no cache, so nothing GitHub answers (titles among it) is written to
/// disk, and a `304` reaches the feed as a `304` rather than as a cached `200`. It never follows a redirect: neither
/// endpoint should ever send one, and the `Authorization` header must not follow it elsewhere.
public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    /// Answers every redirect with no request, so the redirect itself is the response (not 200: a failure).
    final class RefusesRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration, delegate: RefusesRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// The same queries and feed as `GitHubCLIFetcher`, sent with a token over HTTPS to api.github.com, for when gh is not
/// installed. Answers are read by the same decoder.
struct GitHubAPIFetcher: PullRequestFetching {
    static let graphQLURL = URL(string: "https://api.github.com/graphql")!
    static let feedURL = URL(string: "https://api.github.com/\(PullRequestFeed.path)")!

    let token: String
    let transport: any HTTPTransport
    let logError: @Sendable (String) -> Void
    /// The token was pasted, not from Sign In: its scopes are read (`PullRequestSnapshot.pastedTokenScopes`).
    var isPasted = false

    func list(authored: Bool, toReview: Bool, mergedSince: Date) async -> Result<PullRequestSnapshot, FetchProblem> {
        let variables = PullRequestsCLI.listVariables(authored: authored, toReview: toReview, mergedSince: mergedSince)
        var values: [String: Any] = [:]
        for (name, value) in variables.strings { values[name] = value }
        for (name, value) in variables.booleans { values[name] = value }
        var scopes: [String]?
        return await graphQL(PullRequestsCLI.listQuery, variables: values) { scopes = $0 }.flatMap { json in
            do throws(PullRequestDecoder.Failure) {
                var snapshot = try PullRequestDecoder.snapshot(json)
                if isPasted { snapshot.pastedTokenScopes = scopes ?? [] }
                return .success(snapshot)
            } catch {
                return .failure(.unreadable)
            }
        }
    }

    func lookUp(_ ids: [String]) async -> Result<[LeftPullRequest], FetchProblem> {
        guard !ids.isEmpty, ids.allSatisfy(PullRequestsCLI.isNodeID) else { return .failure(.failed) }
        return await graphQL(PullRequestsCLI.lookupQuery, variables: ["ids": ids]).flatMap { json in
            do throws(PullRequestDecoder.Failure) { return .success(try PullRequestDecoder.leftPullRequests(json)) } catch {
                return .failure(.unreadable)
            }
        }
    }

    /// The feed with `If-None-Match`. A token that may not read notifications (a fine-grained one, as GitHub
    /// documents it) gets a `403` or `404`, which is `.unavailable`: the cadence carries on.
    func notifications(etag: String?) async -> FeedAnswer {
        var request = Self.request(Self.feedURL, token: token)
        request.httpMethod = "GET"
        if let etag, PullRequestFeed.isETag(etag) { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let (_, response) = try? await transport.send(request) else { return .unavailable }
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return PullRequestFeed.answer(.init(status: response.statusCode, headers: headers))
    }

    /// A request to api.github.com with the token. The address is always one of this type's constants.
    static func request(_ url: URL, token: String) -> URLRequest {
        precondition(url.scheme == "https" && url.host() == "api.github.com", "the token goes to api.github.com only")
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Niche", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// - Parameter scopes: the token's OAuth scopes, from `X-OAuth-Scopes`, which GitHub sends for a classic token or
    ///   an OAuth app's and not for a fine-grained one; called only when the header is there.
    private func graphQL(
        _ query: String, variables: [String: Any], scopes: (([String]) -> Void)? = nil
    ) async -> Result<Data, FetchProblem> {
        var request = Self.request(Self.graphQLURL, token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables], options: [.sortedKeys])
        else { return .failure(.failed) }
        request.httpBody = body
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) } catch let error as URLError where error.code == .timedOut {
            return .failure(.timedOut)
        } catch {
            return .failure(.failed)
        }
        if response.statusCode == 401 { return .failure(.signedOut) }
        if let header = response.value(forHTTPHeaderField: "X-OAuth-Scopes") {
            scopes?(header.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        }
        if let message = PullRequestDecoder.firstError(data) { logError(message) }
        guard response.statusCode == 200 else { return .failure(.failed) }
        return PullRequestsCLI.hasData(data) ? .success(data) : .failure(.unreadable)
    }
}

/// Which way the module reaches GitHub, asked afresh every time so installing gh, signing in or adding a token is
/// noticed. In this order:
/// 1. the GitHub CLI, when it is installed, whatever else there is;
/// 2. the token from "Sign In with GitHub" (the device flow);
/// 3. a token pasted in Settings;
/// 4. else nothing (`.ghMissing`).
/// A token is read only when gh is not found, and once a run (`CachedTokenStore`).
struct PullRequestsSource: PullRequestFetching {
    let cli: GitHubCLIFetcher
    let tokens: any GitHubTokenStoring
    let transport: any HTTPTransport

    private var api: GitHubAPIFetcher? {
        if let token = tokens.token(.signedIn) { return GitHubAPIFetcher(token: token, transport: transport, logError: cli.logError) }
        return tokens.token(.pasted).map { GitHubAPIFetcher(token: $0, transport: transport, logError: cli.logError, isPasted: true) }
    }

    private var ghInstalled: Bool { GitHubCLI.locate(isExecutable: cli.isExecutable) != nil }

    func list(authored: Bool, toReview: Bool, mergedSince: Date) async -> Result<PullRequestSnapshot, FetchProblem> {
        if ghInstalled { return await cli.list(authored: authored, toReview: toReview, mergedSince: mergedSince) }
        guard let api else { return .failure(.ghMissing) }
        return await api.list(authored: authored, toReview: toReview, mergedSince: mergedSince)
    }

    func lookUp(_ ids: [String]) async -> Result<[LeftPullRequest], FetchProblem> {
        if ghInstalled { return await cli.lookUp(ids) }
        guard let api else { return .failure(.ghMissing) }
        return await api.lookUp(ids)
    }

    func notifications(etag: String?) async -> FeedAnswer {
        if ghInstalled { return await cli.notifications(etag: etag) }
        guard let api else { return .unavailable }
        return await api.notifications(etag: etag)
    }
}
