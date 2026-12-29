import XCTest
@testable import FumesCore

final class ThresholdTrackerTests: XCTestCase {

    private let reset = Date(timeIntervalSince1970: 1_800_000_000)

    func testNoAlertBelowTheLowestThreshold() {
        var tracker = ThresholdTracker()
        let alerts = tracker.evaluate(Fixtures.usage(percentages: [("session", 49)]))
        XCTAssertTrue(alerts.isEmpty)
    }

    func testAlertOnCrossingAThreshold() {
        var tracker = ThresholdTracker()
        let alerts = tracker.evaluate(Fixtures.usage(percentages: [("session", 50)]))
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.threshold, 50)
        XCTAssertEqual(alerts.first?.title, "Claude usage reached 50%")
    }

    /// The core requirement: polling every few minutes must not re-notify.
    func testRepeatedPollingAtTheSameLevelNotifiesOnce() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(percentages: [("session", 78)], resetDate: reset)

        XCTAssertEqual(tracker.evaluate(usage).count, 1)
        for _ in 0..<10 {
            XCTAssertTrue(tracker.evaluate(usage).isEmpty, "Polling must not re-notify")
        }
    }

    func testRisingThroughThresholdsNotifiesOncePerThreshold() {
        var tracker = ThresholdTracker()
        func evaluate(_ percent: Double) -> [ThresholdAlert] {
            tracker.evaluate(Fixtures.usage(percentages: [("session", percent)], resetDate: reset))
        }

        XCTAssertEqual(evaluate(51).first?.threshold, 50)
        XCTAssertTrue(evaluate(60).isEmpty)
        XCTAssertEqual(evaluate(76).first?.threshold, 75)
        XCTAssertTrue(evaluate(80).isEmpty)
        XCTAssertEqual(evaluate(91).first?.threshold, 90)
        XCTAssertTrue(evaluate(99).isEmpty)
    }

    /// Jumping from 40% to 95% between refreshes should say 90% once, not
    /// deliver a burst of three notifications.
    func testALargeJumpProducesOneAlertForTheHighestThreshold() {
        var tracker = ThresholdTracker()
        let alerts = tracker.evaluate(Fixtures.usage(percentages: [("session", 95)], resetDate: reset))
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(alerts.first?.threshold, 90)
    }

    /// When the window rolls over the reset date changes, which makes the
    /// thresholds eligible again without any explicit reset bookkeeping.
    func testNewWindowInstanceCanNotifyAgain() {
        var tracker = ThresholdTracker()
        let first = Fixtures.usage(percentages: [("session", 92)], resetDate: reset)
        XCTAssertEqual(tracker.evaluate(first).count, 1)

        let nextWindow = Fixtures.usage(
            percentages: [("session", 92)],
            resetDate: reset.addingTimeInterval(5 * 3600)
        )
        XCTAssertEqual(tracker.evaluate(nextWindow).count, 1, "A fresh window must notify again")
    }

    func testUsageDroppingAfterAResetDoesNotNotify() {
        var tracker = ThresholdTracker()
        _ = tracker.evaluate(Fixtures.usage(percentages: [("session", 92)], resetDate: reset))
        let after = Fixtures.usage(
            percentages: [("session", 3)],
            resetDate: reset.addingTimeInterval(5 * 3600)
        )
        XCTAssertTrue(tracker.evaluate(after).isEmpty)
    }

    func testProvidersTrackIndependently() {
        var tracker = ThresholdTracker()
        let claude = Fixtures.usage(provider: .claude, percentages: [("session", 80)], resetDate: reset)
        let copilot = Fixtures.usage(provider: .githubCopilot, percentages: [("premium", 80)], resetDate: reset)

        XCTAssertEqual(tracker.evaluate(claude).count, 1)
        let copilotAlerts = tracker.evaluate(copilot)
        XCTAssertEqual(copilotAlerts.count, 1)
        XCTAssertEqual(copilotAlerts.first?.providerID, .githubCopilot)
    }

    func testWindowsWithinOneProviderTrackIndependently() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(
            percentages: [("session", 80), ("weekly", 55)], resetDate: reset
        )
        let alerts = tracker.evaluate(usage)
        XCTAssertEqual(alerts.count, 2)
        XCTAssertEqual(Set(alerts.map(\.threshold)), [75, 50])
    }

    func testUnlimitedQuotasNeverNotify() {
        var tracker = ThresholdTracker()
        let usage = ProviderUsage(
            providerID: .githubCopilot,
            limits: [UsageLimit(
                id: "chat", name: "Chat", percentage: 100,
                unit: .credits, isUnlimited: true
            )],
            fetchedAt: Date()
        )
        XCTAssertTrue(tracker.evaluate(usage).isEmpty)
    }

    func testCustomThresholdsAreRespected() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(percentages: [("session", 65)], resetDate: reset)
        XCTAssertEqual(tracker.evaluate(usage, thresholds: [60]).first?.threshold, 60)
    }

    func testEmptyThresholdListDisablesAlerts() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(percentages: [("session", 99)], resetDate: reset)
        XCTAssertTrue(tracker.evaluate(usage, thresholds: []).isEmpty)
    }

    func testAlertBodyReportsUsedAndRemaining() {
        var tracker = ThresholdTracker()
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "5-hour session", percentage: 76, unit: .percentage)],
            fetchedAt: Date()
        )
        let alert = tracker.evaluate(usage).first
        XCTAssertEqual(alert?.body, "5-hour session: 76% used, 24% remaining.")
    }

    func testStateSurvivesARoundTrip() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(percentages: [("session", 80)], resetDate: reset)
        _ = tracker.evaluate(usage)

        var restored = ThresholdTracker()
        restored.state = tracker.state
        XCTAssertTrue(restored.evaluate(usage).isEmpty, "Restored state must suppress a repeat")
    }

    func testResetClearsAllState() {
        var tracker = ThresholdTracker()
        let usage = Fixtures.usage(percentages: [("session", 80)], resetDate: reset)
        _ = tracker.evaluate(usage)
        tracker.reset()
        XCTAssertEqual(tracker.evaluate(usage).count, 1)
    }

    /// The persisted key is `provider|windowID|reset`, and window ids come from
    /// provider payloads. Requiring exactly three components silently dropped any
    /// window whose id contained a separator, so its thresholds fired again on
    /// the next launch.
    func testWindowIdContainingTheSeparatorSurvivesARoundTrip() {
        var tracker = ThresholdTracker()
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(
                    id: "weekly|opus|special",
                    name: "Weekly",
                    percentage: 80,
                    resetDate: reset,
                    unit: .percentage
                )
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(tracker.evaluate(usage).count, 1)

        var restored = ThresholdTracker()
        restored.state = tracker.state

        XCTAssertTrue(
            restored.evaluate(usage).isEmpty,
            "A window id with a separator must not be dropped on restore"
        )
    }

    /// A key with too few components is genuinely unusable and is still ignored.
    func testMalformedKeysAreIgnored() {
        var tracker = ThresholdTracker()
        tracker.state = ["nonsense": 90, "claude|session": 90, "": 90]

        let usage = Fixtures.usage(percentages: [("session", 95)], resetDate: reset)
        XCTAssertEqual(
            tracker.evaluate(usage).count, 1,
            "Nothing usable was restored, so the threshold is still eligible"
        )
    }

    // MARK: - Reset date jitter

    private func session(_ percent: Double, resetsAt date: Date?) -> ProviderUsage {
        Fixtures.usage(percentages: [("session", percent)], resetDate: date)
    }

    /// Claude's `resets_at` carries a microsecond fraction from server time.
    /// Matched exactly, each poll looked like a new window and re-notified.
    func testMicrosecondJitterDoesNotReNotify() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(0.086274))).count, 1)
        XCTAssertTrue(tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(0.086295))).isEmpty)
        XCTAssertTrue(tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(0.000001))).isEmpty)
    }

    func testJitterOfSecondsAndMinutesDoesNotReNotify() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).count, 1)

        for offset: TimeInterval in [2, -3, 45, 180, -240, 600] {
            XCTAssertTrue(
                tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(offset))).isEmpty,
                "A reset moved by \(offset)s is the same window"
            )
        }
    }

    /// Re-keyed to the latest reset each poll, so slow drift that adds up past
    /// the tolerance over a long window is still one instance.
    func testDriftCannotAccumulatePastTheTolerance() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).count, 1)

        for step in 1...10 {
            let drifted = reset.addingTimeInterval(Double(step) * 5 * 60)
            XCTAssertTrue(tracker.evaluate(session(80, resetsAt: drifted)).isEmpty)
        }
        XCTAssertEqual(tracker.state.count, 1, "Drift must not leave stale entries behind")
    }

    /// Matching carries the fired level, so a higher threshold still fires.
    func testJitteredWindowStillNotifiesAtAHigherThreshold() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).first?.threshold, 75)
        XCTAssertEqual(
            tracker.evaluate(session(92, resetsAt: reset.addingTimeInterval(7))).first?.threshold, 90
        )
        XCTAssertTrue(tracker.evaluate(session(95, resetsAt: reset.addingTimeInterval(-4))).isEmpty)
    }

    func testGenuinelyNewWindowHoursLaterStillNotifies() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).count, 1)

        let nextSession = reset.addingTimeInterval(5 * 3600 + 0.000021)
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: nextSession)).count, 1)
    }

    func testJustBeyondTheToleranceIsANewWindow() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).count, 1)

        let beyond = reset.addingTimeInterval(ThresholdTracker.resetTolerance + 1)
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: beyond)).count, 1)
    }

    /// A nil reset carries no time to compare, so it matches only another nil.
    func testNilResetMatchesOnlyNil() {
        var tracker = ThresholdTracker()
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: nil)).count, 1)
        XCTAssertTrue(tracker.evaluate(session(80, resetsAt: nil)).isEmpty)

        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: reset)).count, 1)
        XCTAssertEqual(tracker.evaluate(session(80, resetsAt: nil)).count, 1)
    }

    /// Windows of one provider never adopt each other's state, however close
    /// their resets are.
    func testMatchingIsPerWindow() {
        var tracker = ThresholdTracker()
        _ = tracker.evaluate(Fixtures.usage(percentages: [("session", 80)], resetDate: reset))

        let other = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "session", percentage: 80,
                           resetDate: reset.addingTimeInterval(1), unit: .percentage),
                UsageLimit(id: "weekly", name: "weekly", percentage: 80,
                           resetDate: reset.addingTimeInterval(1), unit: .percentage)
            ],
            fetchedAt: Date()
        )
        XCTAssertEqual(tracker.evaluate(other).map(\.windowID), ["weekly"])
    }

    func testRelaunchWithAJitteredResetDoesNotReNotify() {
        var tracker = ThresholdTracker()
        _ = tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(0.086274)))

        var restored = ThresholdTracker()
        restored.state = tracker.state
        XCTAssertTrue(restored.evaluate(session(80, resetsAt: reset.addingTimeInterval(0.086295))).isEmpty)
        XCTAssertTrue(restored.evaluate(session(80, resetsAt: reset.addingTimeInterval(42))).isEmpty)

        var again = ThresholdTracker()
        again.state = restored.state
        XCTAssertTrue(again.evaluate(session(80, resetsAt: reset.addingTimeInterval(-30))).isEmpty)
        XCTAssertEqual(again.evaluate(session(92, resetsAt: reset)).first?.threshold, 90)
    }

    /// State written by earlier versions uses the same `provider|window|reset`
    /// format and must keep suppressing repeats.
    func testStateInTheExistingFormatStillLoads() {
        var tracker = ThresholdTracker()
        tracker.state = ["claude|session|\(reset.timeIntervalSince1970 + 0.086274)": 75]

        XCTAssertTrue(tracker.evaluate(session(80, resetsAt: reset.addingTimeInterval(3))).isEmpty)
        XCTAssertEqual(tracker.state.keys.sorted(), ["claude|session|\(reset.timeIntervalSince1970 + 3)"])
    }

    // MARK: - Supplementary limits

    func testSupplementaryLimitsNeverNotify() {
        var tracker = ThresholdTracker()
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(id: "session", name: "5-hour session", percentage: 10,
                           resetDate: reset, unit: .percentage, window: .session),
                UsageLimit(id: "extra_usage", name: "Extra usage", percentage: 100,
                           unit: .currency, window: .monthly, isSupplementary: true)
            ],
            fetchedAt: Date()
        )
        XCTAssertTrue(tracker.evaluate(usage).isEmpty)
        XCTAssertTrue(tracker.state.isEmpty, "Nothing is recorded for a supplementary limit")
    }

    /// The same figure without the flag would notify, so the test above is
    /// pinned on the flag rather than on anything else about the limit.
    func testTheSameLimitWithoutTheFlagWouldNotify() {
        var tracker = ThresholdTracker()
        let usage = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "extra_usage", name: "Extra usage", percentage: 100,
                                unit: .currency, window: .monthly)],
            fetchedAt: Date()
        )
        XCTAssertEqual(tracker.evaluate(usage).count, 1)
    }

    // MARK: - Thresholds a settings UI should offer

    func testNothingConfiguredOffersTheDefaults() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: []),
            ThresholdTracker.selectableThresholds
        )
    }

    /// The bug this exists to stop: Settings listed the three defaults verbatim,
    /// so a user whose stored value was [60, 80] saw three unchecked boxes and
    /// ticking one replaced their configuration with the defaults.
    func testStoredValuesOutsideTheDefaultsAreStillOffered() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: [60, 80]),
            [50, 60, 75, 80, 90]
        )
    }

    func testDuplicatesCollapseAndTheResultIsSorted() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: [90, 50, 90, 75]),
            [50, 75, 90]
        )
    }

    /// Values that can never be crossed would render as rows that do nothing.
    func testUnusableValuesAreDropped() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(
                including: [.nan, .infinity, -10, 0, 0.5, 101, 250]
            ),
            ThresholdTracker.selectableThresholds
        )
    }

    func testBoundaryValuesAreKept() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: [1, 100]),
            [1, 50, 75, 90, 100]
        )
    }

    /// Two values differing only by floating point noise must not produce two
    /// near-identical rows.
    func testNearIdenticalValuesCollapseIntoOneRow() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: [75.001, 74.999]),
            [50, 75, 90]
        )
    }

    func testAFractionalThresholdSurvives() {
        XCTAssertEqual(
            ThresholdTracker.selectableThresholds(including: [62.5]),
            [50, 62.5, 75, 90]
        )
    }
}
