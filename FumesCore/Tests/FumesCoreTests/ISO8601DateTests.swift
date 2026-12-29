import XCTest
@testable import FumesCore

final class ISO8601DateTests: XCTestCase {

    private let expected = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z

    func testZuluWithoutFractionalSeconds() {
        XCTAssertEqual(ISO8601Date.parse("2026-01-01T00:00:00Z"), expected)
    }

    func testZuluWithFractionalSeconds() {
        let date = ISO8601Date.parse("2026-01-01T00:00:00.500Z")
        XCTAssertEqual(date?.timeIntervalSince(expected) ?? 0, 0.5, accuracy: 0.001)
    }

    func testNumericOffsetWithoutFractionalSeconds() {
        XCTAssertEqual(ISO8601Date.parse("2026-01-01T00:00:00+00:00"), expected)
        XCTAssertEqual(ISO8601Date.parse("2026-01-01T02:00:00+02:00"), expected)
    }

    func testNumericOffsetWithFractionalSeconds() {
        let date = ISO8601Date.parse("2026-01-01T00:00:00.250+00:00")
        XCTAssertEqual(date?.timeIntervalSince(expected) ?? 0, 0.25, accuracy: 0.001)
    }

    func testGarbageIsNil() {
        XCTAssertNil(ISO8601Date.parse("not a date"))
        XCTAssertNil(ISO8601Date.parse(""))
    }
}

/// `Int(_:)` traps on non-finite and out-of-range doubles, and the figures come
/// from persisted provider data, so a bad value would crash on every launch.
final class SaturatedIntTests: XCTestCase {

    func testNonFiniteAndHugeValuesDoNotTrap() {
        XCTAssertEqual(Double.nan.saturatedInt, 0)
        XCTAssertEqual(Double.infinity.saturatedInt, 0)
        XCTAssertEqual((-Double.infinity).saturatedInt, 0)
        XCTAssertGreaterThan(1e30.saturatedInt, 0)
        XCTAssertLessThan((-1e30).saturatedInt, 0)
        XCTAssertEqual(42.9.saturatedInt, 42)
    }

    func testResetCountdownSurvivesHostileDates() {
        let now = Date()
        for seconds in [1e30, .infinity, Double.greatestFiniteMagnitude] {
            let reset = now.addingTimeInterval(seconds)
            _ = UsageFormatting.resetDescription(for: reset, now: now)
            _ = UsageFormatting.compactResetCountdown(for: reset, now: now)
        }
    }

    func testUsageSummarySurvivesHostileOverage() {
        for overage in [1e30, .infinity, .nan] {
            let limit = UsageLimit(
                id: "x", name: "X", percentage: 120, unit: .credits, overage: overage
            )
            _ = UsageFormatting.usageSummary(for: limit)
        }
    }

    func testRelativeUpdatedSurvivesDistantDates() {
        let now = Date()
        _ = UsageFormatting.relativeUpdatedString(from: Date(timeIntervalSinceReferenceDate: -1e30), now: now)
        _ = UsageFormatting.relativeUpdatedString(from: .distantPast, now: now)
    }
}
