import XCTest
@testable import FumesCore

/// Tests for behavior that only exists once the manager wires the pieces
/// together. The tracker and the store were each correct in isolation while the
/// manager failed to connect them, which is exactly the gap these close.
@MainActor
final class UsageManagerTests: XCTestCase {

    /// Built per test rather than in setUp/tearDown: those overrides are
    /// nonisolated, so a @MainActor test class cannot touch its own stored
    /// properties from them. Older Swift versions reject it outright.
    private func makeDefaults() -> (defaults: UserDefaults, cleanup: () -> Void) {
        let name = "UsageManagerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    private func makeManager(
        provider: MockProvider,
        notificationState: NotificationStateStore,
        defaults: UserDefaults
    ) -> UsageManager {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let manager = UsageManager(
            registry: ProviderRegistry(providers: [provider]),
            cache: UsageCache(fileURL: directory.appendingPathComponent("cache.json")),
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: notificationState
        )
        manager.preferences.enabledProviders = [provider.id]
        return manager
    }

    // MARK: - Offline

    func testOfflineMarksOnlyProvidersThatNeedTheNetwork() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        for id in [ProviderID.claude, .codex] {
            let usage = Fixtures.usage(provider: id, percentages: [("session", 10)])
            let manager = UsageManager(
                registry: ProviderRegistry(providers: [MockProvider(id: id, result: .success(usage))]),
                cache: UsageCache(fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).json")),
                preferencesStore: PreferencesStore(defaults: defaults),
                networkMonitor: NetworkMonitor(initiallyOnline: false),
                notificationState: NotificationStateStore(defaults: defaults)
            )
            manager.preferences.enabledProviders = [id]
            await manager.refresh(id, trigger: .scheduled)
            XCTAssertEqual(manager.states[id]?.error, id == .claude ? nil : .networkUnavailable)
        }
    }

    /// The network drops and returns within a provider's minimum interval, and
    /// the popover was opened in between. Nothing is sent when it returns, but the
    /// figures are no longer offline.
    func testTheOfflineNoteGoesWhenTheNetworkReturnsInsideTheMinimumInterval() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let usage = Fixtures.usage(provider: .codex, percentages: [("codex:primary", 10)])
        let codex = MockProvider(id: .codex, result: .success(usage), minimumRefreshInterval: 300)
        let network = NetworkMonitor(initiallyOnline: true)
        let manager = UsageManager(
            registry: ProviderRegistry(providers: [codex]),
            cache: UsageCache(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).json")),
            preferencesStore: PreferencesStore(defaults: defaults),
            networkMonitor: network,
            notificationState: NotificationStateStore(defaults: defaults)
        )
        manager.preferences.enabledProviders = [.codex]
        await manager.refresh(.codex, trigger: .scheduled)

        network.update(online: false)
        await manager.refresh(.codex, trigger: .popoverOpened)
        XCTAssertEqual(manager.states[.codex], .stale(usage, error: .networkUnavailable))

        network.update(online: true)
        await manager.refresh(.codex, trigger: .networkRestored)

        XCTAssertEqual(manager.states[.codex], .loaded(usage))
        let fetches = await codex.fetchCount
        XCTAssertEqual(fetches, 1, "Still inside the floor")
    }

    // MARK: - Notification state persists across launches

    func testThresholdStateSurvivesRelaunch() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let store = NotificationStateStore(defaults: defaults)
        let usage = Fixtures.usage(
            percentages: [("session", 80)],
            resetDate: Date(timeIntervalSince1970: 1_900_000_000)
        )
        let provider = MockProvider(id: .claude, result: .success(usage))

        let first = makeManager(provider: provider, notificationState: store, defaults: defaults)
        var firstAlerts: [ThresholdAlert] = []
        first.notificationSink = { firstAlerts.append(contentsOf: $0) }
        await first.refresh(.claude, trigger: .manual)
        XCTAssertEqual(firstAlerts.count, 1, "First crossing should notify")

        // A second manager over the same store stands in for a relaunch.
        let second = makeManager(provider: provider, notificationState: store, defaults: defaults)
        var secondAlerts: [ThresholdAlert] = []
        second.notificationSink = { secondAlerts.append(contentsOf: $0) }
        await second.refresh(.claude, trigger: .manual)

        XCTAssertTrue(
            secondAlerts.isEmpty,
            "Relaunching must not replay a notification already delivered for this window"
        )
    }

    func testNewWindowNotifiesAgainAfterRelaunch() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let store = NotificationStateStore(defaults: defaults)
        let reset = Date(timeIntervalSince1970: 1_900_000_000)

        let first = makeManager(
            provider: MockProvider(
                id: .claude,
                result: .success(Fixtures.usage(percentages: [("session", 80)], resetDate: reset))
            ),
            notificationState: store,
            defaults: defaults
        )
        first.notificationSink = { _ in }
        await first.refresh(.claude, trigger: .manual)

        // Same usage, next window.
        let second = makeManager(
            provider: MockProvider(
                id: .claude,
                result: .success(Fixtures.usage(
                    percentages: [("session", 80)],
                    resetDate: reset.addingTimeInterval(5 * 3600)
                ))
            ),
            notificationState: store,
            defaults: defaults
        )
        var alerts: [ThresholdAlert] = []
        second.notificationSink = { alerts.append(contentsOf: $0) }
        await second.refresh(.claude, trigger: .manual)

        XCTAssertEqual(alerts.count, 1, "A fresh window is eligible again")
    }

    func testNotificationsDisabledSuppressesDelivery() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let provider = MockProvider(
            id: .claude,
            result: .success(Fixtures.usage(percentages: [("session", 95)]))
        )
        let manager = makeManager(
            provider: provider,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.preferences.notificationsEnabled = false

        var alerts: [ThresholdAlert] = []
        manager.notificationSink = { alerts.append(contentsOf: $0) }
        await manager.refresh(.claude, trigger: .manual)

        XCTAssertTrue(alerts.isEmpty)
    }

    // MARK: - Turning notifications on requests authorization

    func testEnablingNotificationsRequestsAuthorization() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(Fixtures.usage(percentages: []))),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.preferences.notificationsEnabled = false

        var requested = 0
        manager.notificationAuthorizationHandler = { requested += 1 }

        manager.preferences.notificationsEnabled = true
        // The handler is dispatched, so yield before asserting.
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(requested, 1, "Enabling after launch must request authorization")
    }

    func testUnrelatedPreferenceChangeDoesNotRequestAuthorization() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(Fixtures.usage(percentages: []))),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        var requested = 0
        manager.notificationAuthorizationHandler = { requested += 1 }

        manager.preferences.showPercentages.toggle()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(requested, 0)
    }

    // MARK: - Preference writes must not disturb provider state

    /// Toggling something cosmetic used to reset every provider's state and
    /// discard its cache, which could wipe a provider mid-connect.
    func testUnrelatedPreferenceChangePreservesLoadedState() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let usage = Fixtures.usage(percentages: [("session", 42)])
        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(usage)),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.notificationSink = { _ in }
        await manager.refresh(.claude, trigger: .manual)
        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)

        manager.preferences.showProviderDots.toggle()
        manager.preferences.thresholds = [60]
        manager.preferences.refreshIntervalRaw = RefreshInterval.fifteenMinutes.rawValue

        XCTAssertEqual(
            manager.states[.claude]?.usage?.limits.first?.percentage, 42,
            "Cosmetic preference changes must not disturb a loaded provider"
        )
    }

    func testDisablingAProviderClearsOnlyThatProvider() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let claude = MockProvider(
            id: .claude, result: .success(Fixtures.usage(percentages: [("session", 20)]))
        )
        let manager = makeManager(
            provider: claude,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.notificationSink = { _ in }
        await manager.refresh(.claude, trigger: .manual)

        manager.preferences.enabledProviders = []
        XCTAssertEqual(manager.states[.claude], .notConnected)
    }

    /// A provider that was already off must not be rewritten, since that is
    /// what allowed an in-flight connect to be stomped back to notConnected.
    func testPreferenceChangeDoesNotResetAConnectingProvider() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(Fixtures.usage(percentages: []))),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.preferences.enabledProviders = []

        // Stand in for connect() having just set .connecting.
        manager.states[.claude] = .connecting
        manager.preferences.showPercentages.toggle()

        XCTAssertEqual(
            manager.states[.claude], .connecting,
            "An unrelated preference write must not cancel an in-flight connect"
        )
    }

    // MARK: - Throttled refreshes preserve what is on screen

    /// The failure case that produced a spinner nothing could clear.
    ///
    /// A provider that has never succeeded has no previous usage, so rebuilding
    /// the throttled state from `previous` turned `.failed`, which carries the
    /// error message and the Retry button, into `.loading(nil)`. Opening the
    /// popover within the provider's minimum interval was enough to trigger it,
    /// and nothing restored the error until the next scheduled tick.
    func testThrottledRefreshKeepsAFailureVisible() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let claude = MockProvider(
            id: .claude,
            result: .failure(ProviderError.unavailable),
            minimumRefreshInterval: 180
        )
        let manager = makeManager(
            provider: claude,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )

        await manager.refresh(.claude, trigger: .scheduled)
        XCTAssertEqual(manager.states[.claude], .failed(.unavailable))

        // Stands in for opening the popover moments later.
        await manager.refresh(.claude, trigger: .popoverOpened)

        XCTAssertEqual(
            manager.states[.claude], .failed(.unavailable),
            "A throttled refresh must not replace an error with a spinner"
        )
    }

    /// The same guarantee at the level the popover actually reads, so the fix
    /// stays pinned even if the state case names change.
    func testThrottledRefreshKeepsAnErrorMessageAvailable() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let claude = MockProvider(
            id: .claude,
            result: .failure(ProviderError.unauthorized),
            minimumRefreshInterval: 180
        )
        let manager = makeManager(
            provider: claude,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )

        await manager.refresh(.claude, trigger: .scheduled)
        await manager.refresh(.claude, trigger: .popoverOpened)

        XCTAssertEqual(manager.states[.claude]?.error, .unauthorized)
    }

    /// The same guarantee for a provider that has succeeded before: the numbers
    /// stay, rather than being swapped for a spinner.
    func testThrottledRefreshKeepsTheLastGoodValues() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let claude = MockProvider(
            id: .claude,
            result: .success(Fixtures.usage(percentages: [("session", 42)])),
            minimumRefreshInterval: 180
        )
        let manager = makeManager(
            provider: claude,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.notificationSink = { _ in }

        await manager.refresh(.claude, trigger: .scheduled)
        await manager.refresh(.claude, trigger: .popoverOpened)

        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        let fetchCount = await claude.fetchCount
        XCTAssertEqual(fetchCount, 1, "The second call was inside the minimum interval")
    }

    // MARK: - Refresh counting

    /// `isRefreshing` is a count, not a flag.
    ///
    /// A Bool cleared by `defer` was wrong under overlap: whichever refresh
    /// finished first cleared it, dropping the spinner and re-enabling Refresh
    /// while another was still running. Coalescing usually makes two `refreshAll`
    /// calls finish together, which is why this went unnoticed. The count is
    /// asserted directly rather than through a contrived interleaving.
    func testRefreshCountTracksOverlappingCallers() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let manager = makeManager(
            provider: MockProvider(
                id: .claude, result: .success(Fixtures.usage(percentages: [("session", 10)]))
            ),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.notificationSink = { _ in }

        XCTAssertFalse(manager.isRefreshing)

        manager.activeRefreshes += 1
        manager.activeRefreshes += 1
        XCTAssertTrue(manager.isRefreshing)

        manager.activeRefreshes -= 1
        XCTAssertTrue(
            manager.isRefreshing,
            "One caller finishing must not clear the flag while another is running"
        )

        manager.activeRefreshes -= 1
        XCTAssertFalse(manager.isRefreshing)
    }

    // MARK: - Unreadable preferences are surfaced, not hidden

    func testUnreadablePreferencesAreReportedToTheUI() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        defaults.set(Data("this is not json".utf8), forKey: "preferences")

        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(Fixtures.usage(percentages: []))),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )

        XCTAssertTrue(
            manager.preferencesAreReadOnly,
            "Settings that silently do not persist are worse than settings that say so"
        )

        manager.discardUnreadablePreferences()
        XCTAssertFalse(manager.preferencesAreReadOnly)
    }

    func testHealthyPreferencesAreNotReportedAsReadOnly() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .success(Fixtures.usage(percentages: []))),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        XCTAssertFalse(manager.preferencesAreReadOnly)
    }

    func testRefreshingIsClearedAfterAFailedRefresh() async {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }

        let manager = makeManager(
            provider: MockProvider(id: .claude, result: .failure(ProviderError.unavailable)),
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )

        await manager.refreshAll(trigger: .manual)
        XCTAssertFalse(manager.isRefreshing)
    }

    // MARK: - A newly added provider reaches the menu bar

    /// Stored menu bar choices from before Codex existed list only Claude and
    /// Copilot, which left a freshly connected Codex invisible.
    func testConnectingShowsTheProviderInTheMenuBar() async throws {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let provider = MockProvider(id: .codex, result: .success(Fixtures.usage(provider: .codex, percentages: [("codex:primary", 10)])))
        let manager = makeManager(
            provider: provider,
            notificationState: NotificationStateStore(defaults: defaults),
            defaults: defaults
        )
        manager.preferences.enabledProviders = []
        manager.preferences.menuBarProviders = [.claude, .githubCopilot]

        try await manager.connect(.codex)

        XCTAssertTrue(manager.preferences.menuBarProviders.contains(.codex))
        XCTAssertEqual(manager.menuBarEntries.map(\.id), [.codex])
    }
}
