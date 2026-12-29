import XCTest
@testable import FumesCore

/// One provider must never hold up another, nor hold up later refreshes of
/// itself forever, and a result must only land where it still belongs.
@MainActor
final class ProviderIsolationTests: XCTestCase {

    private func makeManager(
        providers: [MockProvider],
        coordinator: RefreshCoordinator = RefreshCoordinator()
    ) -> (manager: UsageManager, cache: UsageCache, notifications: NotificationStateStore, cleanup: () -> Void) {
        let name = "ProviderIsolationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let cache = UsageCache(fileURL: directory.appendingPathComponent("cache.json"))
        let notifications = NotificationStateStore(defaults: defaults)
        let manager = UsageManager(
            registry: ProviderRegistry(providers: providers),
            cache: cache,
            coordinator: coordinator,
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: notifications
        )
        manager.preferences.enabledProviders = Set(providers.map(\.id))
        return (manager, cache, notifications, {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        })
    }

    nonisolated private static func usage(_ percent: Double, provider: ProviderID = .claude) -> ProviderUsage {
        Fixtures.usage(
            provider: provider,
            percentages: [("session", percent)],
            resetDate: Date(timeIntervalSince1970: 1_900_000_000)
        )
    }

    // MARK: - A hung provider does not stall the schedule

    /// The scheduled tick used to await every provider, so one that never
    /// answered stopped the timer for all of them.
    func testAHungProviderDoesNotHoldUpOtherProvidersScheduledRefreshes() async {
        let hang = Latch()
        let claude = MockProvider(id: .claude, result: .success(Self.usage(42)))
        await claude.setGate(hang)
        let copilot = MockProvider(
            id: .githubCopilot, result: .success(Self.usage(10, provider: .githubCopilot))
        )
        let (manager, _, _, cleanup) = makeManager(providers: [claude, copilot])
        defer { cleanup() }
        manager.notificationSink = { _ in }

        let ticks = TickSource()
        manager.timerSleep = { _ in await ticks.next() }
        manager.startTimer()

        await ticks.fire()
        await waitUntil("the first tick reaches Copilot") {
            await copilot.fetchCount == 1 && manager.states[.githubCopilot]?.usage != nil
        }

        await ticks.fire()
        await waitUntil("the second tick reaches Copilot") { await copilot.fetchCount == 2 }

        let claudeFetches = await claude.fetchCount
        XCTAssertEqual(claudeFetches, 1, "The second tick joins Claude's request rather than stacking another")
        XCTAssertTrue(manager.isRefreshing, "Claude is still going, and the count says so")
        XCTAssertEqual(manager.states[.claude], .loading(previous: nil))

        manager.stop()
        await ticks.fire()
        await hang.open()
        await waitUntil("Claude finishes") { !manager.isRefreshing }
        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)
    }

    // MARK: - The deadline

    func testTheDeadlineFreesTheSlotAndCancelsTheRequest() async throws {
        let deadlines = ManualDeadlines()
        let coordinator = RefreshCoordinator(sleep: { _ in try await deadlines.sleep() })
        let started = Latch()
        let cancelled = Latch()

        let first = Task {
            try await coordinator.refresh(
                provider: .claude, minimumInterval: 3600, trigger: .scheduled
            ) {
                await started.open()
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    await cancelled.open()
                    throw error
                }
                return Self.usage(1)
            }
        }
        await started.wait()

        // A manual tap arriving meanwhile joins, as it always has.
        let joiner = Task {
            try await coordinator.refresh(
                provider: .claude, minimumInterval: 3600, trigger: .manual
            ) { Self.usage(99) }
        }
        for _ in 0..<50 { await Task.yield() }

        await deadlines.expireAll()

        for caller in [first, joiner] {
            do {
                _ = try await caller.value
                XCTFail("Every caller waiting on the hung request is released with an error")
            } catch {
                XCTAssertEqual(error as? ProviderError, .unavailable)
            }
        }
        // Returns only once the abandoned request has seen the cancellation.
        await cancelled.wait()

        let next = try await coordinator.refresh(
            provider: .claude, minimumInterval: 3600, trigger: .manual
        ) { Self.usage(7) }
        XCTAssertEqual(
            next.usage?.limits.first?.percentage, 7,
            "The slot is free, so the next refresh runs rather than joining a dead one"
        )
        await waitUntil("a request that finishes in time disarms its deadline") {
            await deadlines.pending == 0
        }
    }

    func testAHungProviderIsReportedAtTheDeadlineAndLaterRefreshesProceed() async {
        let deadlines = ManualDeadlines()
        let coordinator = RefreshCoordinator(sleep: { _ in try await deadlines.sleep() })
        let hang = Latch()
        let claude = MockProvider(id: .claude, result: .success(Self.usage(42)))
        await claude.setGate(hang)
        let (manager, _, _, cleanup) = makeManager(providers: [claude], coordinator: coordinator)
        defer { cleanup() }
        manager.notificationSink = { _ in }

        let stuck = Task { await manager.refresh(.claude, trigger: .scheduled) }
        await waitUntil("the request is in flight") { await deadlines.pending == 1 }
        await deadlines.expireAll()
        await stuck.value

        XCTAssertEqual(manager.states[.claude], .failed(.unavailable))

        await claude.setGate(nil)
        await manager.refresh(.claude, trigger: .manual)
        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        let fetches = await claude.fetchCount
        XCTAssertEqual(fetches, 2)

        await hang.open()
    }

    // MARK: - Disconnecting while a request is in flight

    func testAResultForAProviderDisconnectedMeanwhileIsDropped() async throws {
        let hang = Latch()
        // High enough to cross the default thresholds, so a notification would
        // fire if the result were evaluated.
        let claude = MockProvider(id: .claude, result: .success(Self.usage(95)))
        await claude.setGate(hang)
        let (manager, cache, notifications, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }
        manager.preferences.notificationsEnabled = true
        var alerts: [ThresholdAlert] = []
        manager.notificationSink = { alerts.append(contentsOf: $0) }

        let refresh = Task { await manager.refresh(.claude, trigger: .manual) }
        await waitUntil("the request is in flight") { await claude.fetchCount == 1 }

        try await manager.disconnect(.claude)
        await hang.open()
        await refresh.value

        XCTAssertEqual(manager.states[.claude], .notConnected)
        let cached = await cache.usage(for: .claude)
        XCTAssertNil(cached, "Disconnecting cleared the cache and nothing may refill it")
        XCTAssertTrue(alerts.isEmpty)
        XCTAssertTrue(notifications.load().isEmpty, "Not even evaluated")
    }

    func testAFailureForAProviderDisconnectedMeanwhileIsDropped() async throws {
        let hang = Latch()
        let claude = MockProvider(id: .claude, result: .failure(ProviderError.unavailable))
        await claude.setGate(hang)
        let (manager, _, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }

        let refresh = Task { await manager.refresh(.claude, trigger: .manual) }
        await waitUntil("the request is in flight") { await claude.fetchCount == 1 }

        try await manager.disconnect(.claude)
        await hang.open()
        await refresh.value

        XCTAssertEqual(manager.states[.claude], .notConnected)
    }

    /// Copilot's answer to the previous account's token arrives after another
    /// account has been connected.
    func testAnAnswerForThePreviousAccountIsNotShownForTheNewOne() async throws {
        for oldAnswer in [HTTPResponse(status: 200, body: Self.copilotBody(percentRemaining: 5)), HTTPResponse(status: 401)] {
            let http = HeldHTTPClient(
                heldToken: "gho_old", heldAnswer: oldAnswer,
                otherwise: HTTPResponse(status: 200, body: Self.copilotBody(percentRemaining: 90))
            )
            let auth = GitHubAuthenticator(keychain: MockKeychain(), cliTokenReader: { nil })
            let name = "ProviderIsolationTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            let manager = UsageManager(
                registry: ProviderRegistry(providers: [GitHubCopilotProvider(authenticator: auth, http: http)]),
                cache: UsageCache(fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).json")),
                preferencesStore: PreferencesStore(defaults: defaults),
                notificationState: NotificationStateStore(defaults: defaults)
            )
            manager.notificationSink = { _ in }
            manager.preferences.enabledProviders = [.githubCopilot]
            try await auth.useManualToken("gho_old")

            let refresh = Task { await manager.refresh(.githubCopilot, trigger: .scheduled) }
            await waitUntil("the old account's request is in flight") { await http.isHolding }

            try await manager.disconnect(.githubCopilot)
            try await auth.useManualToken("gho_new")
            try await manager.connect(.githubCopilot)
            XCTAssertEqual(manager.states[.githubCopilot]?.usage?.limits.first?.percentage, 10)

            await http.release()
            await refresh.value

            XCTAssertEqual(manager.states[.githubCopilot]?.usage?.limits.first?.percentage, 10)
            XCTAssertNil(manager.states[.githubCopilot]?.error)
        }
    }

    nonisolated private static func copilotBody(percentRemaining: Double) -> Data {
        Data("""
        {"copilot_plan":"business","quota_snapshots":{"premium_interactions":
        {"percent_remaining":\(percentRemaining),"unlimited":false,"has_quota":true}}}
        """.utf8)
    }

    // MARK: - Restoring what was on screen

    /// A tick the coordinator will throttle is detected up front, so it never
    /// puts up a loading state at all and cannot clobber a newer result.
    func testAThrottledRefreshNeverShowsLoadingAndKeepsTheCurrentState() async {
        let claude = MockProvider(
            id: .claude, result: .success(Self.usage(42)), minimumRefreshInterval: 180
        )
        let (manager, _, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }
        manager.notificationSink = { _ in }

        await manager.refresh(.claude, trigger: .manual)
        await claude.setResult(.success(Self.usage(77)))

        // Inside the floor, so the scheduled refresh is throttled.
        manager.willConsultCoordinator = { _ in XCTFail("A throttled tick must not reach the coordinator") }
        await manager.refresh(.claude, trigger: .scheduled)

        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        guard case .loaded = manager.states[.claude] else {
            return XCTFail("Expected the state to be untouched, got \(String(describing: manager.states[.claude]))")
        }
    }

    func testACanceledRefreshPutsBackTheLastReading() async {
        let claude = MockProvider(id: .claude, result: .success(Self.usage(42)))
        let (manager, _, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }
        manager.notificationSink = { _ in }

        await manager.refresh(.claude, trigger: .manual)
        let loaded = manager.states[.claude]

        await claude.setResult(.failure(ProviderError.canceled))
        await manager.refresh(.claude, trigger: .manual)
        XCTAssertEqual(manager.states[.claude], loaded, "Not a spinner nothing will clear")

        await claude.setResult(.failure(CancellationError()))
        await manager.refresh(.claude, trigger: .manual)
        XCTAssertEqual(manager.states[.claude], loaded)
    }

    func testACanceledRefreshPutsBackAnError() async {
        let claude = MockProvider(id: .claude, result: .failure(ProviderError.unauthorized))
        let (manager, _, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .manual)
        await claude.setResult(.failure(ProviderError.canceled))
        await manager.refresh(.claude, trigger: .manual)

        XCTAssertEqual(manager.states[.claude], .failed(.unauthorized))
    }

    // MARK: - Connecting

    /// Connecting used to authenticate, which reads usage, and then refresh,
    /// which read it again straight away.
    func testConnectingSendsExactlyOneRequest() async throws {
        let claude = MockProvider(
            id: .claude, result: .success(Self.usage(42)), minimumRefreshInterval: 180
        )
        let (manager, cache, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }
        manager.notificationSink = { _ in }
        manager.preferences.enabledProviders = []

        try await manager.connect(.claude)

        var fetches = await claude.fetchCount
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 42)
        XCTAssertTrue(manager.preferences.enabledProviders.contains(.claude))
        let cached = await cache.usage(for: .claude)
        XCTAssertEqual(cached?.limits.first?.percentage, 42)

        // The connect counted against the floor, as any request does.
        await manager.refresh(.claude, trigger: .popoverOpened)
        fetches = await claude.fetchCount
        XCTAssertEqual(fetches, 1)
    }

    func testAFailedConnectReportsTheError() async {
        let claude = MockProvider(id: .claude, result: .failure(ProviderError.unauthorized))
        let (manager, _, _, cleanup) = makeManager(providers: [claude])
        defer { cleanup() }
        manager.preferences.enabledProviders = []

        do {
            try await manager.connect(.claude)
            XCTFail("Expected the connect to fail")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unauthorized)
        }
        XCTAssertEqual(manager.states[.claude], .failed(.unauthorized))
        XCTAssertFalse(manager.preferences.enabledProviders.contains(.claude))
        let fetches = await claude.fetchCount
        XCTAssertEqual(fetches, 1)
    }
}

/// Holds the request carrying one token until released, and answers any other at once.
private actor HeldHTTPClient: HTTPClient {
    private let heldToken: String
    private let heldAnswer: HTTPResponse
    private let otherwise: HTTPResponse
    private let gate = Latch()
    private(set) var isHolding = false

    init(heldToken: String, heldAnswer: HTTPResponse, otherwise: HTTPResponse) {
        self.heldToken = heldToken
        self.heldAnswer = heldAnswer
        self.otherwise = otherwise
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.headers["Authorization"]?.contains(heldToken) == true else { return otherwise }
        isHolding = true
        await gate.wait()
        return heldAnswer
    }

    func release() async { await gate.open() }
}

/// Deadlines that expire only when the test says so.
///
/// Cancellable, as `Task.sleep` is, so a request that finishes in time
/// disarms its deadline here too, rather than leaving a continuation behind.
actor ManualDeadlines {
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    /// How many deadlines are currently armed.
    var pending: Int { waiters.count }

    func sleep() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                arm(id, continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func arm(_ id: UUID, _ continuation: CheckedContinuation<Void, Error>) {
        if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            waiters[id] = continuation
        }
    }

    func expireAll() {
        let expiring = waiters
        waiters = [:]
        expiring.values.forEach { $0.resume() }
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
