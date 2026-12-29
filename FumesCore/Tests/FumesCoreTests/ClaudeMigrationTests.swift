import XCTest
@testable import FumesCore

/// Somebody who had Claude working through Claude Code's sign-in must not see a
/// Keychain dialog after updating, must not see numbers from the old mechanism,
/// and must be told plainly to set Claude up again.
@MainActor
final class ClaudeMigrationTests: XCTestCase {
    private let legacyService = "com.fumes.claude-token"
    // Constants rather than vars assigned in setUp: setUp/tearDown are
    // nonisolated, and older Swift (6.1, as on CI) refuses to let them touch a
    // @MainActor class's mutable state. Sendable `let`s are readable from there,
    // and XCTest makes a fresh instance per test, so each test still gets its own.
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("Fumes migration \(UUID().uuidString)", isDirectory: true)
    private let defaultsName = "ClaudeMigrationTests.\(UUID().uuidString)"
    private var paths: ClaudeBridgePaths {
        ClaudeBridgePaths(directory: root.appendingPathComponent("Fumes"))
    }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults(suiteName: defaultsName)?.removePersistentDomain(forName: defaultsName)
    }

    private struct Rig {
        let manager: UsageManager
        let cache: UsageCache
        let keychain: MockKeychain
        let provider: ClaudeProvider
    }

    private func makeRig(keychain: MockKeychain, enabled: Bool = true) async throws -> Rig {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        let provider = ClaudeProvider(
            connector: ClaudeStatusLineConnector(
                settingsURL: root.appendingPathComponent("settings.json"), paths: paths
            )
        )
        let cache = UsageCache(fileURL: root.appendingPathComponent("usage-cache.json"))
        let manager = UsageManager(
            registry: ProviderRegistry(providers: [provider]),
            cache: cache,
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: NotificationStateStore(defaults: defaults),
            keychain: keychain
        )
        manager.preferences.enabledProviders = enabled ? [.claude] : []
        await cache.load()
        return Rig(manager: manager, cache: cache, keychain: keychain, provider: provider)
    }

    private var oldOAuthUsage: ProviderUsage {
        ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "5-hour session", percentage: 88, unit: .percentage, window: .session)],
            fetchedAt: Date().addingTimeInterval(-86400),
            planName: "Claude Max"
        )
    }

    // MARK: - Watching the file

    /// The real script writes twice within the provider's minimum interval, with
    /// refreshing on Manual, and both readings appear.
    func testFiguresAppearAsSoonAsClaudeCodeWritesThem() async throws {
        let rig = try await makeRig(keychain: MockKeychain(storage: [:]))
        rig.manager.preferences.refreshInterval = .manual
        _ = try await rig.provider.authenticate()
        rig.manager.watchClaude()
        defer { rig.manager.stop() }

        for used in [40.0, 41.0] {
            let resets = Int(Date().timeIntervalSince1970) + 3600
            let process = Process(), input = Pipe()
            process.executableURL = paths.scriptURL
            process.standardInput = input
            try process.run()
            input.fileHandleForWriting.write(Data("{\"rate_limits\":{\"five_hour\":{\"used_percentage\":\(used),\"resets_at\":\(resets)}}}".utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()

            let deadline = Date().addingTimeInterval(5)
            while rig.manager.states[.claude]?.usage?.limits.first?.percentage != used, Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(rig.manager.states[.claude]?.usage?.limits.first?.percentage, used)
        }
    }

    /// With refreshing on Manual and Claude Code idle, nothing else reads the
    /// file again when the session resets.
    func testTheSessionReadsZeroAsSoonAsItResets() async throws {
        let rig = try await makeRig(keychain: MockKeychain(storage: [:]))
        rig.manager.preferences.refreshInterval = .manual
        try await rig.manager.connect(.claude)
        defer { rig.manager.stop() }

        let now = Date().timeIntervalSince1970
        try Data(#"{"received_at":\#(now),"five_hour":{"used_percentage":97,"resets_at":\#(now + 1)},"seven_day":{"used_percentage":41,"resets_at":\#(now + 86400)}}"#.utf8)
            .write(to: paths.snapshotURL, options: .atomic)
        await rig.manager.refresh(.claude)
        XCTAssertEqual(rig.manager.states[.claude]?.usage?.shortWindowLimit?.percentage, 97)

        let deadline = Date().addingTimeInterval(5)
        while rig.manager.states[.claude]?.usage?.shortWindowLimit?.percentage != 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(rig.manager.states[.claude]?.usage?.shortWindowLimit?.percentage, 0)
    }

    /// Deleting Fumes' folder by hand and connecting again must not end the live figures.
    func testConnectingAgainWatchesANewFolder() async throws {
        let rig = try await makeRig(keychain: MockKeychain(storage: [:]))
        rig.manager.preferences.refreshInterval = .manual
        try await rig.manager.connect(.claude)
        rig.manager.watchClaude()
        defer { rig.manager.stop() }
        try FileManager.default.removeItem(at: paths.directory)
        try await rig.manager.connect(.claude)

        let resets = Int(Date().timeIntervalSince1970) + 3600
        try Data(#"{"received_at":\#(resets - 3600),"five_hour":{"used_percentage":37,"resets_at":\#(resets)},"seven_day":null}"#.utf8)
            .write(to: paths.snapshotURL, options: .atomic)
        let deadline = Date().addingTimeInterval(5)
        while rig.manager.states[.claude]?.usage?.limits.first?.percentage != 37, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(rig.manager.states[.claude]?.usage?.limits.first?.percentage, 37)
    }

    // MARK: - The old token copy

    func testTheOldTokenCopyIsDeletedSilentlyAndNeverRead() async throws {
        let keychain = MockKeychain(storage: [
            legacyService: Data("sk-ant-oat01-old".utf8),
            "Claude Code-credentials": Data("claude code's own".utf8)
        ])
        let rig = try await makeRig(keychain: keychain)

        await rig.manager.migrateClaude()

        XCTAssertFalse(keychain.storedServices.contains(legacyService))
        XCTAssertEqual(keychain.deletes.map(\.service), [legacyService])
        XCTAssertEqual(keychain.deletes.map(\.allowingPrompt), [false], "a launch must never allow a dialog")
        XCTAssertFalse(rig.manager.hasLegacyClaudeToken)
        XCTAssertTrue(keychain.readAttempts.isEmpty, "no Keychain item is ever read")
        XCTAssertTrue(
            keychain.storedServices.contains("Claude Code-credentials"),
            "Claude Code's own item is not ours to touch"
        )
    }

    func testWhenTheSilentDeleteWouldPromptItIsLeftForTheUserToChoose() async throws {
        let keychain = MockKeychain(storage: [legacyService: Data("sk-ant-oat01-old".utf8)])
        keychain.deleteRequiresPrompt = true
        let rig = try await makeRig(keychain: keychain)

        await rig.manager.migrateClaude()

        XCTAssertTrue(rig.manager.hasLegacyClaudeToken, "flagged so Privacy can offer the button")
        XCTAssertTrue(keychain.storedServices.contains(legacyService), "nothing deleted without consent")
        XCTAssertEqual(keychain.deletes.map(\.allowingPrompt), [false])
        XCTAssertTrue(keychain.readAttempts.isEmpty)

        // The user presses "Remove old Claude token".
        try await rig.manager.removeLegacyClaudeToken()

        XCTAssertFalse(keychain.storedServices.contains(legacyService))
        XCTAssertEqual(keychain.deletes.last?.allowingPrompt, true)
        XCTAssertFalse(rig.manager.hasLegacyClaudeToken)
    }

    func testNothingToRemoveIsASilentSuccessWithNoButton() async throws {
        let keychain = MockKeychain()
        let rig = try await makeRig(keychain: keychain)
        await rig.manager.migrateClaude()
        XCTAssertEqual(keychain.deletes.map(\.allowingPrompt), [false])
        XCTAssertFalse(rig.manager.hasLegacyClaudeToken)
        XCTAssertTrue(keychain.readAttempts.isEmpty)
    }

    func testAFailingRemovalKeepsTheButtonAvailable() async throws {
        let keychain = MockKeychain(storage: [legacyService: Data("x".utf8)])
        keychain.deleteRequiresPrompt = true
        let rig = try await makeRig(keychain: keychain)
        await rig.manager.migrateClaude()
        XCTAssertTrue(rig.manager.hasLegacyClaudeToken)
    }

    // MARK: - Cached numbers and the set-up-again state

    func testNumbersCachedFromTheOldSourceAreCleared() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        await rig.cache.store(oldOAuthUsage)
        await rig.cache.store(Fixtures.usage(provider: .githubCopilot, percentages: [("p", 5)]))

        await rig.manager.migrateClaude()

        let claude = await rig.cache.usage(for: .claude)
        let copilot = await rig.cache.usage(for: .githubCopilot)
        XCTAssertNil(claude)
        XCTAssertNotNil(copilot, "other providers' cache is untouched")
        let onDisk = try String(contentsOf: root.appendingPathComponent("usage-cache.json"), encoding: .utf8)
        XCTAssertFalse(onDisk.contains("Claude Max"))
    }

    func testCacheFromTheStatusLineSourceIsKept() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        try await rig.provider.authenticate()
        await rig.cache.store(oldOAuthUsage)

        await rig.manager.migrateClaude()

        let kept = await rig.cache.usage(for: .claude)
        XCTAssertNotNil(kept)
    }

    func testAnOAuthEraUserSeesSetUpAgainAndStaysEnabled() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        await rig.cache.store(oldOAuthUsage)

        await rig.manager.migrateClaude()
        await rig.manager.refresh(.claude, trigger: .manual)

        XCTAssertTrue(rig.manager.preferences.enabledProviders.contains(.claude))
        XCTAssertEqual(rig.manager.states[.claude], .failed(.claudeSetupRequired))
        XCTAssertNil(rig.manager.states[.claude]?.usage, "no figure from the old source is shown")
    }

    func testSettingUpAgainRecovers() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        await rig.manager.migrateClaude()
        try await rig.manager.connect(.claude)

        let state = try XCTUnwrap(rig.manager.states[.claude])
        XCTAssertNil(state.error)
        XCTAssertNotNil(state.usage?.unavailableReason, "connected, waiting for Claude Code's first reading")
        XCTAssertTrue(rig.manager.preferences.enabledProviders.contains(.claude))
    }

    func testMigrationNeverReadsAnyKeychainItem() async throws {
        let keychain = MockKeychain(storage: [
            "Claude Code-credentials": Data("x".utf8), "Claude Code-credentials-abc": Data("y".utf8)
        ])
        let rig = try await makeRig(keychain: keychain)
        await rig.manager.migrateClaude()
        await rig.manager.refresh(.claude, trigger: .manual)
        XCTAssertTrue(keychain.readAttempts.isEmpty)
        XCTAssertEqual(keychain.deletes.map(\.service), [legacyService], "only our own item is ever deleted")
        XCTAssertEqual(keychain.storedServices.count, 2)
    }

    // MARK: - A disconnect that fails

    /// Claude stays connected when settings.json cannot be restored, so it must
    /// not read as "Not connected" with its figures gone.
    func testAFailedDisconnectKeepsShowingTheFigures() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        try await rig.manager.connect(.claude)
        let now = Date().timeIntervalSince1970
        try Data("""
        {"received_at":\(Int(now)),"five_hour":{"used_percentage":42,"resets_at":\(Int(now) + 3600)},"seven_day":null}
        """.utf8).write(to: paths.snapshotURL)
        await rig.manager.refresh(.claude, trigger: .manual)
        XCTAssertEqual(rig.manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        try Data("not json".utf8).write(to: root.appendingPathComponent("settings.json"))

        do {
            try await rig.manager.disconnect(.claude)
            XCTFail("Expected the disconnect to fail")
        } catch {}

        XCTAssertTrue(rig.manager.preferences.enabledProviders.contains(.claude))
        XCTAssertEqual(rig.manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        guard case .incompatible = rig.manager.states[.claude]?.error else {
            return XCTFail("Got \(String(describing: rig.manager.states[.claude]))")
        }
    }

    // MARK: - Preferences still decode

    func testAnOAuthEraPreferencesBlobStillDecodesWithItsConnections() throws {
        let blob = """
        {"enabledProviders":["claude","github_copilot"],"claudeRiskAcknowledged":true,
         "hasCompletedFirstRun":true,"refreshIntervalRaw":900,"menuBarProviders":["claude"]}
        """
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data(blob.utf8))
        XCTAssertEqual(prefs.enabledProviders, [.claude, .githubCopilot])
        XCTAssertTrue(prefs.hasCompletedFirstRun)
        XCTAssertEqual(prefs.refreshIntervalRaw, 900)
        XCTAssertEqual(prefs.menuBarProviders, [.claude])
        // And the removed key is not written back.
        let again = String(decoding: try JSONEncoder().encode(prefs), as: UTF8.self)
        XCTAssertFalse(again.contains("claudeRiskAcknowledged"))
    }

    func testTheBridgeSurvivesResettingDisplaySettingsAndClearingTheCache() async throws {
        let rig = try await makeRig(keychain: MockKeychain())
        try await rig.provider.authenticate()
        var preferences = rig.manager.preferences
        preferences.resetDisplaySettings()
        rig.manager.preferences = preferences
        await rig.cache.remove(.claude)
        await rig.manager.migrateClaude()
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: paths.scriptURL.path))
    }
}
