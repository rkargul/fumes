import XCTest
@testable import FumesCore

final class GitHubAuthenticationTests: XCTestCase {

    func testStoresAndReadsBackACredential() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(
            keychain: keychain, cliTokenReader: { nil }
        )

        try await auth.store(token: "gho_test", source: .manualToken)
        let status = await auth.status()
        XCTAssertEqual(status, .authenticated)

        let credential = try await auth.credential()
        XCTAssertEqual(credential?.token, "gho_test")
        XCTAssertEqual(credential?.source, .manualToken)
    }

    func testNotAuthenticatedWithoutAStoredToken() async {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { nil }
        )
        let status = await auth.status()
        XCTAssertEqual(status, .notAuthenticated)
    }

    func testDisconnectRemovesOurOwnToken() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(
            keychain: keychain, cliTokenReader: { nil }
        )
        try await auth.store(token: "gho_test", source: .manualToken)
        await auth.disconnect()

        let status = await auth.status()
        XCTAssertEqual(status, .notAuthenticated)
        XCTAssertFalse(keychain.storedServices.contains(GitHubAuthenticator.keychainService))
    }

    /// macOS asks before deleting an item whose access list no longer knows this
    /// build, and the user can say no. The token is then still there.
    func testDisconnectingReportsATokenThatCouldNotBeDeleted() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.store(token: "gho_test", source: .manualToken)
        keychain.deleteError = .keychainAccessDenied

        let provider = GitHubCopilotProvider(authenticator: auth, http: MockHTTPClient(responses: []))
        do {
            try await provider.disconnectThrowing()
            XCTFail("Reported as disconnected with the token still in the Keychain")
        } catch {
            XCTAssertEqual(error as? ProviderError, .keychainAccessDenied)
        }
        XCTAssertTrue(keychain.storedServices.contains(GitHubAuthenticator.keychainService))
    }

    func testImportsFromGitHubCLI() async throws {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { "gho_from_cli" }
        )
        try await auth.importFromGitHubCLI()
        let credential = try await auth.credential()
        XCTAssertEqual(credential?.token, "gho_from_cli")
        XCTAssertEqual(credential?.source, .githubCLI)
    }

    func testImportFailsWhenTheCLIHasNoToken() async {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { nil }
        )
        do {
            try await auth.importFromGitHubCLI()
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? GitHubAuthError, .githubCLINotAvailable)
        }
    }

    func testBlankManualTokenIsRejected() async {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { nil }
        )
        do {
            try await auth.useManualToken("   ")
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? ProviderError, .notAuthenticated)
        }
    }

    // MARK: - Credential provenance

    /// `GitHubCredentialSource` has display strings, but nothing could read them:
    /// `StoredCredential` is internal, so the app target had no way to say how
    /// you were signed in.
    func testCredentialSourceReportsHowTheTokenWasObtained() async throws {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { "gho_from_cli" }
        )

        try await auth.importFromGitHubCLI()
        var source = await auth.credentialSource()
        XCTAssertEqual(source, .githubCLI)
        XCTAssertEqual(source?.displayName, "Imported from GitHub CLI")

        try await auth.useManualToken("gho_pasted")
        source = await auth.credentialSource()
        XCTAssertEqual(source, .manualToken)
        XCTAssertEqual(source?.displayName, "Personal access token")
    }

    func testCredentialSourceIsNilWithoutAStoredToken() async {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { nil }
        )
        let source = await auth.credentialSource()
        XCTAssertNil(source)
    }

    func testCredentialSourceIsNilAfterDisconnecting() async throws {
        let auth = GitHubAuthenticator(
            keychain: MockKeychain(), cliTokenReader: { nil }
        )
        try await auth.useManualToken("gho_pasted")
        await auth.disconnect()

        let source = await auth.credentialSource()
        XCTAssertNil(source)
    }

    /// Reading the source must never raise a Keychain dialog: it runs when the
    /// Providers tab appears.
    func testCredentialSourceNeverAllowsAKeychainPrompt() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.useManualToken("gho_pasted")
        await auth.invalidateCache()

        _ = await auth.credentialSource()
        XCTAssertEqual(keychain.lastAllowedPrompt, false)
    }

    /// A refused read leaves nothing to show rather than throwing at the UI.
    func testCredentialSourceIsNilWhenTheKeychainNeedsAuthorization() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(keychain: keychain, cliTokenReader: { nil })
        try await auth.useManualToken("gho_pasted")
        await auth.invalidateCache()
        keychain.readError = .keychainAuthorizationRequired

        let source = await auth.credentialSource()
        XCTAssertNil(source)
    }

    // MARK: - Cleaning up a token that does not work

    /// Both connect paths store the token before anything validates it, so a bad
    /// token would otherwise sit in the Keychain forever: `UsageManager.connect`
    /// leaves `enabledProviders` untouched on failure, so the user reads "not
    /// connected" while a known-bad credential is still stored.
    func testAKnownBadTokenCanBeClearedAfterValidationFails() async throws {
        let keychain = MockKeychain()
        let auth = GitHubAuthenticator(
            keychain: keychain, cliTokenReader: { "gho_revoked" }
        )
        let provider = GitHubCopilotProvider(
            authenticator: auth,
            http: MockHTTPClient(responses: [.success(HTTPResponse(status: 401))])
        )

        try await auth.importFromGitHubCLI()
        XCTAssertTrue(
            keychain.storedServices.contains(GitHubAuthenticator.keychainService),
            "The token is stored before it is validated, which is what makes cleanup necessary"
        )

        do {
            try await provider.authenticate()
            XCTFail("Expected the stored token to be rejected")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unauthorized)
        }

        // What `UsageManager.connectCopilot` does on this path.
        await provider.disconnect()
        XCTAssertFalse(keychain.storedServices.contains(GitHubAuthenticator.keychainService))
    }

    /// The Providers tab reads the authenticator straight off the provider, from
    /// outside the actor.
    func testTheProviderExposesItsAuthenticatorWithoutSuspending() {
        let auth = GitHubAuthenticator(keychain: MockKeychain(), cliTokenReader: { nil })
        let provider = GitHubCopilotProvider(
            authenticator: auth, http: MockHTTPClient(responses: [])
        )
        XCTAssertTrue(provider.authenticator === auth)
    }
}
