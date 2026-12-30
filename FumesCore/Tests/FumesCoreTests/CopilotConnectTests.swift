import XCTest
@testable import FumesCore

/// Connecting Copilot, as both the first run window and Settings do it.
@MainActor
final class CopilotConnectTests: XCTestCase {

    private func makeManager(
        answers: [Result<HTTPResponse, Error>],
        keychain: MockKeychain = MockKeychain(),
        cliToken: String? = nil
    ) -> (manager: UsageManager, http: MockHTTPClient, coordinator: RefreshCoordinator, cleanup: () -> Void) {
        let name = "CopilotConnectTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let cacheURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        let http = MockHTTPClient(responses: answers)
        let coordinator = RefreshCoordinator()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { cliToken })
        let manager = UsageManager(
            registry: ProviderRegistry(providers: [GitHubCopilotProvider(authenticator: auth, http: http)]),
            cache: UsageCache(fileURL: cacheURL),
            coordinator: coordinator,
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: NotificationStateStore(defaults: defaults),
            keychain: keychain
        )
        manager.preferences.enabledProviders = []
        manager.preferences.notificationsEnabled = false
        return (manager, http, coordinator, {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: cacheURL)
        })
    }

    private static let accepted = HTTPResponse(status: 200, body: Data(Fixtures.copilotUser.utf8))

    private func connectError(_ manager: UsageManager, using method: GitHubConnectMethod) async -> Error? {
        do {
            try await manager.connectCopilot(using: method)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Cleaning up a refused token

    func testAnAcceptedTokenIsKept() async throws {
        let keychain = MockKeychain()
        let (manager, _, _, cleanup) = makeManager(
            answers: [.success(Self.accepted)], keychain: keychain, cliToken: "gho_good"
        )
        defer { cleanup() }

        try await manager.connectCopilot(using: .githubCLI)

        XCTAssertEqual(keychain.storedServices, [GitHubAuthenticator.keychainService])
        XCTAssertTrue(manager.preferences.enabledProviders.contains(.githubCopilot))
    }

    func testATokenGitHubRefusesIsRemoved() async {
        for method in [GitHubConnectMethod.githubCLI, .manualToken("gho_revoked")] {
            let keychain = MockKeychain()
            let (manager, _, _, cleanup) = makeManager(
                answers: [.success(HTTPResponse(status: 401))], keychain: keychain, cliToken: "gho_revoked"
            )
            defer { cleanup() }

            let error = await connectError(manager, using: method)

            XCTAssertEqual(error as? ProviderError, .unauthorized)
            XCTAssertEqual(keychain.storedServices, [])
        }
    }

    /// Neither says anything about the token.
    func testATokenIsKeptAfterANetworkErrorOrARateLimit() async {
        for answer in [
            Result<HTTPResponse, Error>.failure(ProviderError.networkUnavailable),
            .success(HTTPResponse(status: 429))
        ] {
            let keychain = MockKeychain()
            let (manager, _, _, cleanup) = makeManager(answers: [answer], keychain: keychain)
            defer { cleanup() }

            let error = await connectError(manager, using: .manualToken("gho_good"))

            XCTAssertNotNil(error)
            XCTAssertEqual(keychain.storedServices, [GitHubAuthenticator.keychainService])
        }
    }

    /// A blank token fails with `notAuthenticated`, which would count as a
    /// rejection had it come from GitHub.
    func testFailingToAcquireATokenKeepsTheOneAlreadyStored() async throws {
        let keychain = MockKeychain()
        let (manager, http, _, cleanup) = makeManager(answers: [.success(Self.accepted)], keychain: keychain)
        defer { cleanup() }
        try await manager.connectCopilot(using: .manualToken("gho_good"))

        let blank = await connectError(manager, using: .manualToken("  "))
        XCTAssertEqual(blank as? ProviderError, .notAuthenticated)
        let noCLI = await connectError(manager, using: .githubCLI)
        XCTAssertEqual(noCLI as? GitHubAuthError, .githubCLINotAvailable)

        XCTAssertEqual(keychain.storedServices, [GitHubAuthenticator.keychainService])
        XCTAssertEqual(http.callCount, 1)
    }

    func testFailingToRemoveARefusedTokenStillReportsTheRefusal() async {
        let keychain = MockKeychain()
        keychain.deleteError = .keychainAccessDenied
        let (manager, _, _, cleanup) = makeManager(
            answers: [.success(HTTPResponse(status: 401))], keychain: keychain
        )
        defer { cleanup() }

        let error = await connectError(manager, using: .manualToken("gho_revoked"))

        XCTAssertEqual(error as? ProviderError, .unauthorized)
        XCTAssertEqual(keychain.deletes.count, 1)
    }

    func testOnlyARefusalOfTheCredentialCountsAsOne() {
        let rejections: [ProviderError] = [
            .unauthorized, .notAuthenticated, .authenticationExpired,
            .rejected(.githubCopilot), .unsupportedAccount(reason: "No Copilot")
        ]
        let others: [ProviderError] = [
            .keychainAccessDenied, .keychainAuthorizationRequired, .rateLimited(retryAfter: nil),
            .rateLimitedUntil(Date()), .incompatible(reason: "Too old"), .malformedResponse,
            .claudeSetupRequired, .claudeStatusLineReplaced,
            .unavailable, .networkUnavailable, .canceled, .unknown
        ]
        for error in rejections { XCTAssertTrue(error.isCredentialRejection, "\(error)") }
        for error in others { XCTAssertFalse(error.isCredentialRejection, "\(error)") }
    }

    // MARK: - A rate limit belongs to the token it was imposed on

    private static let rateLimited = HTTPResponse(status: 429, headers: ["Retry-After": "600"])

    /// Connects `gho_old`, then has GitHub rate limit it.
    private func rateLimitOldToken(_ manager: UsageManager) async throws {
        try await manager.connectCopilot(using: .manualToken("gho_old"))
        await manager.refresh(.githubCopilot, trigger: .manual)
        XCTAssertEqual(manager.states[.githubCopilot]?.error, .rateLimited(retryAfter: 600))
    }

    func testADifferentTokenDoesNotWaitOutThePreviousOnesRateLimit() async throws {
        for disconnectsFirst in [false, true] {
            let (manager, http, coordinator, cleanup) = makeManager(
                answers: [.success(Self.accepted), .success(Self.rateLimited), .success(Self.accepted)]
            )
            defer { cleanup() }
            try await rateLimitOldToken(manager)
            if disconnectsFirst { try await manager.disconnect(.githubCopilot) }

            let error = await connectError(manager, using: .manualToken("gho_new"))

            XCTAssertNil(error)
            XCTAssertEqual(http.callCount, 3)
            XCTAssertEqual(http.header("Authorization", atIndex: 2), "token gho_new")
            let deadline = await coordinator.backoffDeadline(for: .githubCopilot)
            XCTAssertNil(deadline)
        }
    }

    func testConnectingTheSameTokenAgainStillWaitsOutItsRateLimit() async throws {
        for disconnectsFirst in [false, true] {
            let (manager, http, coordinator, cleanup) = makeManager(
                answers: [.success(Self.accepted), .success(Self.rateLimited), .success(Self.accepted)]
            )
            defer { cleanup() }
            try await rateLimitOldToken(manager)
            let recorded = await coordinator.backoffDeadline(for: .githubCopilot)
            let deadline = try XCTUnwrap(recorded)
            if disconnectsFirst { try await manager.disconnect(.githubCopilot) }

            let error = await connectError(manager, using: .manualToken("gho_old"))

            XCTAssertEqual(error as? ProviderError, .rateLimitedUntil(deadline))
            XCTAssertEqual(http.callCount, 2, "Connecting must not be a way around the limit")
            let after = await coordinator.backoffDeadline(for: .githubCopilot)
            XCTAssertEqual(after, deadline)
        }
    }

    func testARateLimitOnConnectingIsWaitedOut() async throws {
        let (manager, http, coordinator, cleanup) = makeManager(
            answers: [.success(Self.rateLimited), .success(Self.accepted)]
        )
        defer { cleanup() }

        let first = await connectError(manager, using: .manualToken("gho_same"))
        XCTAssertEqual(first as? ProviderError, .rateLimited(retryAfter: 600))
        let recorded = await coordinator.backoffDeadline(for: .githubCopilot)
        let deadline = try XCTUnwrap(recorded)

        let second = await connectError(manager, using: .manualToken("gho_same"))
        XCTAssertEqual(second as? ProviderError, .rateLimitedUntil(deadline))
        XCTAssertEqual(http.callCount, 1, "Pressing Connect again must not send another request")
    }
}
