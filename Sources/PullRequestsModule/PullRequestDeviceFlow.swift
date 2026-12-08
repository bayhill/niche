import Foundation

/// "Sign In with GitHub" through GitHub's OAuth device flow: Niche asks for a code, you enter it on github.com, and
/// Niche polls until GitHub hands over a token. The requests and the reading of their answers. Pure.
///
/// The OAuth app is registered under bayhill with its device flow on (`PullRequestsAuth.oauthClientID`). The shapes
/// follow GitHub's documentation of the device flow.
public enum PullRequestDeviceFlow {
    static let codeURL = URL(string: "https://github.com/login/device/code")!
    static let tokenURL = URL(string: "https://github.com/login/oauth/access_token")!
    static let grantType = "urn:ietf:params:oauth:grant-type:device_code"
    /// `repo` reads private repositories, which GitHub offers no read-only scope for; `read:org` sees team review
    /// requests. Niche only reads.
    static let scope = "repo read:org"
    /// What `slow_down` adds to the wait, as GitHub asks.
    static let slowDownStep: Duration = .seconds(5)

    /// A code to enter on GitHub, and how to wait for the token.
    public struct Code: Sendable, Equatable {
        public var deviceCode: String
        /// What you type on GitHub, "WDJB-MJHT".
        public var userCode: String
        /// Where you type it; only ever a `https://github.com/` address.
        public var verificationURL: URL
        public var expiresAt: Date
        public var interval: Duration
    }

    /// One poll's answer.
    public enum Poll: Sendable, Equatable {
        /// `authorization_pending`: not entered yet.
        case pending
        /// `slow_down`: asked too often; wait longer.
        case slowDown
        /// `expired_token`: the code ran out.
        case expired
        /// `access_denied`: you cancelled on GitHub.
        case denied
        case token(String)
        /// Anything else: an error GitHub named, or an answer that could not be read.
        case failed
    }

    /// Why a sign-in ended without a token.
    public enum Failure: Sendable, Equatable {
        case noCode, expired, denied, refused

        /// The line Settings shows.
        public var message: String {
            switch self {
            case .noCode: "GitHub did not give a code. Check the connection and sign in again."
            case .expired: "The code expired before it was entered. Sign in again for a new one."
            case .denied: "Sign-in was cancelled on GitHub."
            case .refused: "GitHub did not sign you in."
            }
        }
    }

    /// The polling, from one answer to the next: how long to wait, or how it ended. A value, tested without a clock.
    public struct Polling: Sendable, Equatable {
        public enum Next: Sendable, Equatable {
            case wait(Duration)
            case signedIn(token: String)
            case failed(Failure)
        }

        public private(set) var interval: Duration
        public let expiresAt: Date

        public init(_ code: Code) { interval = code.interval; expiresAt = code.expiresAt }

        /// What follows a poll's answer at `now`. A code past its expiry ends it whatever GitHub said; `slow_down`
        /// adds five seconds to every wait after it.
        public mutating func next(after poll: Poll, at now: Date) -> Next {
            if case .token(let token) = poll { return .signedIn(token: token) }
            if now >= expiresAt { return .failed(.expired) }
            switch poll {
            case .pending: return .wait(interval)
            case .slowDown:
                interval += slowDownStep
                return .wait(interval)
            case .expired: return .failed(.expired)
            case .denied: return .failed(.denied)
            case .failed, .token: return .failed(.refused)
            }
        }
    }

    /// `POST https://github.com/login/device/code` with the client id and the scope.
    static func codeRequest(clientID: String) -> URLRequest {
        form(codeURL, ["client_id": clientID, "scope": scope])
    }

    /// `POST https://github.com/login/oauth/access_token` with the client id, the device code and the grant type.
    static func tokenRequest(clientID: String, deviceCode: String) -> URLRequest {
        form(tokenURL, ["client_id": clientID, "device_code": deviceCode, "grant_type": grantType])
    }

    /// The code from GitHub's answer, `nil` when it is not one or sends you anywhere but github.com.
    static func code(_ json: Data, now: Date) -> Code? {
        guard let answer = try? JSONDecoder().decode(CodeAnswer.self, from: json),
              let deviceCode = answer.device_code, !deviceCode.isEmpty,
              let userCode = answer.user_code, !userCode.isEmpty,
              let url = answer.verification_uri.flatMap(PullRequestDecoder.webURL),
              let expiresIn = answer.expires_in, expiresIn > 0
        else { return nil }
        return Code(
            deviceCode: deviceCode, userCode: userCode, verificationURL: url,
            expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)), interval: .seconds(max(1, answer.interval ?? 5))
        )
    }

    /// One poll's answer. GitHub sends its errors in a `200` as `error`, so the status is not read.
    static func poll(_ json: Data) -> Poll {
        guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: json) else { return .failed }
        if let token = answer.access_token, PullRequestsAuth.cleaned(token) == token { return .token(token) }
        switch answer.error {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown
        case "expired_token": return .expired
        case "access_denied": return .denied
        default: return .failed
        }
    }

    private static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Niche", forHTTPHeaderField: "User-Agent")
        // A space as `%20`, and `+`, `&` and `=` escaped, whatever a value holds.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(
            fields.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
                .joined(separator: "&").utf8
        )
        return request
    }

    private struct CodeAnswer: Decodable {
        var device_code: String?
        var user_code: String?
        var verification_uri: String?
        var expires_in: Int?
        var interval: Int?
    }

    private struct TokenAnswer: Decodable {
        var access_token: String?
        var error: String?
    }
}
