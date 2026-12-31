import XCTest
@testable import FumesCore

/// Runs the real bridge script, from a folder whose name has a space and a
/// quote in it, with sample status line input.
final class ClaudeBridgeScriptTests: XCTestCase {
    private var root: URL!
    private var paths: ClaudeBridgePaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Fumes test's \(UUID().uuidString)", isDirectory: true)
        paths = ClaudeBridgePaths(directory: root)
        try ClaudeBridge.install(paths: paths, originalCommand: nil, record: nil)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private struct Result { let out: String; let status: Int32 }

    /// Runs it the way Claude Code does: the command string through a shell.
    private func run(_ stdin: String, environment: [String: String] = [:]) throws -> Result {
        let process = Process()
        var inherited = ProcessInfo.processInfo.environment
        inherited["FUMES_IN_STATUSLINE"] = nil
        process.environment = inherited.merging(environment) { _, new in new }
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", ClaudeBridge.command(for: paths)]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(out: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
    }

    private let full = """
    {"cwd":"/Users/secret/project","session_id":"abc-123","transcript_path":"/t/x.jsonl",
     "cost":{"total_cost_usd":1.5},"model":{"display_name":"Opus"},
     "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},
     "seven_day":{"used_percentage":41,"resets_at":1738857600},
     "spend_limit":{"used_percentage":62,"resets_at":1740787200,"used_usd":314.12}}}
    """

    private func snapshotText() -> String? {
        (try? Data(contentsOf: paths.snapshotURL)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testStoresBothWindowsAndNothingElse() throws {
        let result = try run(full)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.out, "", "with no original command it prints nothing")

        let text = try XCTUnwrap(snapshotText())
        // Without the times: those have digits of their own, now and then also "62".
        let stored = text.replacingOccurrences(of: #"\b\d{10}\b"#, with: "", options: .regularExpression)
        for secret in ["secret", "session", "abc-123", "transcript", "cost", "Opus", "spend", "314", "62"] {
            XCTAssertFalse(stored.contains(secret), "\(secret) must never reach disk")
        }
        let snapshot = try XCTUnwrap(ClaudeSnapshotStore(paths: paths).read())
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 23.5)
        XCTAssertEqual(snapshot.fiveHour?.resetsAt, Date(timeIntervalSince1970: 1738425600))
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 41)
        XCTAssertEqual(abs(snapshot.receivedAt.timeIntervalSinceNow) < 60, true)
    }

    func testSnapshotIsOwnerOnly() throws {
        _ = try run(full)
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.snapshotURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let script = try FileManager.default.attributesOfItem(atPath: paths.scriptURL.path)
        XCTAssertEqual((script[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let dir = try FileManager.default.attributesOfItem(atPath: paths.bridgeDirectory.path)
        XCTAssertEqual((dir[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testOneWindow() throws {
        _ = try run(#"{"rate_limits":{"seven_day":{"used_percentage":7,"resets_at":1738857600}}}"#)
        let snapshot = try XCTUnwrap(ClaudeSnapshotStore(paths: paths).read())
        XCTAssertNil(snapshot.fiveHour)
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 7)
    }

    func testAbsentRateLimitsLeavesPreviousSnapshotAlone() throws {
        _ = try run(full)
        let before = try XCTUnwrap(snapshotText())
        let result = try run(#"{"cwd":"/x","session_id":"s"}"#)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(snapshotText(), before)
        _ = try run(#"{"rate_limits":{}}"#)
        XCTAssertEqual(snapshotText(), before)
    }

    func testAbsentRateLimitsWritesNothingWhenThereWasNothing() throws {
        _ = try run(#"{"cwd":"/x"}"#)
        XCTAssertNil(snapshotText())
    }

    // MARK: - Several sessions

    private let soon = Int(Date().timeIntervalSince1970) + 3600

    private func send(five: (Double, Int)? = nil, seven: (Double, Int)? = nil) throws -> ClaudeLimitsSnapshot {
        func window(_ name: String, _ value: (Double, Int)?) -> String? {
            value.map { "\"\(name)\":{\"used_percentage\":\($0.0),\"resets_at\":\($0.1)}" }
        }
        _ = try run("{\"rate_limits\":{\([window("five_hour", five), window("seven_day", seven)].compactMap { $0 }.joined(separator: ","))}}")
        return try XCTUnwrap(ClaudeSnapshotStore(paths: paths).read())
    }

    func testAnOlderReadingArrivingLastChangesNothing() throws {
        _ = try send(five: (80, soon), seven: (41, soon + 9000))
        let before = snapshotText()
        // An idle session: the same windows, lower figures.
        _ = try send(five: (55, soon), seven: (40.5, soon + 9000))
        // One from the window before, however full that was.
        _ = try send(five: (99, soon - 7200))
        XCTAssertEqual(snapshotText(), before, "not even the time it arrived")
    }

    /// Claude Code also redraws without a new reply, and then repeats the last figures.
    func testRepeatedFiguresKeepTheirAge() throws {
        for seven in [(41.0, soon + 9000), nil] {
            let hourAgo = Int(Date().timeIntervalSince1970) - 3600
            let stored = #"{"received_at":\#(hourAgo),"five_hour":{"used_percentage":80,"resets_at":\#(soon)},"#
                + #""seven_day":{"used_percentage":41,"resets_at":\#(soon + 9000)}}"#
            _ = try send(five: (1, soon))
            try Data(stored.utf8).write(to: paths.snapshotURL)
            _ = try send(five: (80, soon), seven: seven)
            XCTAssertEqual(snapshotText(), stored, "an hour old reading is still an hour old")
        }
    }

    func testEachWindowIsJudgedByItself() throws {
        _ = try send(five: (80, soon), seven: (41, soon + 9000))
        let snapshot = try send(five: (55, soon), seven: (42, soon + 9000))
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 80)
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 42)
    }

    func testAMissingWindowKeepsTheStoredOne() throws {
        _ = try send(five: (80, soon), seven: (41, soon + 9000))
        let snapshot = try send(five: (81, soon))
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 81)
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 41)
    }

    func testANewWindowStartsLowAgain() throws {
        _ = try send(five: (80, soon))
        XCTAssertEqual(try send(five: (2, soon + 18000)).fiveHour?.usedPercentage, 2)
    }

    func testAWindowThatHasResetIsAlwaysReplaced() throws {
        _ = try send(five: (80, soon - 7200))
        XCTAssertEqual(try send(five: (3, soon)).fiveHour?.usedPercentage, 3)
        XCTAssertEqual(try send(five: (4, soon + 5)).fiveHour?.usedPercentage, 4, "a few seconds apart is the same window")
    }

    /// People often switch account because they hit a limit.
    func testAnotherAccountsWindowReplacesAFullOne() throws {
        _ = try send(five: (100, soon), seven: (100, soon + 500_000))
        let snapshot = try send(five: (5, soon + 9000), seven: (12, soon + 170_000))
        XCTAssertEqual(snapshot.fiveHour?.usedPercentage, 5)
        XCTAssertEqual(snapshot.sevenDay?.usedPercentage, 12)
    }

    func testAnImpossibleResetTimeIsNeitherStoredNorKept() throws {
        _ = try send(five: (50, soon), seven: (41, soon + 9000))
        let before = snapshotText()
        _ = try send(five: (60, soon * 1000), seven: (60, soon + 800_000))
        XCTAssertEqual(snapshotText(), before)

        // Stored by an earlier version.
        try Data(#"{"received_at":1,"five_hour":{"used_percentage":60,"resets_at":\#(soon * 1000)},"seven_day":null}"#.utf8).write(to: paths.snapshotURL)
        XCTAssertEqual(try send(five: (3, soon)).fiveHour?.usedPercentage, 3)
    }

    /// Whichever of two sessions finishes last, the higher figure stays.
    func testTwoSessionsAtOnceKeepTheNewerFigure() throws {
        for _ in 0..<15 {
            try? FileManager.default.removeItem(at: paths.snapshotURL)
            DispatchQueue.concurrentPerform(iterations: 4) { index in
                _ = try? send(five: ([50, 80, 60, 70][index], soon))
            }
            XCTAssertEqual(try ClaudeSnapshotStore(paths: paths).read()?.fiveHour?.usedPercentage, 80)
        }
    }

    func testADamagedStoredReadingIsReplaced() throws {
        try Data("not json".utf8).write(to: paths.snapshotURL)
        XCTAssertEqual(try send(five: (3, soon)).fiveHour?.usedPercentage, 3)
    }

    func testNonNumericValuesNeverReachDisk() throws {
        let hostile = #"{"rate_limits":{"five_hour":{"used_percentage":"1,\"x\":\"/etc\"","resets_at":true},"seven_day":{"used_percentage":"007","resets_at":"1e9"}}}"#
        let result = try run(hostile)
        XCTAssertEqual(result.status, 0)
        XCTAssertNil(snapshotText())
        for bad in ["-5", "5;rm", "$(id)", "1.2.3", ".5", "5."] {
            _ = try run(#"{"rate_limits":{"five_hour":{"used_percentage":"\#(bad)","resets_at":1738425600}}}"#)
            XCTAssertNil(snapshotText(), "\(bad) must be rejected")
        }
    }

    func testGarbageInputExitsZeroAndPrintsNothing() throws {
        let result = try run("this is not json {{{")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.out, "")
        let empty = try run("")
        XCTAssertEqual(empty.status, 0)
    }

    func testUnwritableDataFolderStillExitsZero() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        let result = try run(full)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.out, "")
    }

    func testChainsOriginalCommandUnchanged() throws {
        // Echoes a marker, then the cwd it received on stdin, and exits non-zero.
        let original = "printf 'LINE1\\n'; /usr/bin/plutil -extract cwd raw -o - -- -; printf 'LINE3'; exit 3"
        try ClaudeBridge.install(paths: paths, originalCommand: original, record: nil)
        let result = try run(full)
        XCTAssertEqual(result.out, "LINE1\n/Users/secret/project\nLINE3")
        XCTAssertEqual(result.status, 3, "the original's exit code passes through")
        XCTAssertNotNil(snapshotText(), "the reading is still stored when chaining")
    }

    func testChainsWhenRateLimitsAbsent() throws {
        try ClaudeBridge.install(paths: paths, originalCommand: "echo hello", record: nil)
        let result = try run(#"{"cwd":"/x"}"#)
        XCTAssertEqual(result.out, "hello\n")
        XCTAssertEqual(result.status, 0)
    }

    /// Installs `original` behind a counter that gives up after 5 runs, so a
    /// broken guard fails the test instead of filling the machine with shells.
    private func installCounted(_ original: String) throws -> URL {
        let count = root.appendingPathComponent("count")
        let quoted = ClaudeBridge.shellQuoted(count.path)
        try ClaudeBridge.install(
            paths: paths,
            originalCommand: "echo x >> \(quoted); [ $(wc -l < \(quoted)) -le 5 ] || exit 9\n\(original)",
            record: nil
        )
        return count
    }

    private func lines(_ url: URL) throws -> Int {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count
    }

    func testDirectSelfReferenceRunsOnce() throws {
        let count = try installCounted(ClaudeBridge.command(for: paths))
        let result = try run(full)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.out, "")
        XCTAssertEqual(try lines(count), 1)
        XCTAssertNotNil(snapshotText())
    }

    func testWrapperScriptCallingUsRunsOnceAndKeepsItsOutput() throws {
        let wrapper = root.appendingPathComponent("wrapper.sh")
        try Data("echo before\n\(ClaudeBridge.command(for: paths))\necho after\n".utf8).write(to: wrapper)
        let count = try installCounted("/bin/sh \(ClaudeBridge.shellQuoted(wrapper.path))")
        let result = try run(full)
        XCTAssertEqual(result.out, "before\nafter\n")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(try lines(count), 1)
    }

    func testHungCommandIsKilledWithItsChildren() throws {
        try ClaudeBridge.install(paths: paths, originalCommand: "printf early; sleep 30; echo late", record: nil)
        let start = Date()
        let result = try run(full, environment: ["FUMES_STATUSLINE_TIMEOUT": "1"])
        XCTAssertEqual(result.out, "early")
        XCTAssertEqual(result.status, 124)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testBackgroundChildHoldingTheOutputIsKilled() throws {
        let child = root.appendingPathComponent("child")
        try ClaudeBridge.install(
            paths: paths,
            originalCommand: "sleep 30 & echo $! > \(ClaudeBridge.shellQuoted(child.path)); echo now; exit 3",
            record: nil
        )
        let start = Date()
        let result = try run(full, environment: ["FUMES_STATUSLINE_TIMEOUT": "1"])
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
        XCTAssertEqual(result.out, "now\n")
        XCTAssertEqual(result.status, 3, "the command itself finished")
        let pid = try XCTUnwrap(pid_t(String(contentsOf: child, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let deadline = Date().addingTimeInterval(5)
        while kill(pid, 0) == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(kill(pid, 0), -1, "the child is gone")
    }

    func testDetachedBackgroundWorkIsLeftRunning() throws {
        let marker = root.appendingPathComponent("refreshed")
        try ClaudeBridge.install(
            paths: paths,
            originalCommand: "(sleep 1; echo x > \(ClaudeBridge.shellQuoted(marker.path))) >/dev/null 2>&1 & echo now",
            record: nil
        )
        XCTAssertEqual(try run(full).out, "now\n")
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: marker.path), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testPathWithSpaceAndQuoteRoundTripsThroughShell() {
        XCTAssertTrue(paths.scriptURL.path.contains(" "))
        XCTAssertTrue(paths.scriptURL.path.contains("'"))
        XCTAssertTrue(ClaudeBridge.recognizes(ClaudeBridge.command(for: paths), paths: paths))
        XCTAssertTrue(ClaudeBridge.recognizes(paths.scriptURL.path, paths: paths), "tolerates the unquoted form")
        XCTAssertFalse(ClaudeBridge.recognizes("/usr/bin/true", paths: paths))
    }

    func testFinishesQuickly() throws {
        let start = Date()
        _ = try run(full)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }
}
