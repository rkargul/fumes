import XCTest
@testable import FumesCore

final class UsageNormalizationTests: XCTestCase {

    // MARK: - Percentage boundaries

    func testExplicitPercentagesAtEveryBoundary() {
        for value in [0.0, 50.0, 75.0, 90.0, 100.0] {
            let limit = UsageLimit(id: "w", name: "W", percentage: value, unit: .percentage)
            XCTAssertEqual(limit.percentage, value)
        }
    }

    func testSeverityBandsMatchThresholds() {
        func severity(_ percent: Double) -> UsageSeverity {
            UsageLimit(id: "w", name: "W", percentage: percent, unit: .percentage).severity()
        }
        XCTAssertEqual(severity(0), .healthy)
        XCTAssertEqual(severity(74.4), .healthy)
        XCTAssertEqual(severity(75), .warning)
        XCTAssertEqual(severity(89.4), .warning)
        XCTAssertEqual(severity(90), .critical)
        XCTAssertEqual(severity(100), .critical)
        // Bands are judged on the displayed figure. 74.9 and 89.9 used to be
        // asserted one band lower, which encoded a menu bar reading "75%" and
        // "90%" in a color that disagreed with its own number.
        XCTAssertEqual(severity(74.9), .warning, "Reads 75%")
        XCTAssertEqual(severity(89.9), .critical, "Reads 90%")
    }

    func testSeverityIsUnknownWithoutAPercentage() {
        let limit = UsageLimit(id: "w", name: "W", unit: .requests)
        XCTAssertEqual(limit.severity(), .unknown)
    }

    // MARK: - Missing data must stay missing

    func testMissingLimitYieldsNoPercentageRatherThanZero() {
        let limit = UsageLimit(id: "w", name: "W", used: 500, limit: nil, unit: .requests)
        XCTAssertNil(limit.percentage, "A missing denominator must not be treated as 0% used")
    }

    func testMissingUsedYieldsNoPercentage() {
        let limit = UsageLimit(id: "w", name: "W", used: nil, limit: 1000, unit: .requests)
        XCTAssertNil(limit.percentage)
    }

    func testZeroLimitDoesNotDivideByZero() {
        let limit = UsageLimit(id: "w", name: "W", used: 10, limit: 0, unit: .requests)
        XCTAssertNil(limit.percentage)
    }

    func testPercentageDerivedOnlyWhenBothHalvesPresent() {
        let limit = UsageLimit(id: "w", name: "W", used: 250, limit: 1000, unit: .requests)
        XCTAssertEqual(limit.percentage, 25)
    }

    func testExplicitPercentageWinsOverDerived() {
        let limit = UsageLimit(id: "w", name: "W", used: 1, limit: 1000, percentage: 42, unit: .requests)
        XCTAssertEqual(limit.percentage, 42)
    }

    func testPercentageIsClampedToValidRange() {
        XCTAssertEqual(UsageLimit(id: "a", name: "A", percentage: 140, unit: .percentage).percentage, 100)
        XCTAssertEqual(UsageLimit(id: "b", name: "B", percentage: -20, unit: .percentage).percentage, 0)
        XCTAssertEqual(UsageLimit(id: "c", name: "C", used: 2000, limit: 1000, unit: .requests).percentage, 100)
    }

    func testNonFiniteValuesAreRejected() {
        XCTAssertNil(UsageLimit(id: "a", name: "A", percentage: .nan, unit: .percentage).percentage)
        XCTAssertNil(UsageLimit(id: "b", name: "B", used: .infinity, limit: 100, unit: .requests).percentage)
    }

    func testUnlimitedNeverProducesAPercentage() {
        let limit = UsageLimit(
            id: "chat", name: "Chat", used: 0, limit: 0, percentage: 100,
            unit: .credits, isUnlimited: true
        )
        XCTAssertNil(limit.percentage, "Unlimited must not render as a full or empty bar")
        XCTAssertTrue(limit.isUnlimited)
    }

    // MARK: - Headline selection

    func testHeadlineIsTheWindowClosestToRunningOut() {
        let usage = Fixtures.usage(percentages: [("session", 29), ("weekly", 55), ("opus", 12)])
        XCTAssertEqual(usage.headlineLimit?.id, "weekly")
    }

    func testHeadlineIgnoresWindowsWithoutAPercentage() {
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true),
                UsageLimit(id: "premium", name: "Premium", percentage: 21, unit: .credits)
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(usage.headlineLimit?.id, "premium")
    }

    func testHeadlineIsNilWhenNothingHasAPercentage() {
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true)],
            fetchedAt: Date()
        )
        XCTAssertNil(usage.headlineLimit)
    }

    /// `isActive` only breaks ties. Its meaning is inferred from captured
    /// payloads rather than documented, so a higher percentage still wins.
    func testActiveWindowBreaksATieButDoesNotOutrankAHigherPercentage() {
        let tied = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "Session", percentage: 55, unit: .percentage),
                UsageLimit(
                    id: "weekly", name: "Weekly", percentage: 55, unit: .percentage, isActive: true
                )
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(tied.headlineLimit?.id, "weekly")

        let outranked = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "Session", percentage: 90, unit: .percentage),
                UsageLimit(
                    id: "weekly", name: "Weekly", percentage: 10, unit: .percentage, isActive: true
                )
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(
            outranked.headlineLimit?.id, "session",
            "The window closest to running out still leads"
        )
    }

    // MARK: - Supplementary limits

    /// Claude's session, weekly and extra usage, with extra usage full.
    private func claudeWithFullExtraUsage() -> ProviderUsage {
        ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "5-hour session", percentage: 20,
                           unit: .percentage, window: .session),
                UsageLimit(id: "weekly_all", name: "Weekly", percentage: 40,
                           unit: .percentage, window: .weekly),
                UsageLimit(id: "extra_usage", name: "Extra usage", used: 20, limit: 20,
                           percentage: 100, unit: .currency, isActive: true,
                           window: .monthly, isSupplementary: true)
            ],
            fetchedAt: Date()
        )
    }

    func testHeadlineNeverPicksASupplementaryLimit() {
        XCTAssertEqual(claudeWithFullExtraUsage().headlineLimit?.id, "weekly_all")
    }

    func testShortAndLongWindowsNeverPickASupplementaryLimit() {
        let usage = claudeWithFullExtraUsage()
        XCTAssertEqual(usage.shortWindowLimit?.id, "session")
        XCTAssertEqual(usage.longWindowLimit?.id, "weekly_all")
    }

    /// With no weekly window the long line falls back to a monthly one, which
    /// is exactly where extra usage sits, so the fallback must skip it too.
    func testMonthlyFallbackSkipsASupplementaryLimit() {
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "extra_usage", name: "Extra usage", percentage: 100,
                           unit: .currency, window: .monthly, isSupplementary: true)
            ],
            fetchedAt: Date()
        )
        XCTAssertNil(usage.headlineLimit)
        XCTAssertNil(usage.shortWindowLimit)
        XCTAssertNil(usage.longWindowLimit)
    }

    /// Still listed for the popover, which renders `limits` as they are.
    func testSupplementaryLimitStaysInTheLimits() {
        XCTAssertTrue(claudeWithFullExtraUsage().limits.contains { $0.id == "extra_usage" })
    }

    func testAccessibilityDescriptionIgnoresASupplementaryLimit() {
        let description = UsageFormatting.accessibilityDescription(
            entries: [(.claude, .loaded(claudeWithFullExtraUsage()))],
            appName: "Fumes",
            now: Date()
        )
        XCTAssertFalse(description.contains("Extra usage"), description)
        XCTAssertFalse(description.contains("100%"), description)
    }

    // MARK: - Overage

    /// A plan spending on overage used to read as a flat "100% used, 0%
    /// remaining", with nothing to say money was being spent.
    func testOverageIsNamedRatherThanClamped() {
        let limit = UsageLimit(
            id: "premium_interactions",
            name: "AI credits",
            percentage: 100,
            unit: .credits,
            overage: 620
        )
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "Quota used, 620 credits over")
    }

    /// The percentage stays clamped so the progress bar remains meaningful.
    func testOverageDoesNotPushThePercentagePastOneHundred() {
        let limit = UsageLimit(
            id: "premium_interactions",
            name: "AI credits",
            used: 15_620,
            limit: 15_000,
            unit: .credits,
            overage: 620
        )
        XCTAssertEqual(limit.percentage, 100)
    }

    func testZeroOverageReadsNormally() {
        let limit = UsageLimit(
            id: "premium_interactions", name: "AI credits", percentage: 40, unit: .credits
        )
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "40% used")
    }

    // MARK: - Cache compatibility

    /// `UsageLimit` is persisted, and `UsageCache` decodes the whole file with
    /// `try?`, so a synthesised initializer meant that adding one field discarded
    /// every cached value on the first launch after an update.
    func testDecodingToleratesFieldsThatDoNotExistYet() throws {
        let stored = Data("""
        {"id": "session", "name": "5-hour session", "percentage": 42, "unit": "percentage"}
        """.utf8)

        let limit = try JSONDecoder().decode(UsageLimit.self, from: stored)

        XCTAssertEqual(limit.id, "session")
        XCTAssertEqual(limit.percentage, 42)
        XCTAssertFalse(limit.isUnlimited)
        XCTAssertNil(limit.isActive)
        XCTAssertNil(limit.overage)
        XCTAssertFalse(limit.isSupplementary, "Caches written before the flag existed are not supplementary")
    }

    func testDecodingFallsBackToTheIdWhenNameIsAbsent() throws {
        let stored = Data(#"{"id": "session", "unit": "percentage"}"#.utf8)
        let limit = try JSONDecoder().decode(UsageLimit.self, from: stored)
        XCTAssertEqual(limit.name, "session")
    }

    func testRoundTripPreservesEveryField() throws {
        let original = UsageLimit(
            id: "premium",
            name: "AI credits",
            used: 3170,
            limit: 15_000,
            resetDate: Date(timeIntervalSince1970: 1_900_000_000),
            unit: .credits,
            isActive: true,
            overage: 12,
            window: .monthly,
            isSupplementary: true
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UsageLimit.self, from: data)

        XCTAssertEqual(decoded, original)
    }
}
