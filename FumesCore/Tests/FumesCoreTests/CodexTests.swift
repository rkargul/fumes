import XCTest
@testable import FumesCore

/// Codex is read through its own CLI, so these cover the wire format, the
/// JSON-RPC session, and the subprocess that carries it.
final class CodexTests: XCTestCase {

    private static let signedIn = #"{"id":2,"result":{"account":{"type":"chatgpt","email":null,"planType":"go","workspaceName":null},"requiresOpenaiAuth":true}}"#

    /// Captured from a live Go-plan account on 12 November 2026, account ID
    /// and credit IDs removed.
    private static let goRateLimits = #"""
    {"id":3,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","limitName":null,"normalModelSlug":null,"primary":{"usedPercent":0,"windowDurationMins":43200,"resetsAt":1797066831},"secondary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":null},"individualLimit":null,"spendControlReached":false,"planType":"go","rateLimitReachedType":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","limitName":null,"normalModelSlug":null,"primary":{"usedPercent":0,"windowDurationMins":43200,"resetsAt":1797066831},"secondary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":null},"individualLimit":null,"spendControlReached":false,"planType":"go","rateLimitReachedType":null}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"a","resetType":"codexRateLimits","status":"available","grantedAt":1793468634,"expiresAt":1796060634,"title":"Full reset (Monthly)","description":null},{"id":"b","resetType":"codexRateLimits","status":"available","grantedAt":1793561945,"expiresAt":1796153945,"title":"Full reset (Monthly)","description":null}]},"accountId":null,"rateLimitUpsell":null}}
    """#

    /// Shaped like a Plus plan: a five hour session, a weekly window, a model
    /// specific bucket, and purchased credits.
    private static let plusRateLimits = #"""
    {"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":1797000000},"secondary":{"usedPercent":17.5,"windowDurationMins":10080,"resetsAt":1797500000},"credits":{"hasCredits":true,"unlimited":false,"balance":"120.5"},"planType":"plus"},"rateLimitsByLimitId":{"codex_spark":{"limitId":"codex_spark","limitName":"Spark","primary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":null},"secondary":null},"codex":{"limitId":"codex","primary":{"usedPercent":42,"windowDurationMins":300,"resetsAt":1797000000},"secondary":{"usedPercent":17.5,"windowDurationMins":10080,"resetsAt":1797500000},"credits":{"hasCredits":true,"unlimited":false,"balance":"120.5"},"planType":"plus"},"stale":null},"rateLimitResetCredits":null}}
    """#

    private func interpret(_ lines: String...) throws -> ProviderUsage {
        try CodexAppServerClient.interpret(lines, now: Date())
    }

    private func assertThrows(
        _ expected: ProviderError, _ body: () throws -> Void, line: UInt = #line
    ) {
        XCTAssertThrowsError(try body(), line: line) { error in
            XCTAssertEqual(error as? ProviderError, expected, line: line)
        }
    }

    // MARK: - Mapping

    func testDecodesRealGoPlanResponse() throws {
        let usage = try interpret(Self.signedIn, Self.goRateLimits)

        XCTAssertEqual(usage.providerID, .codex)
        XCTAssertEqual(usage.planName, "ChatGPT Go")
        XCTAssertNil(usage.unavailableReason)

        let limit = try XCTUnwrap(usage.limits.first)
        XCTAssertEqual(usage.limits.count, 1)
        XCTAssertEqual(limit.id, "codex:primary")
        XCTAssertEqual(limit.name, "30-day window")
        XCTAssertEqual(limit.window, .monthly)
        XCTAssertEqual(limit.percentage, 0)
        XCTAssertEqual(limit.resetDate, Date(timeIntervalSince1970: 1_797_066_831))

        XCTAssertEqual(usage.details, [
            UsageDetail(
                id: "reset_credits", label: "Limit resets", value: "2 available",
                expiresAt: Date(timeIntervalSince1970: 1_796_060_634)
            )
        ], "No credits row for an account without credits, and the soonest expiry wins")
    }

    func testAbsurdResetTimesAreDroppedNotTrapped() throws {
        let hostile = #"{"id":3,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":1e30,"windowDurationMins":300,"resetsAt":1e30},"secondary":{"usedPercent":10,"windowDurationMins":10080,"resetsAt":-5}},"rateLimitResetCredits":{"availableCount":1,"credits":[{"status":"available","expiresAt":1e30}]}}}"#
        let usage = try interpret(Self.signedIn, hostile)

        XCTAssertEqual(usage.limits.map(\.id), ["codex:secondary"], "An absurd percentage is dropped")
        XCTAssertNil(usage.limits.first?.resetDate)
        XCTAssertNil(usage.details.first?.expiresAt)
    }

    func testMapsSessionWeeklyAndModelBuckets() throws {
        let usage = try interpret(Self.signedIn, Self.plusRateLimits)

        XCTAssertEqual(usage.planName, "ChatGPT Plus", "The rate limit read's plan wins over the account's")
        XCTAssertEqual(usage.limits.map(\.id), ["codex:primary", "codex:secondary", "codex_spark:primary"],
                       "Default bucket first, and a null bucket is skipped")
        XCTAssertEqual(usage.limits.map(\.name), ["5-hour session", "Weekly", "5-hour session (Spark)"])
        XCTAssertEqual(usage.limits.map(\.window), [.session, .weekly, .session])
        XCTAssertEqual(usage.shortWindowLimit?.id, "codex:primary")
        XCTAssertEqual(usage.longWindowLimit?.id, "codex:secondary")
        XCTAssertEqual(usage.details.map(\.id), ["credits"])
    }

    func testCreditsDetail() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(
            CodexUsageMapper.creditsDetail(.init(hasCredits: true, unlimited: false, balance: "1250.5"), locale: locale)?.value,
            "1,250.5 left"
        )
        XCTAssertEqual(
            CodexUsageMapper.creditsDetail(.init(hasCredits: true, unlimited: true, balance: nil))?.value,
            "Unlimited"
        )
        XCTAssertNil(CodexUsageMapper.creditsDetail(.init(hasCredits: false, unlimited: false, balance: "0")))
    }

    func testWindowLengthsAreReadNotGuessed() {
        XCTAssertEqual(CodexUsageMapper.cadence(minutes: 300), .session)
        XCTAssertEqual(CodexUsageMapper.cadence(minutes: 10080), .weekly)
        XCTAssertEqual(CodexUsageMapper.cadence(minutes: 43200), .monthly)
        XCTAssertNil(CodexUsageMapper.cadence(minutes: 2880))
        XCTAssertNil(CodexUsageMapper.cadence(minutes: nil))
        XCTAssertEqual(CodexUsageMapper.windowName(minutes: 2880), "2-day window")
        XCTAssertEqual(CodexUsageMapper.windowName(minutes: 90), "90-minute session")
    }

    func testNoWindowsIsReportedAsUnavailable() throws {
        let usage = try interpret(Self.signedIn, #"{"id":3,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#)
        XCTAssertTrue(usage.limits.isEmpty)
        XCTAssertNotNil(usage.unavailableReason)
    }

    // MARK: - Account states

    /// Captured from `codex app-server` with an empty CODEX_HOME. Replies come
    /// out of order, which is why lines are matched by id.
    func testSignedOutCodexSaysHowToSignIn() {
        assertThrows(.unsupportedAccount(reason: "Codex is not signed in. Run `codex login`, then retry.")) {
            _ = try interpret(
                #"{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":3}"#,
                #"{"id":2,"result":{"account":null,"requiresOpenaiAuth":true,"workspaceRouting":null}}"#
            )
        }
    }

    func testAPIKeySignInHasNoLimitsToReport() {
        XCTAssertThrowsError(try interpret(
            #"{"id":2,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}"#,
            #"{"id":3,"error":{"message":"no"}}"#
        )) { error in
            guard case .unsupportedAccount = error as? ProviderError else {
                return XCTFail("Expected unsupportedAccount, got \(error)")
            }
        }
    }

    func testRefusedRateLimitReadIsTransient() {
        assertThrows(.unavailable) {
            _ = try interpret(Self.signedIn, #"{"id":3,"error":{"code":-32603,"message":"backend down"}}"#)
        }
    }

    func testServerRequestWithACollidingIDIsNotTakenForTheReply() throws {
        let usage = try interpret(
            #"{"id":2,"method":"account/chatgptAuthTokens/refresh","params":{}}"#,
            Self.signedIn,
            Self.goRateLimits
        )
        XCTAssertFalse(usage.limits.isEmpty)
    }

    func testUnrecognizedReplyIsMalformed() {
        assertThrows(.malformedResponse) {
            _ = try interpret(Self.signedIn, #"{"id":3,"result":{"rateLimits":"surprise"}}"#)
        }
    }

    // MARK: - Session

    /// A stand-in for `codex app-server`: answers once it has read every request,
    /// then keeps reading forever, as the real server does while input is open.
    private func fakeServer(replies: [String]) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-codex-\(UUID().uuidString)")
        let echoes = replies.map { "printf '%s\\n' '\($0)'" }.joined(separator: "\n")
        let script = """
        #!/bin/sh
        [ "$1" = "app-server" ] || exit 64
        for _ in 1 2 3 4; do read -r _; done
        \(echoes)
        cat > /dev/null
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url.path
    }

    func testReadsUsageFromARunningServerWithoutWaitingForItToExit() async throws {
        let path = try fakeServer(replies: [
            #"{"method":"account/updated","params":{"authMode":"chatgpt"}}"#,
            Self.signedIn,
            Self.plusRateLimits.trimmingCharacters(in: .whitespacesAndNewlines)
        ])
        let client = CodexAppServerClient(timeout: 10, locateExecutable: { path })

        let started = Date()
        let usage = try await client.fetchUsage()

        XCTAssertEqual(usage.limits.count, 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "Must stop the server once answered")
    }

    func testSilentServerTimesOutAsUnavailable() async throws {
        let path = try fakeServer(replies: [])
        let client = CodexAppServerClient(timeout: 0.5, locateExecutable: { path })

        do {
            _ = try await client.fetchUsage()
            XCTFail("A server that never answers must not produce usage")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
    }

    func testMissingCodexSaysSo() async {
        let provider = CodexProvider(client: CodexAppServerClient(locateExecutable: { nil }))
        let status = await provider.authenticationStatus()
        XCTAssertEqual(status, .notAuthenticated)

        do {
            _ = try await provider.fetchUsage()
            XCTFail("Expected a failure")
        } catch {
            guard case .unsupportedAccount = error as? ProviderError else {
                return XCTFail("Expected unsupportedAccount, got \(error)")
            }
        }
    }

    // MARK: - Cache

    /// `details` arrived after usage was already being cached. An entry written
    /// before it must still load rather than empty the cache.
    func testUsageCachedBeforeDetailsStillDecodes() throws {
        let json = #"{"providerID":"claude","limits":[{"id":"session","percentage":10,"unit":"percentage"}],"fetchedAt":0}"#
        let usage = try JSONDecoder().decode(ProviderUsage.self, from: Data(json.utf8))
        XCTAssertEqual(usage.details, [])
        XCTAssertEqual(usage.limits.first?.percentage, 10)
    }
}
