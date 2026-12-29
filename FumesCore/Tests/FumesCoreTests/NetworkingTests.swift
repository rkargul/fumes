import XCTest
@testable import FumesCore

final class HTTPStatusMappingTests: XCTestCase {

    private func error(for status: Int, headers: [String: String] = [:]) -> ProviderError? {
        do {
            try HTTPResponse(status: status, headers: headers).validate()
            return nil
        } catch {
            return error as? ProviderError
        }
    }

    func testSuccessStatusesPass() {
        for status in [200, 201, 204, 299] {
            XCTAssertNil(error(for: status))
        }
    }

    func testUnauthorizedStatus() {
        XCTAssertEqual(error(for: 401), .unauthorized)
    }

    /// 403 used to be `.unauthorized`, which told the user to reconnect and
    /// kept polling. A refused client is not a stale token.
    func testForbiddenIsARejectionNamingTheProvider() throws {
        XCTAssertEqual(error(for: 403), .rejected(nil))
        XCTAssertThrowsError(try HTTPResponse(status: 403).validate(for: .claude)) {
            XCTAssertEqual($0 as? ProviderError, .rejected(.claude))
        }
    }

    /// 404 used to claim the account had no usage data. Every provider that can
    /// mean that maps it first, so here it means the endpoint changed.
    func testNotFoundSaysTheEndpointChanged() throws {
        XCTAssertThrowsError(try HTTPResponse(status: 404).validate(for: .claude)) { error in
            guard case .incompatible(let reason) = error as? ProviderError else {
                return XCTFail("Expected incompatible, got \(error)")
            }
            XCTAssertEqual(
                reason,
                "Anthropic's usage endpoint did not answer as expected. Fumes may need an update."
            )
        }
    }

    func testUnmappedClientErrorsStayUnknown() {
        for status in [400, 405, 409, 418, 451] {
            XCTAssertEqual(error(for: status), .unknown)
        }
    }

    func testRateLimitCarriesRetryAfter() {
        XCTAssertEqual(error(for: 429, headers: ["Retry-After": "120"]), .rateLimited(retryAfter: 120))
        XCTAssertEqual(error(for: 429), .rateLimited(retryAfter: nil))
    }

    func testServerErrorsAreUnavailable() {
        for status in [500, 502, 503] {
            XCTAssertEqual(error(for: status), .unavailable)
        }
    }

    func testHeaderLookupIsCaseInsensitive() {
        let response = HTTPResponse(status: 200, headers: ["Retry-After": "5"])
        XCTAssertEqual(response.header("retry-after"), "5")
    }

    func testTransienceClassification() {
        XCTAssertTrue(ProviderError.networkUnavailable.isTransient)
        XCTAssertTrue(ProviderError.unavailable.isTransient)
        XCTAssertFalse(ProviderError.unauthorized.isTransient)
        XCTAssertFalse(ProviderError.rejected(.claude).isTransient)
        XCTAssertFalse(ProviderError.incompatible(reason: "x").isTransient)
        XCTAssertFalse(ProviderError.malformedResponse.isTransient)
    }

    // MARK: - Retry delays

    func testRateLimitUsesTheProviderSuppliedDelay() {
        XCTAssertEqual(
            ProviderError.rateLimited(retryAfter: 600).retryDelay(minimumInterval: 180),
            600
        )
    }

    /// A provider asking for less than its own floor does not get it.
    func testRateLimitNeverWaitsLessThanTheProviderFloor() {
        XCTAssertEqual(
            ProviderError.rateLimited(retryAfter: 5).retryDelay(minimumInterval: 180),
            180
        )
    }

    func testRateLimitWithoutAHeaderScalesWithTheProviderFloor() {
        XCTAssertEqual(
            ProviderError.rateLimited(retryAfter: nil).retryDelay(minimumInterval: 180),
            720
        )
        XCTAssertEqual(
            ProviderError.rateLimited(retryAfter: nil).retryDelay(minimumInterval: 60),
            240
        )
    }

    func testUnreachableProviderWaitsTwiceItsFloor() {
        XCTAssertEqual(ProviderError.unavailable.retryDelay(minimumInterval: 60), 120)
    }

    /// The network monitor already refreshes the moment connectivity returns, so
    /// a delay here would only get in its way.
    func testNetworkFailureHasNoRetryDelay() {
        XCTAssertNil(ProviderError.networkUnavailable.retryDelay(minimumInterval: 60))
    }

    func testPermanentFailuresHaveNoRetryDelay() {
        for error in [
            ProviderError.unauthorized, .notAuthenticated, .authenticationExpired,
            .keychainAccessDenied, .malformedResponse, .canceled,
            .unsupportedAccount(reason: "no"), .rejected(.claude), .incompatible(reason: "no"),
            .rateLimitedUntil(Date().addingTimeInterval(600))
        ] {
            XCTAssertNil(
                error.retryDelay(minimumInterval: 60),
                "\(error) is not fixed by waiting"
            )
        }
    }
}

final class ProviderClientTests: XCTestCase {

    // MARK: - Claude

    func testCopilotRequestIdentifiesAsFumes() async throws {
        let copilotHTTP = MockHTTPClient(json: Fixtures.copilotUser)
        _ = try await GitHubCopilotUsageClient(http: copilotHTTP).fetchUsage(token: "t")
        XCTAssertTrue(copilotHTTP.header("User-Agent")?.hasPrefix("Fumes/") ?? false)
    }

    // MARK: - Copilot

    func testCopilotClientDoesNotPresentAsAnEditor() async throws {
        let http = MockHTTPClient(json: Fixtures.copilotUser)
        let client = GitHubCopilotUsageClient(http: http)

        _ = try await client.fetchUsage(token: "gho_test")

        XCTAssertEqual(http.header("Authorization"), "token gho_test")
        XCTAssertEqual(http.header("Accept"), "application/json")
        XCTAssertNil(http.header("Editor-Version"))
        XCTAssertNil(http.header("Editor-Plugin-Version"))
        XCTAssertEqual(http.header("User-Agent"), ClientIdentity.userAgent)
    }

    func testCopilotNotFoundExplainsTheAccountHasNoSubscription() async {
        let http = MockHTTPClient(json: "{}", status: 404)
        let client = GitHubCopilotUsageClient(http: http)
        do {
            _ = try await client.fetchUsage(token: "t")
            XCTFail("Expected a failure")
        } catch {
            guard case .unsupportedAccount(let reason) = error as? ProviderError else {
                return XCTFail("Expected unsupportedAccount")
            }
            XCTAssertTrue(reason.contains("Copilot"))
        }
    }

    func testCopilotRevokedTokenIsUnauthorized() async {
        let http = MockHTTPClient(json: "{}", status: 401)
        let client = GitHubCopilotUsageClient(http: http)
        do {
            _ = try await client.fetchUsage(token: "t")
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unauthorized)
        }
    }

    func testCopilotNetworkFailurePropagates() async {
        let http = MockHTTPClient(error: ProviderError.networkUnavailable)
        let client = GitHubCopilotUsageClient(http: http)
        do {
            _ = try await client.fetchUsage(token: "t")
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? ProviderError, .networkUnavailable)
        }
    }
}

final class LogRedactionTests: XCTestCase {

    func testSecretsAreNeverEchoed() {
        let token = "gho_abcdefghijklmnopqrstuvwxyz0123456789"
        let redacted = Log.redact(token)
        XCTAssertFalse(redacted.contains("abcdefghij"))
        XCTAssertTrue(redacted.contains("\(token.count) chars"))
    }

    func testEmptyAndNilSecrets() {
        XCTAssertEqual(Log.redact(nil as String?), "<none>")
        XCTAssertEqual(Log.redact(""), "<none>")
    }

    func testURLQueryIsStrippedBecauseItCanCarryTokens() {
        let url = URL(string: "https://example.com/path?access_token=secret123&x=1")!
        let redacted = Log.redact(url)
        XCTAssertFalse(redacted.contains("secret123"))
        XCTAssertTrue(redacted.contains("example.com/path"))
    }
}
