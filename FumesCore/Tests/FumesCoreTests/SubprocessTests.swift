import XCTest
@testable import FumesCore

/// Both providers shell out to a developer tool that is normally instant but has
/// no obligation to be. Neither call site had a timeout, so a wedged `gh` or
/// `claude` blocked until the app quit.
final class SubprocessTests: XCTestCase {

    func testReturnsTrimmedStandardOutput() async {
        let output = await Subprocess.run(
            executablePath: "/bin/echo", arguments: ["  hello  "]
        )
        XCTAssertEqual(output, "hello")
    }

    func testNonZeroExitIsNotAResult() async {
        let output = await Subprocess.run(
            executablePath: "/bin/sh", arguments: ["-c", "echo out; exit 3"]
        )
        XCTAssertNil(output, "A tool that failed has nothing worth reading")
    }

    func testEmptyOutputIsNotAResult() async {
        let output = await Subprocess.run(executablePath: "/usr/bin/true", arguments: [])
        XCTAssertNil(output)
    }

    /// `security` exits 44 for a missing item, an answer rather than a
    /// failure, so the status has to survive the trip.
    func testReportsTheExitStatusAndUntrimmedOutput() async {
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/bin/sh", arguments: ["-c", "echo out; exit 44"]
        )
        XCTAssertEqual(outcome, .exited(status: 44, output: Data("out\n".utf8)))
    }

    func testATimeoutIsReportedAsSuch() async {
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/bin/sh", arguments: ["-c", "exec sleep 5"], timeout: 0.3
        )
        XCTAssertEqual(outcome, .timedOut, "Not to be confused with a tool that exited non-zero")
    }

    func testAMissingExecutableIsAFailureToLaunch() async {
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/nowhere/at/all", arguments: []
        )
        XCTAssertEqual(outcome, .failedToLaunch)
    }

    /// The property the whole helper exists for.
    func testAHangingToolIsKilled() async {
        let started = Date()
        let output = await Subprocess.run(
            executablePath: "/bin/sh", arguments: ["-c", "sleep 30"], timeout: 0.5
        )

        XCTAssertNil(output)
        XCTAssertLessThan(
            Date().timeIntervalSince(started), 10,
            "The watchdog must terminate the process rather than wait it out"
        )
    }

    // MARK: - Exchange

    func testExchangeStopsAsSoonAsTheReplyIsComplete() async {
        let started = Date()
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "read -r line; echo \"got $line\"; sleep 30"],
            input: Data("ping\n".utf8),
            timeout: 20,
            isComplete: { $0.contains("got ping") }
        )

        XCTAssertEqual(lines, ["got ping"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "A server that keeps running must be stopped")
    }

    func testExchangeWithoutACompleteReplyIsNotAResult() async {
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo partial"],
            input: Data(),
            isComplete: { $0.count == 2 }
        )
        XCTAssertNil(lines, "Exiting early must not look like an answer")
    }

    // MARK: - Descendants cannot hold the caller

    /// A blocking read waits until every holder of the pipe closes it, and a
    /// background child inherits it. The shell here exits at once, but its
    /// `sleep` kept the read, and the caller, waiting for thirty seconds.
    func testRunReturnsWhenADescendantStillHoldsTheOutput() async {
        let started = Date()
        let output = await Subprocess.run(
            executablePath: "/bin/sh", arguments: ["-c", "sleep 10 & echo partial"], timeout: 5
        )

        XCTAssertEqual(output, "partial", "The tool exited, so what it printed is the answer")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testExchangeReturnsWithinTheTimeoutWhenADescendantHoldsTheOutput() async {
        let started = Date()
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 10 & echo partial"],
            input: Data(),
            timeout: 2,
            isComplete: { $0.count == 2 }
        )

        XCTAssertNil(lines)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    /// Neither the tool nor its child ever finishes, so only the deadline ends
    /// this, and stopping the tool has to stop the child too.
    func testATimeoutStopsTheWholeProcessGroup() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("subprocess-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let started = Date()
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo $! > '\(pidFile.path)'; wait"],
            timeout: 0.5,
            grace: 0.2
        )

        XCTAssertEqual(outcome, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)

        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let grandchild = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        // Reparented and reaped by launchd, which is not instant.
        let gone = Date().addingTimeInterval(3)
        while kill(grandchild, 0) == 0, Date() < gone {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(kill(grandchild, 0), 0, "The background child was left running")
    }

    /// A tool that ignores SIGTERM is killed once the grace period runs out,
    /// and the wait for it to exit is bounded rather than `waitUntilExit`.
    func testAToolIgnoringSIGTERMIsKilled() async {
        let started = Date()
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/bin/sh",
            // The ignored disposition is inherited by `sleep` as well.
            arguments: ["-c", "trap '' TERM; sleep 30"],
            timeout: 0.3,
            grace: 0.2
        )

        XCTAssertEqual(outcome, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testAnExchangeWithAServerThatNeverAnswersEndsAtTheTimeout() async {
        let started = Date()
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "trap '' TERM; sleep 30 & sleep 30"],
            input: Data("ping\n".utf8),
            timeout: 0.3,
            grace: 0.2,
            isComplete: { !$0.isEmpty }
        )

        XCTAssertNil(lines)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testOutputLargerThanThePipeBufferIsReadInFull() async {
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/bin/sh",
            arguments: ["-c", "head -c 200000 /dev/zero | tr '\\0' 'a'"]
        )
        guard case .exited(status: 0, let output) = outcome else {
            return XCTFail("Expected a clean exit, got \(outcome)")
        }
        XCTAssertEqual(output.count, 200_000)
    }

    func testTheEnvironmentIsPassedThrough() async {
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo \"$FUMES_TEST_VALUE\""],
            input: Data(),
            environment: ["FUMES_TEST_VALUE": "present"],
            isComplete: { $0.contains("present") }
        )
        XCTAssertEqual(lines, ["present"])
    }

    func testMissingExecutableIsNotFound() {
        XCTAssertNil(Subprocess.firstExecutable(among: ["/nowhere/at/all"]))
        XCTAssertEqual(Subprocess.firstExecutable(among: ["/nowhere", "/bin/echo"]), "/bin/echo")
    }

    // MARK: - Limits and hardening

    func testRunStopsAToolThatWritesWithoutEnd() async {
        let started = Date()
        let outcome = await Subprocess.runReportingStatus(
            executablePath: "/usr/bin/yes", arguments: [], timeout: 10
        )
        XCTAssertEqual(outcome, .outputTooLarge)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        let output = await Subprocess.run(executablePath: "/usr/bin/yes", arguments: [], timeout: 10)
        XCTAssertNil(output)
    }

    func testExchangeStopsAToolThatNeverEndsALine() async {
        let started = Date()
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "yes | tr -d '\\n'"],
            input: Data(),
            timeout: 10,
            isComplete: { _ in false }
        )
        XCTAssertNil(lines)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testManyShortLinesAreAllParsed() async {
        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "seq 1 20000"],
            input: Data(),
            isComplete: { $0.count >= 20000 }
        )
        // Compared whole, since lines straddle the chunks they are read in.
        XCTAssertEqual(lines, (1...20000).map(String.init))
    }

    /// The leader ignores SIGTERM, so does its background child. Stopping the
    /// exchange has to leave nothing in the group.
    func testStopKillsGroupMembersThatIgnoreSIGTERM() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("subprocess-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo $$ > '\(pidFile.path)'; trap \"\" TERM; sleep 30 & wait"],
            input: Data(),
            timeout: 0.5,
            grace: 0.2,
            isComplete: { _ in false }
        )
        XCTAssertNil(lines)

        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let group = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        let gone = Date().addingTimeInterval(3)
        while kill(-group, 0) == 0, Date() < gone {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(kill(-group, 0), 0)
        XCTAssertEqual(errno, ESRCH)
    }

    /// The leader exits at once, leaving a member behind. A server that has
    /// answered is stopped with whatever it started.
    func testStopKillsGroupMembersAfterTheLeaderHasExited() async throws {
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("subprocess-\(UUID().uuidString).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let lines = await Subprocess.exchange(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo $$ > '\(pidFile.path)'; (trap \"\" TERM; sleep 30) & echo done"],
            input: Data(),
            isComplete: { $0.contains("done") }
        )
        XCTAssertEqual(lines, ["done"])

        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let group = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        let gone = Date().addingTimeInterval(3)
        while kill(-group, 0) == 0, Date() < gone {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotEqual(kill(-group, 0), 0, "A straggler outlived the stop")
    }

    func testRunPassesAnExplicitEnvironment() async {
        let output = await Subprocess.run(
            executablePath: "/bin/sh",
            arguments: ["-c", "echo \"${FUMES_A-unset}${FUMES_B-unset}\""],
            environment: ["FUMES_A": "a"]
        )
        XCTAssertEqual(output, "aunset")
    }

    func testAWorldWritableExecutableIsNotTrusted() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("tool-\(UUID().uuidString)").path
        try "#!/bin/sh\n".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }

        chmod(path, 0o755)
        XCTAssertEqual(Subprocess.firstExecutable(among: [path]), path)
        chmod(path, 0o757)
        XCTAssertNil(Subprocess.firstExecutable(among: [path]))
        chmod(path, 0o775)
        XCTAssertNil(Subprocess.firstExecutable(among: [path]))
    }
}
