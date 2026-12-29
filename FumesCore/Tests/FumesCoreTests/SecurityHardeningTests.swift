import XCTest
@testable import FumesCore

/// A Keychain whose reads wait until the test lets them finish, so another call
/// can land while a read is suspended.
private final class GatedKeychain: KeychainAccessing, @unchecked Sendable {
    let inner = MockKeychain()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?
    private var gateArmed = false

    func armGate() { lock.withLock { gateArmed = true } }

    /// Returns once a read is suspended at the gate.
    func waitForRead() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if continuation != nil { lock.unlock(); c.resume() } else { arrived = c; lock.unlock() }
        }
    }

    func release() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        c?.resume()
    }

    func read(service: String, account: String?, allowingPrompt: Bool) async throws -> Data? {
        // The value is read first, as a real read that began before a disconnect
        // would have it, then the read is held up.
        let value = try await inner.read(service: service, account: account, allowingPrompt: allowingPrompt)
        let armed = lock.withLock { () -> Bool in defer { gateArmed = false }; return gateArmed }
        if armed {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    continuation = c
                    defer { arrived = nil }
                    return arrived
                }
                waiting?.resume()
            }
        }
        return value
    }

    func write(_ data: Data, service: String, account: String) async throws {
        try await inner.write(data, service: service, account: account)
    }

    func delete(service: String, account: String?, allowingPrompt: Bool) async throws {
        try await inner.delete(service: service, account: account, allowingPrompt: allowingPrompt)
    }

    func services(matchingPrefix prefix: String) async -> [String] {
        inner.services(matchingPrefix: prefix)
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ new: Value) { lock.withLock { value = new } }
    func get() -> Value { lock.withLock { value } }
}

final class GitHubCredentialHardeningTests: XCTestCase {

    func testADisconnectDuringAReadIsNotUndoneByIt() async throws {
        let keychain = GatedKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.store(token: "gho_test", source: .manualToken)
        await auth.invalidateCache()

        keychain.armGate()
        let read = Task { try await auth.credential() }
        await keychain.waitForRead()

        await auth.disconnect()
        keychain.release()
        _ = try await read.value

        let after = try await auth.credential()
        XCTAssertNil(after, "The deleted token was cached by a read that began before the disconnect")
    }

    /// Connecting another account while a background read of the old token is
    /// still suspended.
    func testANewTokenIsNotReplacedByAReadThatBeganBeforeIt() async throws {
        let keychain = GatedKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.store(token: "gho_old", source: .manualToken)
        await auth.invalidateCache()

        keychain.armGate()
        let read = Task { try await auth.credential() }
        await keychain.waitForRead()

        try await auth.useManualToken("gho_new")
        keychain.release()
        _ = try await read.value

        let after = try await auth.credential()
        XCTAssertEqual(after?.token, "gho_new", "The old token was cached over the new one")
    }

    func testReadsNeverPromptUnlessAsked() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.store(token: "gho_test", source: .manualToken)
        await auth.invalidateCache()

        _ = await auth.status()
        XCTAssertEqual(keychain.lastAllowedPrompt, false)

        await auth.invalidateCache()
        _ = try await auth.credential(allowingPrompt: true)
        XCTAssertEqual(keychain.lastAllowedPrompt, true)
    }

    func testAuthorizationRequiredPropagatesFromFetchAndCountsAsConnected() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        keychain.readError = .keychainAuthorizationRequired

        let provider = GitHubCopilotProvider(authenticator: auth, http: MockHTTPClient(responses: []))
        do {
            _ = try await provider.fetchUsage()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .keychainAuthorizationRequired)
        }
        let status = await auth.status()
        XCTAssertEqual(status, .authenticated)

        keychain.readError = .keychainAccessDenied
        let denied = await auth.status()
        XCTAssertEqual(denied, .authenticated, "A reconnect must not overwrite an item we cannot read")
    }

    func testUnusableTokensAreRejected() async {
        let auth = GitHubAuthenticator(keychain: MockKeychain(), cliTokenReader: { "gho_ok\r\nX: y" })
        for token in ["", "with space", "tab\there", "line\nbreak", "caf\u{e9}", String(repeating: "a", count: 4097)] {
            do {
                try await auth.useManualToken(token)
                XCTFail("Accepted \(token.debugDescription.prefix(20))")
            } catch {
                XCTAssertEqual(error as? ProviderError, .notAuthenticated)
            }
        }
        do {
            try await auth.importFromGitHubCLI()
            XCTFail("Accepted a CLI token with a line break")
        } catch {
            XCTAssertEqual(error as? ProviderError, .notAuthenticated)
        }
    }

    func testGitHubCLIEnvironmentDropsTokenOverrides() {
        let env = GitHubCLIToken.environment(from: [
            "GH_TOKEN": "a", "GITHUB_TOKEN": "b", "GH_HOST": "c", "GH_ENTERPRISE_TOKEN": "d",
            "GITHUB_ENTERPRISE_TOKEN": "e", "PATH": "/usr/bin", "HOME": "/h"
        ])
        XCTAssertEqual(env, ["PATH": "/usr/bin", "HOME": "/h"])
    }
}

final class NetworkHardeningTests: XCTestCase {

    func testRetryAfterIsFiniteAndBounded() {
        XCTAssertEqual(HTTPResponse.delay(fromHeader: "120"), 120)
        XCTAssertEqual(HTTPResponse.delay(fromHeader: " 5 "), 5)
        XCTAssertNil(HTTPResponse.delay(fromHeader: "inf"))
        XCTAssertNil(HTTPResponse.delay(fromHeader: "nan"))
        XCTAssertEqual(HTTPResponse.delay(fromHeader: "1e308"), 86_400)
        XCTAssertEqual(HTTPResponse.delay(fromHeader: "-30"), 0)
    }

    func testCopilotRateLimitHeadersAreBounded() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func limit(_ headers: [String: String]) -> ProviderError? {
            GitHubCopilotUsageClient.rateLimit(in: HTTPResponse(status: 429, headers: headers), now: now)
        }
        XCTAssertEqual(limit(["Retry-After": "1e308"]), .rateLimited(retryAfter: 86_400))
        XCTAssertEqual(limit(["Retry-After": "inf"]), .rateLimited(retryAfter: nil))
        XCTAssertEqual(limit(["X-RateLimit-Reset": "1800000090"]), .rateLimited(retryAfter: 90))
        XCTAssertEqual(limit(["X-RateLimit-Reset": "1e308"]), .rateLimited(retryAfter: 86_400))
        XCTAssertEqual(limit(["X-RateLimit-Reset": "inf"]), .rateLimited(retryAfter: nil))
    }

    func testARedirectIsAnIncompatibleEndpoint() {
        XCTAssertThrowsError(try HTTPResponse(status: 302).validate(for: .claude)) { error in
            guard case .incompatible = error as? ProviderError else {
                return XCTFail("Got \(error)")
            }
        }
    }

    func testRedirectsAreRefused() {
        let url = URL(string: "https://example.com")!
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let followed = LockedBox<URLRequest?>(URLRequest(url: url))
        RefusingRedirects().urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)
        ) { followed.set($0) }
        XCTAssertNil(followed.get())
        session.invalidateAndCancel()
    }

    func testRedactionShowsOnlyKnownPrefixes() {
        XCTAssertEqual(Log.redact("gho_abcdefgh"), "<gho_… 12 chars>")
        XCTAssertEqual(Log.redact("github_pat_11ABC"), "<github_pat_… 16 chars>")
        XCTAssertEqual(Log.redact("sk-ant-oat01-xyz"), "<sk-ant-… 16 chars>")
        XCTAssertEqual(Log.redact("hunter2hunter2"), "<redacted 14 chars>")
        XCTAssertEqual(Log.redact("abcdefghijkl"), "<redacted 12 chars>")
    }

    func testRedactedURLsDropCredentials() {
        let url = URL(string: "https://user:pass@example.com/path?token=abc#frag")!
        let redacted = Log.redact(url)
        XCTAssertFalse(redacted.contains("user"))
        XCTAssertFalse(redacted.contains("pass"))
        XCTAssertFalse(redacted.contains("abc"))
        XCTAssertTrue(redacted.contains("example.com/path"))
    }
}
