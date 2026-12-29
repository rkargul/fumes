import XCTest
@testable import FumesCore

final class ClaudeSnapshotTests: XCTestCase {
    private func parse(_ json: String) -> ClaudeLimitsSnapshot? {
        ClaudeLimitsSnapshot.parse(Data(json.utf8))
    }

    func testBothWindows() throws {
        let snapshot = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":{"used_percentage":23.5,"resets_at":5000},
         "seven_day":{"used_percentage":41,"resets_at":9000}}
        """))
        XCTAssertEqual(snapshot.receivedAt, Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(snapshot.fiveHour, .init(usedPercentage: 23.5, resetsAt: Date(timeIntervalSince1970: 5000)))
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 41)
    }

    func testOneWindowOnly() throws {
        let snapshot = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":null,"seven_day":{"used_percentage":1,"resets_at":9000}}
        """))
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertNotNil(snapshot.sevenDay)
    }

    func testNoWindows() throws {
        let snapshot = try XCTUnwrap(parse(#"{"received_at":1000,"five_hour":null,"seven_day":null}"#))
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertNil(snapshot.sevenDay)
    }

    func testPastResetsAtIsNotCurrent() throws {
        let snapshot = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":{"used_percentage":90,"resets_at":2000},
         "seven_day":{"used_percentage":10,"resets_at":9000}}
        """))
        let current = snapshot.current(now: Date(timeIntervalSince1970: 3000))
        XCTAssertNil(current.fiveHour)
        XCTAssertEqual(current.sevenDay?.usedPercentage, 10)
        // Exactly at the reset moment counts as reset.
        XCTAssertNil(snapshot.current(now: Date(timeIntervalSince1970: 2000)).fiveHour)
    }

    func testMalformedInputIsRejected() {
        XCTAssertNil(parse("not json"))
        XCTAssertNil(parse("[]"))
        XCTAssertNil(parse("{}"))
        XCTAssertNil(parse(#"{"received_at":"yesterday"}"#))
        XCTAssertNil(parse(#"{"received_at":true}"#))
        XCTAssertNil(ClaudeLimitsSnapshot.parse(Data()))
    }

    func testOneBadWindowDoesNotDropTheOther() throws {
        let snapshot = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":{"used_percentage":"high","resets_at":5000},
         "seven_day":{"used_percentage":true,"resets_at":9000}}
        """))
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertNil(snapshot.sevenDay)
        let mixed = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":{"used_percentage":5},"seven_day":{"used_percentage":5,"resets_at":9000}}
        """))
        XCTAssertNil(mixed.fiveHour)
        XCTAssertNotNil(mixed.sevenDay)
    }

    func testPercentageIsClamped() throws {
        let snapshot = try XCTUnwrap(parse("""
        {"received_at":1000,"five_hour":{"used_percentage":140,"resets_at":5000},
         "seven_day":{"used_percentage":-4,"resets_at":9000}}
        """))
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 100)
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 0)
    }

    func testStoreReadsAndDeletes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = ClaudeBridgePaths(directory: directory)
        let store = ClaudeSnapshotStore(paths: paths)
        XCTAssertNil(store.read())
        try Data(#"{"received_at":1000,"five_hour":null,"seven_day":null}"#.utf8).write(to: paths.snapshotURL)
        XCTAssertNotNil(store.read())
        store.delete()
        XCTAssertNil(store.read())
    }
}
