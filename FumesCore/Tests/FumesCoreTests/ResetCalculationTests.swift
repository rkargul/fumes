import XCTest
@testable import FumesCore

final class ResetCalculationTests: XCTestCase {

    // MARK: - Timestamp parsing

    func testParsesFractionalSecondsWithOffset() throws {
        let date = try XCTUnwrap(ISO8601Date.parse("2026-08-15T17:10:00.086274+00:00"))
        XCTAssertEqual(date.timeIntervalSince1970, 1786813800, accuracy: 1)
    }

    func testParsesTimestampWithoutFractionalSeconds() throws {
        let date = try XCTUnwrap(ISO8601Date.parse("2026-09-01T00:00:00Z"))
        XCTAssertEqual(date.timeIntervalSince1970, 1788220800, accuracy: 1)
    }

    func testParsesZuluWithMilliseconds() {
        XCTAssertNotNil(ISO8601Date.parse("2026-09-01T00:00:00.000Z"))
    }

    func testRejectsUnparseableTimestamp() {
        XCTAssertNil(ISO8601Date.parse("next Tuesday"))
        XCTAssertNil(ISO8601Date.parse(""))
    }

    /// The same instant must compare identically regardless of the offset it
    /// arrives in, otherwise a reset would appear to move when the provider
    /// changes how it formats the timestamp.
    func testEquivalentInstantsInDifferentOffsetsAreEqual() throws {
        let utc = try XCTUnwrap(ISO8601Date.parse("2026-08-15T17:10:00Z"))
        let plusTwo = try XCTUnwrap(ISO8601Date.parse("2026-08-15T19:10:00+02:00"))
        XCTAssertEqual(utc, plusTwo)
    }

    // MARK: - Daylight saving

    /// Europe/Amsterdam moves off summer time on 25 October 2026. A window that
    /// spans the change must still be the stated number of hours away, because
    /// the reset is an absolute instant rather than a wall-clock time.
    func testDurationAcrossDaylightSavingEndIsUnaffected() throws {
        let timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let before = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 10, day: 25, hour: 1, minute: 30
        )))
        let reset = before.addingTimeInterval(5 * 3600)

        XCTAssertEqual(reset.timeIntervalSince(before), 5 * 3600, accuracy: 0.5)
        XCTAssertTrue(timeZone.isDaylightSavingTime(for: before))
        XCTAssertFalse(
            timeZone.isDaylightSavingTime(for: reset),
            "The window should straddle the transition for this test to be meaningful"
        )
    }

    func testDurationAcrossDaylightSavingStartIsUnaffected() throws {
        let timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let before = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 3, day: 29, hour: 1, minute: 30
        )))
        let reset = before.addingTimeInterval(3 * 3600)
        XCTAssertEqual(reset.timeIntervalSince(before), 3 * 3600, accuracy: 0.5)
    }

    /// GitHub documents the premium counter as resetting at 00:00:00 UTC, so
    /// the date-only field must be read in UTC and not in the local zone.
    func testDateOnlyResetIsInterpretedInUTC() throws {
        let json = """
        {"quota_reset_date": "2026-09-01"}
        """
        let response = try JSONDecoder().decode(CopilotUserResponse.self, from: Data(json.utf8))
        let reset = try XCTUnwrap(CopilotUsageMapper.parseResetDate(response))
        XCTAssertEqual(reset.timeIntervalSince1970, 1788220800, accuracy: 1)
    }

    func testUTCTimestampIsPreferredOverDateOnlyField() throws {
        let json = """
        {"quota_reset_date": "2026-09-01", "quota_reset_date_utc": "2026-09-15T12:00:00.000Z"}
        """
        let response = try JSONDecoder().decode(CopilotUserResponse.self, from: Data(json.utf8))
        let reset = try XCTUnwrap(CopilotUsageMapper.parseResetDate(response))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(calendar.component(.day, from: reset), 15)
    }

    func testMalformedResetDateYieldsNilRatherThanACrash() throws {
        let json = """
        {"quota_reset_date": "not-a-date"}
        """
        let response = try JSONDecoder().decode(CopilotUserResponse.self, from: Data(json.utf8))
        XCTAssertNil(CopilotUsageMapper.parseResetDate(response))
    }
}
