import XCTest
@testable import FumesCore

/// Every surface shows the same whole number for the same usage, and color and
/// notifications are judged on that number rather than on the raw value.
///
/// The menu bar, the popover and the alert body each used to round on their
/// own, and severity and thresholds compared the unrounded figure, so the
/// number on screen could disagree with its color, its alert, and itself.
final class DisplayedPercentageTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func limit(_ percentage: Double) -> UsageLimit {
        UsageLimit(id: "session", name: "5-hour session", percentage: percentage, unit: .percentage)
    }

    private func usage(_ percentage: Double) -> ProviderUsage {
        ProviderUsage(providerID: .claude, limits: [limit(percentage)], fetchedAt: now)
    }

    private func menuBar(_ percentage: Double, as value: UsageValue) -> String {
        UsageFormatting.menuBarFragment(
            for: .loaded(usage(percentage)), provider: .claude,
            showAbbreviation: false, showPercentage: true, value: value, now: now
        )
    }

    private func alert(_ percentage: Double, thresholds: [Double] = ThresholdTracker.defaultThresholds) -> ThresholdAlert? {
        var tracker = ThresholdTracker()
        return tracker.evaluate(usage(percentage), thresholds: thresholds).first
    }

    // MARK: - The rule

    func testRoundsHalfUpBetweenTheEnds() {
        XCTAssertEqual(DisplayedPercentage.used(55.5), 56)
        XCTAssertEqual(DisplayedPercentage.used(55.49), 55)
        XCTAssertEqual(DisplayedPercentage.used(89.6), 90)
        XCTAssertEqual(DisplayedPercentage.used(1.5), 2)
    }

    /// "100% used" says you are locked out; 99.6% is one request short of that.
    func testOnlyAReported100Shows100() {
        XCTAssertEqual(DisplayedPercentage.used(99.6), 99)
        XCTAssertEqual(DisplayedPercentage.used(99.99), 99)
        XCTAssertEqual(DisplayedPercentage.remaining(99.6), 1)
        XCTAssertEqual(DisplayedPercentage.used(100), 100)
        XCTAssertEqual(DisplayedPercentage.remaining(100), 0)
    }

    /// One request of 300 is real usage, and "0% used" would deny it.
    func testOnlyAReported0Shows0() {
        XCTAssertEqual(DisplayedPercentage.used(1.0 / 3.0), 1)
        XCTAssertEqual(DisplayedPercentage.used(0.01), 1)
        XCTAssertEqual(DisplayedPercentage.used(0), 0)
        XCTAssertEqual(DisplayedPercentage.remaining(0), 100)
    }

    func testOutOfRangeAndNaNAreClamped() {
        XCTAssertEqual(DisplayedPercentage.used(140), 100)
        XCTAssertEqual(DisplayedPercentage.used(-3), 0)
        XCTAssertEqual(DisplayedPercentage.used(.infinity), 100)
        XCTAssertEqual(DisplayedPercentage.used(.nan), 0)
    }

    /// Remaining is derived from the displayed used figure, so the pair can
    /// never sum to 99 or 101 however the raw value falls.
    func testUsedAndRemainingAlwaysSumTo100() {
        for step in 0...2000 {
            let percentage = Double(step) * 0.05
            XCTAssertEqual(
                DisplayedPercentage.used(percentage) + DisplayedPercentage.remaining(percentage), 100,
                "at \(percentage)"
            )
        }
    }

    // MARK: - 55.5% everywhere

    func testHalfwayValueAgreesAcrossMenuBarPopoverAndAlert() {
        XCTAssertEqual(menuBar(55.5, as: .used), "56%")
        XCTAssertEqual(menuBar(55.5, as: .remaining), "44%",
                       "Was 45: the menu bar rounded 100 - 55.5 on its own")
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit(55.5), as: .used), "56% used")
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit(55.5), as: .remaining), "44% remaining")
        XCTAssertEqual(alert(55.5)?.body, "5-hour session: 56% used, 44% remaining.")
    }

    /// Rounded separately, 50.5 used gave 51 and 49.5 remaining gave 50: a
    /// body reading "51% used, 50% remaining".
    func testAlertBodyNeverSumsTo101() {
        let alert = ThresholdAlert(
            providerID: .claude, windowID: "session", windowName: "Session",
            threshold: 50, percentage: 50.5
        )
        XCTAssertEqual(alert.body, "Session: 51% used, 49% remaining.")
    }

    // MARK: - 89.6% reads 90, is red, and notifies at 90

    func testWhatReads90IsCriticalAndNotifiesAt90() {
        XCTAssertEqual(menuBar(89.6, as: .used), "90%")
        XCTAssertEqual(limit(89.6).severity(thresholds: ThresholdTracker.defaultThresholds), .critical)

        let segment = UsageFormatting.headlineRow(
            entries: [(.claude, .loaded(usage(89.6)))],
            showAbbreviations: false, showPercentages: true,
            thresholds: ThresholdTracker.defaultThresholds, now: now
        ).first
        XCTAssertEqual(segment?.emphasis, .critical)

        let fired = alert(89.6)
        XCTAssertEqual(fired?.threshold, 90)
        XCTAssertEqual(fired?.body, "5-hour session: 90% used, 10% remaining.")
    }

    /// The other side of the same boundary: what reads 89 stays calm.
    func testWhatReads89IsNotCriticalAndDoesNotNotifyAt90() {
        XCTAssertEqual(menuBar(89.4, as: .used), "89%")
        XCTAssertEqual(limit(89.4).severity(thresholds: ThresholdTracker.defaultThresholds), .warning)
        XCTAssertEqual(alert(89.4)?.threshold, 75)
    }

    // MARK: - 99.6%

    func testNinetyNinePointSixReads99EverywhereAndNeverReaches100() {
        XCTAssertEqual(menuBar(99.6, as: .used), "99%")
        XCTAssertEqual(menuBar(99.6, as: .remaining), "1%")
        XCTAssertEqual(UsageFormatting.usageSummary(for: limit(99.6)), "99% used")
        XCTAssertEqual(alert(99.6)?.body, "5-hour session: 99% used, 1% remaining.")

        // A 100% threshold waits for the provider to say the window is spent,
        // matching the number on screen.
        XCTAssertNil(alert(99.6, thresholds: [100]))
        XCTAssertEqual(alert(100, thresholds: [100])?.threshold, 100)
    }

    /// Judging on the displayed figure must not make a rounding wobble look
    /// like a new crossing: falling back to 89 after 90 has fired is silent,
    /// and returning to 90 does not fire again.
    func testWobblingAcrossARoundingBoundaryNotifiesOnce() {
        var tracker = ThresholdTracker()
        let reset = now.addingTimeInterval(3600)
        func evaluate(_ percentage: Double) -> [ThresholdAlert] {
            tracker.evaluate(ProviderUsage(
                providerID: .claude,
                limits: [UsageLimit(id: "session", name: "S", percentage: percentage,
                                    resetDate: reset, unit: .percentage)],
                fetchedAt: now
            ))
        }
        XCTAssertEqual(evaluate(89.6).map(\.threshold), [90])
        XCTAssertTrue(evaluate(89.4).isEmpty)
        XCTAssertTrue(evaluate(89.5).isEmpty)
    }
}
