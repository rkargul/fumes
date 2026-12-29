import XCTest
@testable import FumesCore

/// End-to-end checks against the real providers, using whatever credentials
/// this Mac already has.
///
/// Skipped unless `FUMES_INTEGRATION=1` is set, so the normal suite never
/// needs credentials or a network. Run with:
///
///     FUMES_INTEGRATION=1 swift test --filter IntegrationTests
///
/// These exist because decoding tests against a captured fixture cannot tell
/// you that the endpoint still behaves the way the fixture says it did.
final class IntegrationTests: XCTestCase {

    private var isEnabled: Bool {
        ProcessInfo.processInfo.environment["FUMES_INTEGRATION"] == "1"
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(isEnabled, "Set FUMES_INTEGRATION=1 to run integration tests")
    }

    func testCopilotReturnsUsableQuotas() async throws {
        let authenticator = GitHubAuthenticator()
        if await authenticator.status() == .notAuthenticated {
            try await authenticator.importFromGitHubCLI()
        }

        let provider = GitHubCopilotProvider(authenticator: authenticator)
        let usage = try await provider.fetchUsage()

        print("Copilot plan: \(usage.planName ?? "unknown")")
        if let reason = usage.unavailableReason {
            print("  unavailable: \(reason)")
        }

        for limit in usage.limits {
            print("  \(limit.name): \(UsageFormatting.usageSummary(for: limit))"
                  + " | \(UsageFormatting.quantityDescription(for: limit) ?? "no quantity")"
                  + " | \(UsageFormatting.resetDescription(for: limit.resetDate) ?? "no reset")")

            if limit.isUnlimited {
                XCTAssertNil(limit.percentage, "Unlimited quotas must not carry a percentage")
            } else if let percentage = limit.percentage {
                XCTAssertTrue((0...100).contains(percentage))
            }
        }
    }

    /// Guards the single most damaging way this app could be wrong: reporting
    /// remaining capacity as though it were consumption.
    func testCopilotUsedAndRemainingAreConsistent() async throws {
        let authenticator = GitHubAuthenticator()
        if await authenticator.status() == .notAuthenticated {
            try await authenticator.importFromGitHubCLI()
        }

        let usage = try await GitHubCopilotProvider(authenticator: authenticator).fetchUsage()
        guard let premium = usage.limits.first(where: { $0.id == "premium_interactions" }),
              !premium.isUnlimited,
              let percentage = premium.percentage,
              let used = premium.used,
              let limit = premium.limit else {
            throw XCTSkip("No metered premium quota on this account")
        }

        let derived = used / limit * 100
        XCTAssertEqual(percentage, derived, accuracy: 1.0,
                       "Reported percentage must agree with used over limit")
    }

    func testCodexReturnsUsableWindows() async throws {
        let provider = CodexProvider()
        let status = await provider.authenticationStatus()
        try XCTSkipIf(status == .notAuthenticated, "Codex CLI not installed")

        let usage = try await provider.fetchUsage()

        XCTAssertFalse(usage.limits.isEmpty, "Expected at least one usage window")
        print("Codex plan: \(usage.planName ?? "unknown")")
        for limit in usage.limits {
            print("  \(limit.name): \(limit.percentage ?? -1)% resets \(limit.resetDate.map(String.init(describing:)) ?? "-")")
        }
        for detail in usage.details {
            print("  \(detail.label): \(detail.value)")
        }
    }
}
