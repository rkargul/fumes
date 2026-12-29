import XCTest
import Security
@testable import FumesCore

/// A macOS Keychain permission dialog is modal, opens behind other windows, and
/// arrives with no explanation when it fires during a background refresh. These
/// pin the rule that only an explicit user action can cause one.
final class KeychainAuthorizationTests: XCTestCase {

    /// Not yet asked is not the same as refused. Conflating them told the user to
    /// connect something they had already connected.
    func testAuthorizationRequiredIsDistinctFromDenial() {
        XCTAssertNotEqual(
            ProviderError.keychainAuthorizationRequired, .keychainAccessDenied
        )
        XCTAssertFalse(
            ProviderError.keychainAuthorizationRequired.isTransient,
            "Waiting does not grant permission, so an automatic retry is pointless"
        )
        XCTAssertNil(
            ProviderError.keychainAuthorizationRequired.retryDelay(minimumInterval: 180)
        )
    }

    /// A provider with nothing to authorize behaves identically either way.
    func testProvidersWithNothingToAuthorizeAreUnaffected() async throws {
        let mock = MockProvider(
            id: .githubCopilot,
            result: .success(Fixtures.usage(provider: .githubCopilot, percentages: [("chat", 5)]))
        )
        let silent = try await mock.fetchUsage()
        let prompted = try await mock.fetchUsageAllowingPrompt()
        XCTAssertEqual(silent.limits.count, prompted.limits.count)
    }

    // MARK: - The UI offers the right way forward

    /// Retrying is silent by design and would fail in exactly the same way, so
    /// offering Retry here would be a dead end.
    func testWaitingForAuthorizationOffersGrantAccessRatherThanRetry() {
        guard case .failure(_, _, _, let action) = ProviderPresentation.row(
            for: .failed(.keychainAuthorizationRequired), provider: .githubCopilot
        ) else { return XCTFail("Expected a failure row") }

        XCTAssertEqual(action.kind, .grantAccess)
        XCTAssertEqual(action.title, "Grant Access")
    }

    func testAnActualDenialStillOffersRetry() {
        guard case .failure(_, _, _, let action) = ProviderPresentation.row(
            for: .failed(.keychainAccessDenied), provider: .githubCopilot
        ) else { return XCTFail("Expected a failure row") }

        XCTAssertEqual(action.kind, .retry)
    }

    /// The wording no longer talks about Claude Code's credential: Fumes does not
    /// read it.
    func testNoMessageMentionsClaudeCodesCredential() {
        for error in [ProviderError.keychainAuthorizationRequired, .keychainAccessDenied, .authenticationExpired] {
            XCTAssertFalse(error.fullMessage.contains("Claude"), "\(error)")
        }
    }

    /// `KeychainStore` spells these out rather than using the SDK symbols, which
    /// are deprecated in favour of a replacement that governs biometric prompts
    /// and has nothing to say about the legacy item-access dialog. If a future
    /// SDK ever changes the values, this fails rather than the suppression
    /// quietly ceasing to work.
    func testNoUIConstantsStillMatchTheSDK() {
        XCTAssertEqual(KeychainStore.useAuthenticationUIKey, kSecUseAuthenticationUI as String)
        XCTAssertEqual(KeychainStore.useAuthenticationUIFail, kSecUseAuthenticationUIFail as String)
    }
}
