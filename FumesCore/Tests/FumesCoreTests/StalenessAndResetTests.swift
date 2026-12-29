import XCTest
@testable import FumesCore

final class StalenessAndResetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testStaleThresholdScalesWithTheRefreshInterval() {
        XCTAssertEqual(UsageFormatting.staleThreshold(for: .oneMinute), 900)
        XCTAssertEqual(UsageFormatting.staleThreshold(for: .fifteenMinutes), 1800)
        XCTAssertEqual(UsageFormatting.staleThreshold(for: .thirtyMinutes), 3600)
    }

    func testFreshDataAtALongIntervalIsNotStale() {
        let twentyMinutesOld = now.addingTimeInterval(-1200)
        XCTAssertTrue(UsageFormatting.isStale(twentyMinutesOld, now: now, refreshInterval: .fiveMinutes))
        XCTAssertFalse(UsageFormatting.isStale(twentyMinutesOld, now: now, refreshInterval: .thirtyMinutes))
        XCTAssertFalse(UsageFormatting.isStale(twentyMinutesOld, now: now, refreshInterval: .manual))
    }

    func testOneDayIsSingular() {
        let text = UsageFormatting.relativeUpdatedString(from: now.addingTimeInterval(-86400), now: now)
        XCTAssertEqual(text, "Updated 1 day ago")
        XCTAssertEqual(
            UsageFormatting.relativeUpdatedString(from: now.addingTimeInterval(-2 * 86400), now: now),
            "Updated 2 days ago"
        )
    }

    func testPassedResetShowsAPendingGlyphAndNoAlarm() {
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(
                id: "session", name: "Session", percentage: 97,
                resetDate: now.addingTimeInterval(-30), unit: .percentage
            )],
            fetchedAt: now.addingTimeInterval(-600)
        )
        let text = UsageFormatting.menuBarFragment(
            for: .loaded(usage), provider: .claude,
            showAbbreviation: false, showPercentage: true, now: now
        )
        XCTAssertEqual(text, "…")
        XCTAssertEqual(
            UsageFormatting.severity(for: .loaded(usage), thresholds: [75, 90], now: now),
            .unknown
        )
    }
}
