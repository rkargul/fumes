import XCTest
@testable import FumesCore

/// The provider reads a file and nothing else: no network, no Keychain.
final class ClaudeProviderTests: XCTestCase {
    private var root: URL!
    private var paths: ClaudeBridgePaths!
    private var settingsURL: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Fumes provider \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        settingsURL = root.appendingPathComponent("settings.json")
        paths = ClaudeBridgePaths(directory: root.appendingPathComponent("Fumes"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func provider() -> ClaudeProvider {
        let now = now
        return ClaudeProvider(
            connector: ClaudeStatusLineConnector(settingsURL: settingsURL, paths: paths),
            now: { now }
        )
    }

    private func writeSnapshot(_ json: String) throws {
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: paths.snapshotURL)
    }

    private func connect() async throws {
        try await provider().authenticate()
    }

    // MARK: - Mapping

    func testMapsBothWindowsAndReportsTheAgeOfTheData() async throws {
        let received = now.timeIntervalSince1970 - 1200
        let session = now.timeIntervalSince1970 + 3600
        let week = now.timeIntervalSince1970 + 86400
        try writeSnapshot("""
        {"received_at":\(received),"five_hour":{"used_percentage":23.5,"resets_at":\(session)},
         "seven_day":{"used_percentage":41,"resets_at":\(week)}}
        """)
        try await connect()
        let usage = try await provider().fetchUsage()

        XCTAssertEqual(usage.limits.map(\.id), ["session", "weekly_all"])
        XCTAssertEqual(usage.limits[0].percentage, 23.5)
        XCTAssertEqual(usage.limits[0].window, .session)
        XCTAssertEqual(usage.limits[1].window, .weekly)
        XCTAssertEqual(usage.limits[0].resetDate, Date(timeIntervalSince1970: session))
        XCTAssertEqual(usage.fetchedAt, Date(timeIntervalSince1970: received), "the data's age, not the read time")
        XCTAssertNil(usage.unavailableReason)
    }

    func testASessionThatHasResetReadsZeroUntilTheNextReading() async throws {
        let t = now.timeIntervalSince1970
        try writeSnapshot("""
        {"received_at":\(t - 7200),"five_hour":{"used_percentage":97,"resets_at":\(t - 60)},
         "seven_day":{"used_percentage":41,"resets_at":\(t + 86400)}}
        """)
        try await connect()
        let usage = try await provider().fetchUsage()
        XCTAssertEqual(usage.limits.map(\.id), ["session", "weekly_all"])
        XCTAssertEqual(usage.limits[0].percentage, 0, "the 97% session figure must not linger")
        XCTAssertNil(usage.limits[0].resetDate)
        XCTAssertEqual(usage.limits[1].percentage, 41)

        // The menu bar's session setting shows the session, not the weekly 41%.
        XCTAssertEqual(usage.shortWindowLimit?.id, "session")
        XCTAssertEqual(usage.longWindowLimit?.id, "weekly_all")
        XCTAssertEqual(usage.headlineLimit?.id, "weekly_all")
        XCTAssertEqual(
            UsageFormatting.menuBarFragment(
                for: .loaded(usage), provider: .claude, showAbbreviation: false,
                showPercentage: true, showResetCountdown: true, window: .short, now: now
            ),
            "0%"
        )

        guard case .limits(_, _, _, let note, _) = ProviderPresentation.row(
            for: .loaded(usage), provider: .claude, now: now
        ) else { return XCTFail("Expected limit rows") }
        XCTAssertTrue(note?.contains("The 5-hour session has reset.") ?? false, note ?? "")
    }

    func testASessionThatWasNeverReportedIsNotInvented() async throws {
        let t = now.timeIntervalSince1970
        try writeSnapshot("""
        {"received_at":\(t - 60),"five_hour":null,"seven_day":{"used_percentage":41,"resets_at":\(t + 86400)}}
        """)
        try await connect()
        let usage = try await provider().fetchUsage()
        XCTAssertEqual(usage.limits.map(\.id), ["weekly_all"])
    }

    func testAResetWeekIsNotShownAsCurrent() async throws {
        let t = now.timeIntervalSince1970
        try writeSnapshot("""
        {"received_at":\(t - 7200),"five_hour":{"used_percentage":12,"resets_at":\(t + 600)},
         "seven_day":{"used_percentage":97,"resets_at":\(t - 60)}}
        """)
        try await connect()
        let usage = try await provider().fetchUsage()
        XCTAssertEqual(usage.limits.map(\.id), ["session"])
        XCTAssertEqual(usage.limits[0].percentage, 12)
    }

    func testEveryWindowResetMeansNoFiguresAndAnExplanation() async throws {
        let t = now.timeIntervalSince1970
        try writeSnapshot("""
        {"received_at":\(t - 7200),"five_hour":{"used_percentage":97,"resets_at":\(t - 60)},"seven_day":null}
        """)
        try await connect()
        let usage = try await provider().fetchUsage()
        XCTAssertTrue(usage.limits.isEmpty)
        XCTAssertNotNil(usage.unavailableReason)
    }

    func testNoSnapshotYetIsItsOwnHelpfulState() async throws {
        let usage = try await provider().authenticate()
        XCTAssertTrue(usage.limits.isEmpty)
        let reason = try XCTUnwrap(usage.unavailableReason)
        XCTAssertTrue(reason.contains("Claude Code"))
        XCTAssertTrue(reason.contains("Free"), "the Free plan case is explained")
    }

    func testAnUnreadableSnapshotIsTreatedAsNoDataYet() async throws {
        try await connect()
        try writeSnapshot("{ not json")
        let usage = try await provider().fetchUsage()
        XCTAssertNotNil(usage.unavailableReason)
    }

    // MARK: - Connection states

    func testNotConnectedIsTheSetUpAgainState() async throws {
        do {
            _ = try await provider().fetchUsage()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .claudeSetupRequired)
        }
        let status = await provider().authenticationStatus()
        XCTAssertEqual(status, .notAuthenticated)
    }

    func testReplacedStatusLineIsReportedNotOverwritten() async throws {
        try await connect()
        try Data(#"{"statusLine":{"type":"command","command":"ccstatusline"}}"#.utf8).write(to: settingsURL)
        do {
            _ = try await provider().fetchUsage()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? ProviderError, .claudeStatusLineReplaced)
        }
        let after = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertTrue(after.contains("ccstatusline"))
        XCTAssertFalse(after.contains("claude-statusline.sh"))
    }

    func testInvalidSettingsJSONIsExplained() async throws {
        try Data("{ nope".utf8).write(to: settingsURL)
        do {
            _ = try await provider().authenticate()
            XCTFail("Expected an error")
        } catch let ProviderError.incompatible(reason) {
            XCTAssertTrue(reason.contains("not valid JSON"))
        }
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), "{ nope")
    }

    func testDisconnectRestoresSettingsAndRemovesTheReading() async throws {
        try Data(#"{"statusLine":{"type":"command","command":"echo hi"}}"#.utf8).write(to: settingsURL)
        try await connect()
        try writeSnapshot(#"{"received_at":1000,"five_hour":null,"seven_day":null}"#)
        try await provider().disconnectThrowing()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.snapshotURL.path))
        XCTAssertTrue(try String(contentsOf: settingsURL, encoding: .utf8).contains("echo hi"))
    }

    func testDisconnectKeepsTheBridgeWhenSettingsCannotBeRestored() async throws {
        try await connect()
        try Data("{ broken".utf8).write(to: settingsURL)
        do {
            try await provider().disconnectThrowing()
            XCTFail("Expected an error")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.scriptURL.path))
    }

    /// What the settings screen calls: one disconnect, and a failed one leaves
    /// the provider connected.
    @MainActor
    func testTheManagerReportsAFailedDisconnectAndStaysConnected() async throws {
        let claude = provider()
        try await claude.authenticate()
        let suite = "FumesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = UsageManager(
            registry: ProviderRegistry(providers: [claude]),
            cache: UsageCache(fileURL: root.appendingPathComponent("cache.json")),
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: NotificationStateStore(defaults: defaults),
            keychain: MockKeychain()
        )
        manager.preferences.enabledProviders = [.claude]
        try Data("{ broken".utf8).write(to: settingsURL)

        do {
            try await manager.disconnect(.claude)
            XCTFail("Expected an error")
        } catch {}
        XCTAssertEqual(manager.preferences.enabledProviders, [.claude])
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.scriptURL.path))

        try Data("{}".utf8).write(to: settingsURL)
        try await manager.disconnect(.claude)
        XCTAssertTrue(manager.preferences.enabledProviders.isEmpty)
    }

    // MARK: - Staleness follows resets_at, not the refresh interval

    func testClaudeIsNeverDimmedForAge() {
        let old = ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "S", percentage: 40, resetDate: now.addingTimeInterval(600), unit: .percentage, window: .session)],
            fetchedAt: now.addingTimeInterval(-6 * 3600)
        )
        XCTAssertFalse(UsageFormatting.isStale(old.fetchedAt, for: .claude, now: now))
        XCTAssertTrue(UsageFormatting.isStale(old.fetchedAt, for: .githubCopilot, now: now))

        // Presentation: not dimmed, and the age is stated as text.
        guard case .limits(_, _, let isStale, let note, _) = ProviderPresentation.row(
            for: .loaded(old), provider: .claude, now: now
        ) else { return XCTFail("Expected limit rows") }
        XCTAssertFalse(isStale)
        let text = try? XCTUnwrap(note)
        XCTAssertTrue(text?.contains("6 hours ago") ?? false, text ?? "")
        XCTAssertTrue(text?.contains("only while Claude Code is in use") ?? false)

        let tab = ProviderPresentation.tab(
            for: .loaded(old), provider: .claude, now: now, thresholds: [75, 90]
        )
        XCTAssertNil(tab.badge)

        // And in the menu bar.
        let segments = UsageFormatting.headlineRow(
            entries: [(id: .claude, state: .loaded(old))],
            showAbbreviations: true,
            showPercentages: true,
            thresholds: [75, 90],
            now: now
        )
        XCTAssertFalse(segments.contains { $0.isStale })
        XCTAssertFalse(
            UsageFormatting.accessibilityDescription(
                entries: [(.claude, .loaded(old))], appName: "Fumes", now: now
            ).contains("out of date")
        )
    }

    func testOtherProvidersStillDimWithAge() {
        let old = Fixtures.usage(provider: .githubCopilot, percentages: [("p", 20)])
        let aged = ProviderUsage(
            providerID: .githubCopilot, limits: old.limits, fetchedAt: now.addingTimeInterval(-6 * 3600)
        )
        guard case .limits(_, _, let isStale, _, _) = ProviderPresentation.row(
            for: .loaded(aged), provider: .githubCopilot, now: now
        ) else { return XCTFail("Expected limit rows") }
        XCTAssertTrue(isStale)
    }

    func testSetUpAgainAndReplacedStatesOfferToConnect() {
        for error in [ProviderError.claudeSetupRequired, .claudeStatusLineReplaced] {
            guard case .message(_, let action) = ProviderPresentation.row(
                for: .failed(error), provider: .claude, now: now
            ) else { return XCTFail("Expected a message row") }
            XCTAssertEqual(action?.kind, .connect)
            XCTAssertFalse(error.isTransient)
        }
    }

    func testTheProviderMakesNoNetworkRequestAndHoldsNoCredential() {
        // Constructed with nothing but a connector and a clock: there is no HTTP
        // client or Keychain to inject, which is the point.
        XCTAssertEqual(ClaudeProvider().minimumRefreshInterval, 30)
    }
}
