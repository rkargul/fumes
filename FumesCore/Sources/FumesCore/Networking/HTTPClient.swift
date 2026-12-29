import Foundation

public struct HTTPRequest: Sendable {
    public var url: URL
    public var method: String
    public var headers: [String: String]
    public var body: Data?

    public init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// Seam for testing. Every provider talks to this rather than URLSession, so
/// the test suite never needs a network or real credentials.
public protocol HTTPClient: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Refuses every redirect, so a request carrying a credential can only ever
/// reach the host it was addressed to. Neither usage endpoint redirects, so a
/// 3xx is a surprise, and it surfaces as a response instead.
final class RefusingRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession
    private let redirects = RefusingRedirects()

    /// The most of a response body that is accepted. Real answers are a few
    /// kilobytes.
    static let maximumBodyBytes = 1 << 20

    public init(timeout: TimeInterval = 20) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        // The default is seven days, so a server that keeps trickling bytes
        // would never trip the per request timeout.
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        // Usage figures are volatile; a cached response would show stale
        // numbers while claiming to be a fresh update.
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: configuration)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (data, response) = try await session.data(for: urlRequest, delegate: redirects)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.malformedResponse
            }
            guard response.expectedContentLength <= Int64(Self.maximumBodyBytes),
                  data.count <= Self.maximumBodyBytes else {
                Log.network.error("Response for \(Log.redact(request.url), privacy: .public) was larger than expected")
                throw ProviderError.malformedResponse
            }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    headers[key] = value
                }
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as ProviderError {
            throw error
        } catch let error as URLError {
            Log.network.error("Request failed for \(Log.redact(request.url), privacy: .public): \(error.code.rawValue, privacy: .public)")
            throw Self.mapURLError(error)
        } catch {
            Log.network.error("Request failed for \(Log.redact(request.url), privacy: .public)")
            throw ProviderError.unknown
        }
    }

    /// DNS and connect failures count as the network being down, not the
    /// provider. They are what a Mac sees for the first seconds after waking,
    /// before Wi-Fi has rejoined, and as `.unavailable` they put a provider into a
    /// six minute backoff that the network coming back could not clear. Nothing
    /// reached the provider, so there is nothing to back off from.
    ///
    /// A timeout or a bad response did reach somebody, so those stay
    /// `.unavailable` and keep their backoff.
    static func mapURLError(_ error: URLError) -> ProviderError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            .networkUnavailable
        case .cancelled:
            .canceled
        case .timedOut, .resourceUnavailable, .badServerResponse:
            .unavailable
        default:
            .unknown
        }
    }
}

public extension HTTPResponse {
    /// Shared status handling so each provider does not reinvent it.
    /// Providers still map their own special cases before calling this.
    ///
    /// - Parameter provider: who is answering, so a refusal or a missing
    ///   endpoint can name them. Optional only for callers with no provider.
    func validate(for provider: ProviderID? = nil) throws {
        guard !(200...299).contains(status) else { return }
        logFailure(for: provider)

        switch status {
        case 401:
            throw ProviderError.unauthorized
        case 403:
            // Not `unauthorized`. A refused client is not a stale token, and
            // reconnecting would not help; see `ProviderError.rejected`.
            throw ProviderError.rejected(provider)
        case 300...399:
            // Redirects are refused, and a credential must not follow one.
            throw ProviderError.incompatible(
                reason: "\(provider?.vendorName ?? "The provider")'s usage endpoint moved. Fumes may need an update."
            )
        case 404:
            // Every provider that can legitimately answer 404 for an account
            // state maps it before calling this, so reaching here means the
            // endpoint itself has moved or changed shape.
            throw ProviderError.incompatible(
                reason: "\(provider?.vendorName ?? "The provider")'s usage endpoint did not answer as expected. Fumes may need an update."
            )
        case 429:
            let retryAfter = header("Retry-After").flatMap(Self.delay(fromHeader:))
            throw ProviderError.rateLimited(retryAfter: retryAfter)
        case 500...599:
            throw ProviderError.unavailable
        default:
            throw ProviderError.unknown
        }
    }

    /// The longest a server can ask this app to wait: a day.
    static let maximumDelay: TimeInterval = 86_400

    /// Seconds from a `Retry-After`-style header. A value that is not finite
    /// ("inf", "1e308") is ignored, and the rest is held to a day, because the
    /// result is later turned into dates and integers.
    static func delay(fromHeader value: String) -> TimeInterval? {
        guard let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)),
              seconds.isFinite else { return nil }
        return min(max(seconds, 0), maximumDelay)
    }

    /// The status code alone, publicly, so a breakage can be diagnosed from a
    /// sysdiagnose. Never the body or the headers, which can echo a credential
    /// or account details.
    func logFailure(for provider: ProviderID?) {
        Log.network.error(
            "\(provider?.rawValue ?? "request", privacy: .public) answered HTTP \(status, privacy: .public)"
        )
    }
}
