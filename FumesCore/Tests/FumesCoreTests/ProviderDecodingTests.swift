import XCTest
@testable import FumesCore

/// Decoding tests run against payloads captured from live accounts, so a
/// provider changing shape shows up here rather than in the menu bar.
final class CopilotDecodingTests: XCTestCase {

    private func map(_ json: String) throws -> ProviderUsage {
        let decoded = try JSONDecoder().decode(CopilotUserResponse.self, from: Data(json.utf8))
        return CopilotUsageMapper.map(decoded, now: Date())
    }

    func testDecodesRealResponse() throws {
        let usage = try map(Fixtures.copilotUser)

        XCTAssertEqual(usage.providerID, .githubCopilot)
        XCTAssertEqual(usage.planName, "Copilot Business")
        XCTAssertEqual(usage.limits.count, 3)
        XCTAssertNil(usage.unavailableReason)
    }

    /// GitHub reports remaining; the product reports used. Getting this
    /// backwards would show 78.8% used when the user has 78.8% left.
    func testPercentRemainingIsInvertedIntoPercentUsed() throws {
        let usage = try map(Fixtures.copilotUser)
        let premium = try XCTUnwrap(usage.limits.first { $0.id == "premium_interactions" })

        XCTAssertEqual(try XCTUnwrap(premium.percentage), 21.2, accuracy: 0.001)
        XCTAssertEqual(premium.used, 3170)
        XCTAssertEqual(premium.limit, 15000)
    }

    /// Since the June 2026 billing change the premium quota is denominated in
    /// AI credits, so calling it "premium requests" would be wrong.
    func testPremiumQuotaIsNamedForTheBillingModelInUse() {
        XCTAssertEqual(
            CopilotUsageMapper.displayName(for: "premium_interactions", usesCredits: true),
            "AI credits"
        )
        XCTAssertEqual(
            CopilotUsageMapper.displayName(for: "premium_interactions", usesCredits: false),
            "Premium requests"
        )
    }

    func testUnlimitedQuotasCarryNoPercentage() throws {
        let usage = try map(Fixtures.copilotUser)
        let chat = try XCTUnwrap(usage.limits.first { $0.id == "chat" })
        XCTAssertTrue(chat.isUnlimited)
        XCTAssertNil(chat.percentage)
        XCTAssertNil(chat.used)
        XCTAssertNil(chat.limit)
    }

    func testPremiumQuotaIsOrderedFirst() throws {
        let usage = try map(Fixtures.copilotUser)
        XCTAssertEqual(usage.limits.first?.id, "premium_interactions")
    }

    func testQuotaWithoutEntitlementIsSkipped() throws {
        let json = """
        {"quota_snapshots": {"chat": {"quota_id": "chat", "has_quota": false, "unlimited": false}}}
        """
        let usage = try map(json)
        XCTAssertTrue(usage.limits.isEmpty)
        XCTAssertNotNil(usage.unavailableReason)
    }

    func testOrgManagedAccountWithNoQuotaExplainsItself() throws {
        let usage = try map("""
        {"copilot_plan": "business", "quota_snapshots": {}}
        """)
        XCTAssertTrue(usage.limits.isEmpty)
        let reason = try XCTUnwrap(usage.unavailableReason)
        XCTAssertTrue(reason.contains("organization"))
    }

    func testResetDateParsesFromUTCTimestamp() throws {
        let usage = try map(Fixtures.copilotUser)
        let reset = try XCTUnwrap(usage.limits.first?.resetDate)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: reset)
        XCTAssertEqual(parts.year, 2026)
        XCTAssertEqual(parts.month, 9)
        XCTAssertEqual(parts.day, 1)
    }

    func testResetDateFallsBackToDateOnlyField() throws {
        let json = """
        {"quota_reset_date": "2026-12-01",
         "quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
           "percent_remaining": 50.0, "entitlement": 100, "remaining": 50, "unlimited": false,
           "has_quota": true}}}
        """
        let usage = try map(json)
        XCTAssertNotNil(usage.limits.first?.resetDate)
    }

    func testLegacyPremiumRequestPlanUsesRequestUnit() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": 40.0, "entitlement": 300, "remaining": 120,
          "unlimited": false, "has_quota": true, "token_based_billing": false}}}
        """
        let usage = try map(json)
        let limit = try XCTUnwrap(usage.limits.first)
        XCTAssertEqual(limit.unit, .requests)
        XCTAssertEqual(limit.name, "Premium requests")
        XCTAssertEqual(limit.used, 180, "Derived from entitlement minus remaining")
    }

    func testUnknownQuotaTypeStillAppears() throws {
        let json = """
        {"quota_snapshots": {"future_thing": {"quota_id": "future_thing",
          "percent_remaining": 30.0, "entitlement": 10, "remaining": 3,
          "unlimited": false, "has_quota": true}}}
        """
        let usage = try map(json)
        XCTAssertEqual(usage.limits.first?.name, "Future Thing")
        XCTAssertEqual(usage.limits.first?.percentage, 70)
    }

    // MARK: - Overage

    /// `overage_permitted` and `overage_count` were decoded and then dropped, so
    /// an account being billed for extra read as a flat 100% used.
    func testOverageIsCarriedThrough() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": -4.1, "entitlement": 15000, "remaining": -620,
          "credits_used": 15620, "unlimited": false, "has_quota": true,
          "token_based_billing": true, "overage_permitted": true, "overage_count": 620}}}
        """
        let usage = try map(json)
        let limit = try XCTUnwrap(usage.limits.first)

        XCTAssertEqual(limit.overage, 620)
        XCTAssertEqual(limit.percentage, 100, "The bar stays meaningful")
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "Quota used, 620 credits over")
    }

    /// Untrusted numbers must not reach an `Int` conversion unchecked.
    func testAbsurdNumbersDoNotCrashAndAreSanitized() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": 1e300, "entitlement": 1e30, "remaining": 1e30,
          "credits_used": 1e30, "unlimited": false, "has_quota": true,
          "token_based_billing": true, "overage_permitted": true, "overage_count": 1e30}}}
        """
        let usage = try map(json)
        let limit = try XCTUnwrap(usage.limits.first)
        XCTAssertEqual(limit.overage, 1e9, "Clamped rather than trusted")
        XCTAssertNil(limit.percentage)
        XCTAssertNil(limit.limit)
        XCTAssertNil(limit.used)
        _ = UsageFormatting.usageSummary(for: limit)
    }

    func testNonFiniteNumbersAreDropped() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": 1e999, "overage_permitted": true, "overage_count": 1e999}}}
        """
        // Either the decoder refuses the response or the mapper drops the value.
        if let usage = try? map(json), let limit = usage.limits.first {
            XCTAssertNil(limit.overage)
            XCTAssertNil(limit.percentage)
        }
    }

    /// A plan that permits overage but has not used any is just a normal plan.
    func testPermittedButUnusedOverageIsNotReported() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": 78.8, "entitlement": 15000, "remaining": 11830,
          "credits_used": 3170, "unlimited": false, "has_quota": true,
          "token_based_billing": true, "overage_permitted": true, "overage_count": 0}}}
        """
        let usage = try map(json)
        XCTAssertNil(usage.limits.first?.overage)
    }

    /// A count without permission is not something the user is paying for.
    func testOverageCountWithoutPermissionIsIgnored() throws {
        let json = """
        {"quota_snapshots": {"premium_interactions": {"quota_id": "premium_interactions",
          "percent_remaining": 10.0, "entitlement": 100, "remaining": 10,
          "unlimited": false, "has_quota": true,
          "overage_permitted": false, "overage_count": 5}}}
        """
        let usage = try map(json)
        XCTAssertNil(usage.limits.first?.overage)
    }
}
