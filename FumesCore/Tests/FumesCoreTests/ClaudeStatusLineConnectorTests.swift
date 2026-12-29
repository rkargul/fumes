import XCTest
@testable import FumesCore

/// All against temp files. The real ~/.claude/settings.json is never touched.
final class ClaudeStatusLineConnectorTests: XCTestCase {
    private var root: URL!
    private var settingsURL: URL!
    private var paths: ClaudeBridgePaths!

    override func setUpWithError() throws {
        // A space and a quote in the path, as Application Support has a space.
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Fumes conn's \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        settingsURL = root.appendingPathComponent("claude/settings.json")
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        paths = ClaudeBridgePaths(directory: root.appendingPathComponent("Application Support/Fumes"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func connector() -> ClaudeStatusLineConnector {
        ClaudeStatusLineConnector(settingsURL: settingsURL, paths: paths)
    }

    private func write(_ json: String) throws {
        try Data(json.utf8).write(to: settingsURL)
    }

    private func settings() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
    }

    private func statusLine() throws -> [String: Any]? {
        try settings()["statusLine"] as? [String: Any]
    }

    // MARK: - Connect

    func testConnectWithNoSettingsFileCreatesOne() throws {
        XCTAssertEqual(connector().state(), .notConnected)
        try connector().connect()
        let line = try XCTUnwrap(statusLine())
        XCTAssertEqual(line["type"] as? String, "command")
        XCTAssertEqual(line["command"] as? String, ClaudeBridge.command(for: paths))
        XCTAssertEqual(connector().state(), .connected)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.originalCommandURL.path))
        let mode = try FileManager.default.attributesOfItem(atPath: settingsURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    func testConnectWithoutStatusLinePreservesEveryOtherKey() throws {
        try write("""
        {"model":"opus","permissions":{"allow":["Bash(ls:*)"],"deny":[]},"env":{"A":"1/2"},"n":3,"flag":true,"list":[1,2.5,null]}
        """)
        try connector().connect()
        let after = try settings()
        XCTAssertEqual(after["model"] as? String, "opus")
        XCTAssertEqual((after["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash(ls:*)"])
        XCTAssertEqual((after["env"] as? [String: String])?["A"], "1/2", "slashes are not escaped")
        XCTAssertEqual(after["n"] as? Int, 3)
        XCTAssertEqual(after["flag"] as? Bool, true)
        XCTAssertEqual((after["list"] as? [Any])?.count, 3)
        XCTAssertNotNil(after["statusLine"])
    }

    func testExistingStatusLineIsChainedAndItsOtherKeysKept() throws {
        try write("""
        {"statusLine":{"type":"command","command":"~/bin/my line.sh --x","padding":2,"refreshInterval":30},"other":1}
        """)
        let preview = try connector().preview()
        XCTAssertEqual(preview.chainedCommand, "~/bin/my line.sh --x")
        XCTAssertTrue(preview.statusLineJSON.contains("refreshInterval"))

        try connector().connect()
        let line = try XCTUnwrap(statusLine())
        XCTAssertEqual(line["command"] as? String, ClaudeBridge.command(for: paths))
        XCTAssertEqual(line["padding"] as? Int, 2)
        XCTAssertEqual(line["refreshInterval"] as? Int, 30)
        XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "~/bin/my line.sh --x")
        XCTAssertEqual(try settings()["other"] as? Int, 1)
    }

    func testPreviewMatchesWhatIsWritten() throws {
        try write(#"{"a":1}"#)
        let preview = try connector().preview()
        XCTAssertEqual(preview.settingsPath, settingsURL.path)
        try connector().connect()
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preview.statusLineJSON.utf8)) as? [String: Any])
        XCTAssertEqual(
            (expected["statusLine"] as? [String: Any])?["command"] as? String,
            try statusLine()?["command"] as? String
        )
    }

    func testInvalidJSONIsRefusedAndLeftAlone() throws {
        let broken = "{ \"model\": \"opus\", // comment\n"
        try write(broken)
        XCTAssertThrowsError(try connector().connect()) {
            XCTAssertEqual($0 as? ClaudeConnectError, .settingsNotValidJSON)
        }
        XCTAssertThrowsError(try connector().preview())
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), broken)
        XCTAssertTrue(connector().backupURLs().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
        XCTAssertEqual(connector().state(), .settingsUnreadable)
    }

    func testFailedReconnectKeepsABridgeThatWasAlreadyThere() throws {
        try write(#"{"statusLine":{"type":"command","command":"~/mine.sh"}}"#)
        try connector().connect()
        let connected = try Data(contentsOf: settingsURL)

        try write("{ broken")
        XCTAssertThrowsError(try connector().connect())
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))

        // Once the file is fixed, the original status line is still known.
        try connected.write(to: settingsURL)
        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, "~/mine.sh")
    }

    func testNonObjectJSONIsRefused() throws {
        try write("[1,2,3]")
        XCTAssertThrowsError(try connector().connect())
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), "[1,2,3]")
    }

    func testNonCommandStatusLineIsRefused() throws {
        try write(#"{"statusLine":"just a string"}"#)
        XCTAssertThrowsError(try connector().connect()) {
            XCTAssertEqual($0 as? ClaudeConnectError, .existingStatusLineUnsupported)
        }
        try write(#"{"statusLine":{"type":"static","text":"hi"}}"#)
        XCTAssertThrowsError(try connector().connect())
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
    }

    func testConnectingTwiceChangesNothingTheSecondTime() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo hi"}}"#)
        try connector().connect()
        let first = try Data(contentsOf: settingsURL)
        try connector().connect()
        XCTAssertEqual(try Data(contentsOf: settingsURL), first)
        XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "echo hi")
    }

    // MARK: - Disconnect

    func testDisconnectRestoresTheOriginalStatusLineExactly() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo hi","padding":1},"k":"v"}"#)
        try connector().connect()
        try connector().disconnect()
        let line = try XCTUnwrap(statusLine())
        XCTAssertEqual(line["command"] as? String, "echo hi")
        XCTAssertEqual(line["padding"] as? Int, 1)
        XCTAssertEqual(try settings()["k"] as? String, "v")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
        XCTAssertEqual(connector().state(), .notConnected)
    }

    func testDisconnectRemovesOursWhenThereWasNoOriginal() throws {
        try write(#"{"k":"v"}"#)
        try connector().connect()
        try connector().disconnect()
        XCTAssertNil(try settings()["statusLine"])
        XCTAssertEqual(try settings()["k"] as? String, "v")
    }

    func testDisconnectDeletesTheSnapshot() throws {
        try connector().connect()
        try Data(#"{"received_at":1000}"#.utf8).write(to: paths.snapshotURL)
        try connector().disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.snapshotURL.path))
    }

    // MARK: - Replaced by someone else

    func testReplacementIsDetectedAndNotOverwritten() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#)
        try connector().connect()
        try write(#"{"statusLine":{"type":"command","command":"ccstatusline"}}"#)
        XCTAssertEqual(connector().state(), .replaced(current: "ccstatusline"))

        // Disconnecting must not clobber their choice.
        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, "ccstatusline")
        XCTAssertEqual(connector().state(), .notConnected)
    }

    func testReplacedByRemovalIsDetected() throws {
        try connector().connect()
        try write("{}")
        XCTAssertEqual(connector().state(), .replaced(current: nil))
    }

    func testReconnectAfterReplacementChainsTheNewOne() throws {
        try connector().connect()
        try write(#"{"statusLine":{"type":"command","command":"ccstatusline"}}"#)
        try connector().connect()
        XCTAssertEqual(connector().state(), .connected)
        XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "ccstatusline")
        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, "ccstatusline")
    }

    func testUnquotedFormOfOurCommandCountsAsConnected() throws {
        try connector().connect()
        try write(#"{"statusLine":{"type":"command","command":"\#(paths.scriptURL.path)"}}"#)
        XCTAssertEqual(connector().state(), .connected)
    }

    // MARK: - Concurrent writers and backups

    func testBackupHoldsThePreviousBytes() throws {
        let original = #"{"keep":"me"}"#
        try write(original)
        try connector().connect()
        let backups = connector().backupURLs()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: backups[0], encoding: .utf8), original)
    }

    func testOnlyTheThreeNewestBackupsAreKept() throws {
        try write("{}")
        for _ in 0..<3 {
            try connector().connect()
            try connector().disconnect()
        }
        try connector().connect()
        XCTAssertEqual(connector().backupURLs().count, 3)
    }

    func testChangeDuringWriteIsRereadAndKept() throws {
        try write(#"{"a":1}"#)
        var connector = connector()
        let url = settingsURL!
        let fired = Counter()
        connector.beforeWriteCheck = {
            if fired.increment() == 1 {
                // Claude Code writes its own key at that moment.
                try? Data(#"{"a":1,"fromClaudeCode":true}"#.utf8).write(to: url)
            }
        }
        try connector.connect()
        let after = try settings()
        XCTAssertEqual(after["fromClaudeCode"] as? Bool, true, "the concurrent change survives")
        XCTAssertNotNil(after["statusLine"])
    }

    func testRepeatedChangeDuringWriteIsRefused() throws {
        try write(#"{"a":1}"#)
        var connector = connector()
        let url = settingsURL!
        let counter = Counter()
        connector.beforeWriteCheck = {
            let n = counter.increment()
            try? Data(#"{"a":\#(n + 1),"pad":"\#(String(repeating: "x", count: n))"}"#.utf8).write(to: url)
        }
        XCTAssertThrowsError(try connector.connect()) {
            XCTAssertEqual($0 as? ClaudeConnectError, .settingsChangedWhileWriting)
        }
        XCTAssertNil(try settings()["statusLine"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path), "no half-installed bridge")
    }

    func testSymlinkedSettingsFileKeepsItsLink() throws {
        let real = root.appendingPathComponent("dotfiles/settings.json")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"a":1}"#.utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: settingsURL, withDestinationURL: real)
        try connector().connect()
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: settingsURL.path))
        let data = try Data(contentsOf: real)
        XCTAssertNotNil((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["statusLine"])
    }

    // MARK: - Never chaining ourselves

    func testEverySpellingOfOurOwnCommandIsNotChained() throws {
        try connector().connect()
        let script = paths.scriptURL.path
        let link = root.appendingPathComponent("line")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: paths.scriptURL)
        let escaped = script.replacingOccurrences(of: " ", with: "\\ ")
            .replacingOccurrences(of: "'", with: "\\'")
        for command in [
            "/bin/bash \(ClaudeBridge.shellQuoted(script))", escaped, "\"\(script)\"",
            ClaudeBridge.shellQuoted(link.path), "FOO=1 exec \(ClaudeBridge.shellQuoted(link.path)) 2>&1",
            "bash -c \(ClaudeBridge.shellQuoted(ClaudeBridge.command(for: paths)))"
        ] {
            XCTAssertTrue(ClaudeBridge.recognizes(command, paths: paths), command)
            let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["command": command]])
            try data.write(to: settingsURL)
            XCTAssertNil(try connector().preview().chainedCommand, command)
        }
        for command in ["echo \(ClaudeBridge.shellQuoted(link.path))", "\(ClaudeBridge.command(for: paths)); echo more", "ccstatusline"] {
            XCTAssertFalse(ClaudeBridge.recognizes(command, paths: paths), command)
        }
    }

    func testReconnectingOverAWrapperKeepsTheSavedCommand() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#)
        try connector().connect()

        let wrapper = root.appendingPathComponent("wrapper.sh")
        try Data("\(ClaudeBridge.command(for: paths))\necho extra\n".utf8).write(to: wrapper)
        let quoted = ClaudeBridge.shellQuoted(wrapper.path)
        for command in [quoted, "\(ClaudeBridge.command(for: paths)); echo extra", "cat | /bin/sh \(quoted)"] {
            let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["command": command]])
            try data.write(to: settingsURL)
            XCTAssertThrowsError(try connector().connect(), command) {
                XCTAssertEqual($0 as? ClaudeConnectError, .statusLineRunsFumes)
            }
            XCTAssertThrowsError(try connector().preview(), command)
            XCTAssertEqual(try Data(contentsOf: settingsURL), data)
            XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "echo mine")
        }
    }

    func testDisconnectKeepsTheScriptAReplacementWrapperCalls() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#)
        try connector().connect()
        let command = "\(ClaudeBridge.command(for: paths)); echo extra"
        let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["command": command]])
        try data.write(to: settingsURL)

        try connector().disconnect()
        XCTAssertEqual(try Data(contentsOf: settingsURL), data)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
        XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "echo mine")
    }

    func testDisconnectRestoringAWrapperKeepsTheScriptButNotTheChain() throws {
        try connector().connect()
        let command = "\(ClaudeBridge.command(for: paths)); echo extra"
        let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["command": command]])
        try data.write(to: settingsURL)
        try connector().connect()

        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, command)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.originalCommandURL.path))
        XCTAssertEqual(connector().state(), .notConnected)
    }

    /// The second call sees "not connected", with the wrapper still in place.
    func testDisconnectingTwiceKeepsTheScriptAWrapperCalls() throws {
        try connector().connect()
        let command = "\(ClaudeBridge.command(for: paths)); echo extra"
        let data = try JSONSerialization.data(withJSONObject: ["statusLine": ["command": command]])
        try data.write(to: settingsURL)
        try connector().connect()

        try connector().disconnect()
        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, command)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
    }

    func testDisconnectingTwiceWithoutAWrapperRemovesEverything() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#)
        try connector().connect()

        try connector().disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
        try connector().disconnect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
        XCTAssertEqual(try statusLine()?["command"] as? String, "echo mine")
    }

    // MARK: - A missing or damaged record

    private let damagedRecords: [String?] = [
        nil, "", "{ not json", #"{"installedCommand":"x","original":"{ cut"}"#
    ]

    private func damageRecord(_ content: String?) throws {
        if let content {
            try Data(content.utf8).write(to: paths.recordURL)
        } else {
            try FileManager.default.removeItem(at: paths.recordURL)
        }
    }

    private func backups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: paths.backupDirectory.path)) ?? [])
            .compactMap { try? String(contentsOf: paths.backupDirectory.appendingPathComponent($0), encoding: .utf8) }
    }

    func testDisconnectWithoutAUsableRecordRestoresTheSavedCommand() throws {
        for damage in damagedRecords {
            try write(#"{"statusLine":{"type":"command","command":"echo mine","padding":3}}"#)
            try connector().connect()
            try damageRecord(damage)
            try connector().disconnect()
            XCTAssertEqual(try statusLine()?["command"] as? String, "echo mine", damage ?? "missing")
            XCTAssertEqual(try statusLine()?["padding"] as? Int, 3)
            XCTAssertTrue(backups().contains("echo mine"))
        }
    }

    func testDisconnectWithNothingToRestoreFromKeepsEverything() throws {
        for damage in damagedRecords {
            try write("{}")
            try connector().connect()
            try damageRecord(damage)
            let before = try Data(contentsOf: settingsURL)
            XCTAssertThrowsError(try connector().disconnect()) {
                XCTAssertEqual($0 as? ClaudeConnectError, .originalStatusLineUnknown)
            }
            XCTAssertEqual(try Data(contentsOf: settingsURL), before)
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
            try FileManager.default.removeItem(at: paths.bridgeDirectory)
        }
    }

    func testRepairWithoutAUsableRecordKeepsTheSavedCommand() throws {
        for damage in damagedRecords {
            try write(#"{"statusLine":{"type":"command","command":"echo mine"}}"#)
            try connector().connect()
            try damageRecord(damage)
            // What an app update does: the installed script is now out of date.
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: paths.scriptURL)
            XCTAssertTrue(connector().repairBridgeIfNeeded())
            XCTAssertEqual(
                try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "echo mine", damage ?? "missing"
            )
            try FileManager.default.removeItem(at: paths.bridgeDirectory)
        }
    }

    func testReconnectingBacksUpTheCommandAndRecordItOverwrites() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo first"}}"#)
        try connector().connect()
        try damageRecord("{ not json")
        try write(#"{"statusLine":{"type":"command","command":"echo second"}}"#)
        XCTAssertEqual(connector().state(), .replaced(current: "echo second"))
        try connector().connect()
        XCTAssertTrue(backups().contains("echo first"))
        XCTAssertTrue(backups().contains("{ not json"))
    }

    func testRecordRoundTrip() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo mine","padding":1}}"#)
        try connector().connect()
        let record = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.recordURL))
        XCTAssertNotNil((record as? [String: Any])?["original"])
        let mode = try FileManager.default.attributesOfItem(atPath: paths.recordURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try connector().disconnect()
        XCTAssertEqual(try statusLine()?["command"] as? String, "echo mine")
        XCTAssertEqual(try statusLine()?["padding"] as? Int, 1)
        XCTAssertTrue(backups().isEmpty, "a normal disconnect keeps no copy")
    }

    // MARK: - The bridge must outlive anything but a disconnect

    func testClearingTheReadingLeavesTheBridgeInPlace() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo hi"}}"#)
        try connector().connect()
        try Data(#"{"received_at":1000}"#.utf8).write(to: paths.snapshotURL)

        ClaudeSnapshotStore(paths: paths).delete()

        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.originalCommandURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.recordURL.path))
    }

    func testMissingBridgeIsRepairedWhileSettingsStillPointAtIt() throws {
        try write(#"{"statusLine":{"type":"command","command":"echo hi"}}"#)
        try connector().connect()
        // Somebody wipes the data folder by hand.
        try FileManager.default.removeItem(at: paths.scriptURL)
        try FileManager.default.removeItem(at: paths.originalCommandURL)

        XCTAssertTrue(connector().repairBridgeIfNeeded())
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
        XCTAssertEqual(try String(contentsOf: paths.originalCommandURL, encoding: .utf8), "echo hi")
        XCTAssertFalse(connector().repairBridgeIfNeeded(), "nothing to repair the second time")
    }

    func testRepairDoesNothingWhenNotConnected() throws {
        XCTAssertFalse(connector().repairBridgeIfNeeded())
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.bridgeDirectory.path))
    }

    func testStaleBridgeVersionIsRewritten() throws {
        try connector().connect()
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: paths.scriptURL)
        XCTAssertTrue(connector().repairBridgeIfNeeded())
        XCTAssertTrue(ClaudeBridge.isCurrent(paths: paths))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int { lock.withLock { value += 1; return value } }
}
