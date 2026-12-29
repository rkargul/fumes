import XCTest
@testable import FumesCore

/// The pace marker and the "runs out early" projection under each popover bar.
final class UsagePaceTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func session(
        percentage: Double?, resetIn minutes: Double?, window: UsageWindow? = .session
    ) -> UsageLimit {
        UsageLimit(
            id: "session", name: "5-hour session",
            percentage: percentage,
            resetDate: minutes.map { now.addingTimeInterval($0 * 60) },
            unit: .percentage,
            window: window
        )
    }

    private func paceOf(_ limit: UsageLimit, now: Date? = nil) -> UsagePace? {
        UsagePace(for: limit, now: now ?? self.now, calendar: utc)
    }

    func testOnPaceHasAMarkerButNoProjection() throws {
        let pace = try XCTUnwrap(paceOf(session(percentage: 50, resetIn: 150)))
        XCTAssertEqual(pace.elapsedFraction, 0.5, accuracy: 1e-9)
        XCTAssertNil(pace.runsOutBeforeReset)
        XCTAssertNil(UsageFormatting.paceDescription(for: pace))
    }

    /// 80% spent 3h28m into a five hour session runs out at 4h20m, forty
    /// minutes before the reset.
    func testAheadOfPaceProjectsRunningOutBeforeReset() throws {
        let pace = try XCTUnwrap(paceOf(session(percentage: 80, resetIn: 92)))
        XCTAssertEqual(pace.elapsedFraction, 208.0 / 300, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(pace.runsOutBeforeReset), 40 * 60, accuracy: 1e-6)
        XCTAssertEqual(
            UsageFormatting.paceDescription(for: pace),
            "runs out ~40m early"
        )
    }

    func testBehindPaceHasNoProjection() throws {
        let pace = try XCTUnwrap(paceOf(session(percentage: 30, resetIn: 120)))
        XCTAssertEqual(pace.elapsedFraction, 0.6, accuracy: 1e-9)
        XCTAssertNil(pace.runsOutBeforeReset)
        XCTAssertNil(UsageFormatting.paceDescription(for: pace))
    }

    /// Already at the ceiling there is nothing left to project.
    func testSpentQuotaKeepsTheMarkerWithoutAProjection() throws {
        let pace = try XCTUnwrap(paceOf(session(percentage: 100, resetIn: 60)))
        XCTAssertEqual(pace.elapsedFraction, 0.8, accuracy: 1e-9)
        XCTAssertNil(pace.runsOutBeforeReset)
    }

    func testNothingSpentHasNoProjection() throws {
        let pace = try XCTUnwrap(paceOf(session(percentage: 0, resetIn: 60)))
        XCTAssertNil(pace.runsOutBeforeReset)
    }

    func testMissingDataHasNoMarker() {
        XCTAssertNil(paceOf(session(percentage: nil, resetIn: 60)))
        XCTAssertNil(paceOf(session(percentage: 40, resetIn: nil)))
        XCTAssertNil(paceOf(session(percentage: 40, resetIn: 60, window: nil)))
    }

    func testUnlimitedHasNoMarker() {
        let limit = UsageLimit(
            id: "chat", name: "Chat",
            resetDate: now.addingTimeInterval(3600),
            unit: .requests, isUnlimited: true, window: .monthly
        )
        XCTAssertNil(paceOf(limit))
    }

    /// A reset already passed, or one further off than the window is long,
    /// leaves no window that `now` sits inside.
    func testNowOutsideTheWindowHasNoMarker() {
        XCTAssertNil(paceOf(session(percentage: 40, resetIn: -1)))
        XCTAssertNil(paceOf(session(percentage: 40, resetIn: 6 * 60)))
    }

    /// February is the calendar month before a 1 March reset: 28 days, so the
    /// 15th at midnight is exactly half way.
    func testMonthlyWindowIsTheCalendarMonthBeforeTheReset() throws {
        let reset = try XCTUnwrap(utc.date(from: DateComponents(year: 2027, month: 3, day: 1)))
        let midFebruary = try XCTUnwrap(utc.date(from: DateComponents(year: 2027, month: 2, day: 15)))
        let limit = UsageLimit(
            id: "premium", name: "Premium requests",
            percentage: 75, resetDate: reset, unit: .percentage, window: .monthly
        )

        let pace = try XCTUnwrap(paceOf(limit, now: midFebruary))
        XCTAssertEqual(pace.elapsedFraction, 0.5, accuracy: 1e-9)
        // The last 25% at 75% per fortnight takes 4⅔ days, leaving 9⅓ unused.
        XCTAssertEqual(try XCTUnwrap(pace.runsOutBeforeReset), 28 * 86400 / 3, accuracy: 1e-6)
        XCTAssertEqual(
            UsageFormatting.paceDescription(for: pace),
            "runs out ~9d early"
        )
    }

    /// GitHub's month turns over at midnight UTC, which in New York is still the
    /// last day of the month before. As the popover asks, without a calendar.
    func testMonthlyWindowDoesNotDependOnTheMacsTimeZone() throws {
        let previous = NSTimeZone.default
        defer { NSTimeZone.default = previous }
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        let reset = try XCTUnwrap(utc.date(from: DateComponents(year: 2027, month: 3, day: 1)))
        let midFebruary = try XCTUnwrap(utc.date(from: DateComponents(year: 2027, month: 2, day: 15)))
        let limit = UsageLimit(
            id: "premium", name: "Premium requests",
            percentage: 50, resetDate: reset, unit: .percentage, window: .monthly
        )

        let pace = try XCTUnwrap(UsagePace(for: limit, now: midFebruary))
        XCTAssertEqual(pace.elapsedFraction, 0.5, accuracy: 1e-9)
        XCTAssertNil(pace.runsOutBeforeReset, "Exactly on pace")
    }

    /// Codex says how long its windows are, so neither a 30-day window nor a
    /// short one is judged as a calendar month or five hours.
    func testAWindowOfAKnownLengthIsJudgedByThatLength() throws {
        func fraction(minutes: Int, elapsedMinutes: Int) throws -> Double {
            let window = CodexRateLimitWindow(
                usedPercent: 40, windowDurationMins: minutes,
                resetsAt: now.timeIntervalSince1970 + Double(minutes - elapsedMinutes) * 60
            )
            let usage = CodexUsageMapper.map(
                CodexRateLimitsResponse(
                    rateLimits: CodexRateLimitSnapshot(
                        limitId: "codex", limitName: nil, primary: window, secondary: nil,
                        credits: nil, planType: nil
                    ),
                    rateLimitsByLimitId: nil, rateLimitResetCredits: nil
                ),
                accountPlan: nil, now: now
            )
            return try XCTUnwrap(paceOf(XCTUnwrap(usage.limits.first))).elapsedFraction
        }
        XCTAssertEqual(try fraction(minutes: 43_200, elapsedMinutes: 21_600), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try fraction(minutes: 60, elapsedMinutes: 30), 0.5, accuracy: 1e-9)
    }

    func testWeeklyWindowIsSevenDays() throws {
        let limit = session(percentage: 10, resetIn: 6 * 24 * 60, window: .weekly)
        let pace = try XCTUnwrap(paceOf(limit))
        XCTAssertEqual(pace.elapsedFraction, 1.0 / 7, accuracy: 1e-9)
        XCTAssertNil(pace.runsOutBeforeReset)
    }

    func testDescriptionWording() {
        func describe(_ seconds: TimeInterval) -> String? {
            UsageFormatting.paceDescription(
                for: UsagePace(elapsedFraction: 0.5, runsOutBeforeReset: seconds)
            )
        }
        XCTAssertEqual(describe(3600), "runs out ~1h early")
        XCTAssertEqual(describe(2 * 3600 + 14 * 60), "runs out ~2h 14m early")
        XCTAssertNil(UsageFormatting.paceDescription(for: nil))
    }
}
