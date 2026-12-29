import XCTest
@testable import FumesCore

final class MenuBarFormattingTests: XCTestCase {

    private func fragment(_ state: ProviderState, provider: ProviderID = .claude) -> String {
        UsageFormatting.menuBarFragment(
            for: state, provider: provider, showAbbreviation: true, showPercentage: true
        )
    }

    func testHealthyWarningAndCriticalAllRenderAsANumber() {
        for percent in [32.0, 76.0, 94.0] {
            let usage = Fixtures.usage(percentages: [("session", percent)])
            XCTAssertEqual(fragment(.loaded(usage)), "\u{25CF} \(Int(percent))%")
        }
    }

    func testNotConnectedShowsQuestionMark() {
        XCTAssertEqual(fragment(.notConnected), "\u{25CF} ?")
    }

    /// An error must not read as 0%, which would look like plenty of headroom.
    func testErrorShowsADashRatherThanAZero() {
        XCTAssertEqual(fragment(.failed(.unavailable)), "\u{25CF} \u{2014}")
    }

    func testLoadingKeepsShowingThePreviousValue() {
        let usage = Fixtures.usage(percentages: [("session", 44)])
        XCTAssertEqual(fragment(.loading(previous: usage)), "\u{25CF} 44%")
    }

    func testLoadingWithNoPreviousValueShowsEllipsis() {
        XCTAssertEqual(fragment(.loading(previous: nil)), "\u{25CF} …")
    }

    /// Stale data still shows its numbers; the popover explains they are old.
    func testStaleStateStillShowsNumbers() {
        let usage = Fixtures.usage(percentages: [("session", 61)])
        XCTAssertEqual(fragment(.stale(usage, error: .networkUnavailable)), "\u{25CF} 61%")
    }

    /// Was previously asserted as an en dash, which encoded the bug: an
    /// unlimited plan and an account reporting no quota mean opposite things
    /// and rendered identically.
    func testUnlimitedAccountShowsInfinity() {
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true)],
            fetchedAt: Date()
        )
        XCTAssertEqual(fragment(.loaded(usage), provider: .githubCopilot), "\u{25CF} \u{221E}")
    }

    func testConnectedAccountWithoutAPercentageShowsAnEnDash() {
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(id: "premium", name: "Premium", unit: .requests)],
            fetchedAt: Date()
        )
        XCTAssertEqual(fragment(.loaded(usage), provider: .githubCopilot), "\u{25CF} \u{2013}")
    }

    func testMenuBarShowsTheWindowClosestToRunningOut() {
        let usage = Fixtures.usage(percentages: [("session", 29), ("weekly", 55)])
        XCTAssertEqual(fragment(.loaded(usage)), "\u{25CF} 55%")
    }

    func testAbbreviationsCanBeHidden() {
        let usage = Fixtures.usage(percentages: [("session", 32)])
        let text = UsageFormatting.menuBarFragment(
            for: .loaded(usage), provider: .claude,
            showAbbreviation: false, showPercentage: true
        )
        XCTAssertEqual(text, "32%")
    }

    func testPercentSignCanBeHidden() {
        let usage = Fixtures.usage(percentages: [("session", 32)])
        let text = UsageFormatting.menuBarFragment(
            for: .loaded(usage), provider: .claude,
            showAbbreviation: true, showPercentage: false
        )
        XCTAssertEqual(text, "\u{25CF} 32")
    }

    /// One provider failing must never blank the other.
    func testAFailingProviderDoesNotHideAWorkingOne() {
        let copilot = Fixtures.usage(provider: .githubCopilot, percentages: [("premium", 34)])
        let title = UsageFormatting.joinedTitle(UsageFormatting.headlineRow(
            entries: [
                (.claude, .failed(.unavailable)),
                (.githubCopilot, .loaded(copilot))
            ]
        ))
        XCTAssertEqual(title, "\u{25CF} \u{2014}   \u{25CF} 34%")
    }

    func testNothingConnectedYieldsNoRow() {
        XCTAssertTrue(UsageFormatting.headlineRow(entries: []).isEmpty)
    }
}

final class PopoverFormattingTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRelativeUpdatedStrings() {
        func updated(_ secondsAgo: TimeInterval) -> String {
            UsageFormatting.relativeUpdatedString(from: now.addingTimeInterval(-secondsAgo), now: now)
        }
        XCTAssertEqual(updated(1), "Updated just now")
        XCTAssertEqual(updated(32), "Updated 32 seconds ago")
        XCTAssertEqual(updated(90), "Updated 1 minute ago")
        XCTAssertEqual(updated(14 * 60), "Updated 14 minutes ago")
        XCTAssertEqual(updated(3 * 3600), "Updated 3 hours ago")
        XCTAssertEqual(updated(2 * 86400), "Updated 2 days ago")
    }

    func testNeverUpdated() {
        XCTAssertEqual(UsageFormatting.relativeUpdatedString(from: nil, now: now), "Never updated")
    }

    func testStalenessThreshold() {
        XCTAssertFalse(UsageFormatting.isStale(now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(UsageFormatting.isStale(now.addingTimeInterval(-1800), now: now))
        XCTAssertTrue(UsageFormatting.isStale(nil, now: now))
    }

    func testStalenessBoundaryIsExclusive() {
        XCTAssertFalse(
            UsageFormatting.isStale(now.addingTimeInterval(-900), now: now),
            "Exactly at the threshold is still fresh"
        )
        XCTAssertTrue(UsageFormatting.isStale(now.addingTimeInterval(-901), now: now))
    }

    /// The rule the UI depends on: data goes stale because of its age, not
    /// because a refresh failed. A refresh that simply never happens produces
    /// no error, and previously left old numbers looking fresh indefinitely.
    func testStalenessIsDrivenByAgeNotByErrorState() {
        let old = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "S", percentage: 40, unit: .percentage)],
            fetchedAt: now.addingTimeInterval(-3 * 3600)
        )
        let loaded = ProviderState.loaded(old)

        XCTAssertNil(loaded.error, "A successful-but-old load carries no error")
        XCTAssertTrue(
            UsageFormatting.isStale(loaded.usage?.fetchedAt, now: now),
            "Age alone must be enough to mark it stale"
        )
    }

    func testFreshlyLoadedDataIsNotStale() {
        let fresh = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "S", percentage: 40, unit: .percentage)],
            fetchedAt: now
        )
        XCTAssertFalse(UsageFormatting.isStale(ProviderState.loaded(fresh).usage?.fetchedAt, now: now))
    }

    func testResetCountdownWithinTheHour() {
        XCTAssertEqual(
            UsageFormatting.resetDescription(for: now.addingTimeInterval(45 * 60), now: now),
            "Resets in 45m"
        )
    }

    func testResetCountdownInHoursAndMinutes() {
        XCTAssertEqual(
            UsageFormatting.resetDescription(for: now.addingTimeInterval(2 * 3600 + 14 * 60), now: now),
            "Resets in 2h 14m"
        )
    }

    func testResetCountdownOnAWholeHour() {
        XCTAssertEqual(
            UsageFormatting.resetDescription(for: now.addingTimeInterval(3 * 3600), now: now),
            "Resets in 3h"
        )
    }

    func testExpiredResetSaysResettingNow() {
        XCTAssertEqual(
            UsageFormatting.resetDescription(for: now.addingTimeInterval(-10), now: now),
            "Resetting now"
        )
    }

    func testNoResetDateYieldsNoDescription() {
        XCTAssertNil(UsageFormatting.resetDescription(for: nil, now: now))
    }

    /// Beyond a week, a weekday name stops being useful.
    func testDistantResetUsesADate() {
        let text = UsageFormatting.resetDescription(for: now.addingTimeInterval(12 * 86400), now: now)
        XCTAssertNotNil(text)
        XCTAssertTrue(text!.hasPrefix("Resets "))
        XCTAssertFalse(text!.contains("in "))
    }

    /// One figure, not both. Saying "68% used, 32% remaining" printed the same
    /// fact twice, so which half survives is the user's choice now.
    func testUsageSummaryReportsTheChosenFigure() {
        let limit = UsageLimit(id: "w", name: "W", percentage: 68, unit: .percentage)
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit, as: .used), "68% used")
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit, as: .remaining), "32% remaining")
    }

    /// Used is what the thresholds and the bar fill are both counting, so it is
    /// what a caller with no opinion gets.
    func testUsageSummaryDefaultsToUsed() {
        let limit = UsageLimit(id: "w", name: "W", percentage: 68, unit: .percentage)
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "68% used")
    }

    /// Neither side of the choice applies to a quota that cannot run out, or to
    /// one that has already been passed.
    func testUnlimitedAndOverageIgnoreTheChoice() {
        let unlimited = UsageLimit(id: "c", name: "C", unit: .credits, isUnlimited: true)
        XCTAssertEqual(UsageFormatting.usageSummary(for: unlimited, as: .remaining), "Unlimited")

        let over = UsageLimit(
            id: "c", name: "C", percentage: 100, unit: .credits, overage: 20
        )
        XCTAssertEqual(
            UsageFormatting.usageSummary(for: over, as: .remaining), "Quota used, 20 credits over"
        )
    }

    func testUnlimitedSummary() {
        let limit = UsageLimit(id: "chat", name: "Chat", unit: .credits, isUnlimited: true)
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "Unlimited")
    }

    func testMissingPercentageIsStatedPlainly() {
        let limit = UsageLimit(id: "w", name: "W", unit: .requests)
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit), "Usage not reported")
    }

    /// The product must not imply token counts the provider never gave us.
    /// A fixed locale keeps the assertion independent of the test machine's
    /// grouping separator; the app itself formats in the user's locale.
    func testQuantityUsesTheProvidersOwnUnit() {
        // en_US rather than en_US_POSIX: the POSIX variant suppresses grouping.
        let english = Locale(identifier: "en_US")

        let credits = UsageLimit(id: "p", name: "P", used: 3170, limit: 15000, unit: .credits)
        XCTAssertEqual(
            UsageFormatting.quantityDescription(for: credits, locale: english),
            "3,170 of 15,000 credits"
        )

        let requests = UsageLimit(id: "p", name: "P", used: 180, limit: 300, unit: .requests)
        XCTAssertEqual(
            UsageFormatting.quantityDescription(for: requests, locale: english),
            "180 of 300 requests"
        )
    }

    func testQuantityIsAbsentForPurePercentageQuotas() {
        let limit = UsageLimit(id: "s", name: "S", percentage: 29, unit: .percentage)
        XCTAssertNil(UsageFormatting.quantityDescription(for: limit))
    }

    func testQuantityIsAbsentWhenTheProviderGaveNoNumbers() {
        let limit = UsageLimit(id: "s", name: "S", percentage: 29, unit: .credits)
        XCTAssertNil(UsageFormatting.quantityDescription(for: limit))
    }

    // MARK: - Effective refresh rate

    func testAProviderFloorOverridesTheChosenIntervalAndSaysSo() {
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .oneMinute, floor: 180),
            "Every 3 minutes (this provider's own limit)"
        )
    }

    func testTheFloorIsNotMentionedWhenTheChosenIntervalWins() {
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .thirtyMinutes, floor: 60),
            "Every 30 minutes"
        )
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .oneMinute, floor: 60),
            "Every 1 minute"
        )
    }

    func testManualRefreshIsDescribedAsSuch() {
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .manual, floor: 180),
            "Only when you ask"
        )
    }

    func testADegenerateFloorIsHarmless() {
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .fiveMinutes, floor: 0),
            "Every 5 minutes"
        )
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .fiveMinutes, floor: -100),
            "Every 5 minutes"
        )
    }

    func testAFloorThatIsNotAWholeNumberOfMinutesStillReads() {
        XCTAssertEqual(
            UsageFormatting.effectiveRefreshDescription(interval: .oneMinute, floor: 90),
            "Every 1 minute 30s (this provider's own limit)"
        )
    }
}
