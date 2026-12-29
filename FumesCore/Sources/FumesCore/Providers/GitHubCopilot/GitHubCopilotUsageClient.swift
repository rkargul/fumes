import Foundation

/// The only type that knows how Copilot quota is fetched over the wire.
///
/// If GitHub changes this endpoint, this file is the entire blast radius.
struct GitHubCopilotUsageClient: Sendable {
    static let endpoint = URL(string: "https://api.github.com/copilot_internal/user")!

    // Fumes does not present itself as an editor: no Editor-* headers, and the
    // User-Agent says Fumes. Some response fields may be withheld as a result.

    private let http: any HTTPClient

    init(http: any HTTPClient) {
        self.http = http
    }

    func fetchUsage(token: String, now: Date = Date()) async throws -> ProviderUsage {
        let request = HTTPRequest(
            url: Self.endpoint,
            headers: [
                "Authorization": "token \(token)",
                "Accept": "application/json",
                "User-Agent": ClientIdentity.userAgent
            ]
        )

        let response = try await http.send(request)

        // A Copilot-less account answers 404 here. That is an account state,
        // not a transport failure, so it gets its own message.
        if response.status == 404 {
            response.logFailure(for: .githubCopilot)
            throw ProviderError.unsupportedAccount(
                reason: "This GitHub account does not have a Copilot subscription."
            )
        }
        if let rateLimit = Self.rateLimit(in: response, now: now) {
            response.logFailure(for: .githubCopilot)
            throw rateLimit
        }
        try response.validate(for: .githubCopilot)

        guard let decoded = try? JSONDecoder().decode(CopilotUserResponse.self, from: response.body) else {
            Log.provider.error("Copilot response did not decode")
            throw ProviderError.malformedResponse
        }

        return CopilotUsageMapper.map(decoded, now: now)
    }

    /// GitHub reports a rate limit as 403 as well as 429, so a 403 carrying
    /// rate limit headers must not be mistaken for a refusal, which would pause
    /// Copilot until the user noticed.
    ///
    /// `Retry-After` wins when present. Otherwise `X-RateLimit-Reset`, an epoch
    /// in seconds, says when the window reopens. Returns nil for anything that
    /// is not a rate limit, leaving it to `validate`.
    static func rateLimit(in response: HTTPResponse, now: Date) -> ProviderError? {
        guard response.status == 403 || response.status == 429 else { return nil }

        let retryAfterHeader = response.header("Retry-After")
        let exhausted = response.header("X-RateLimit-Remaining")?
            .trimmingCharacters(in: .whitespaces) == "0"
        guard response.status == 429 || retryAfterHeader != nil || exhausted else { return nil }

        if let retryAfter = retryAfterHeader.flatMap(HTTPResponse.delay(fromHeader:)) {
            return .rateLimited(retryAfter: retryAfter)
        }
        // An epoch, so it is the difference that gets clamped, after the value
        // itself is checked to be finite.
        if let reset = response.header("X-RateLimit-Reset")
            .flatMap({ TimeInterval($0.trimmingCharacters(in: .whitespaces)) }), reset.isFinite {
            let wait = reset - now.timeIntervalSince1970
            return .rateLimited(retryAfter: min(max(0, wait), HTTPResponse.maximumDelay))
        }
        return .rateLimited(retryAfter: nil)
    }
}
