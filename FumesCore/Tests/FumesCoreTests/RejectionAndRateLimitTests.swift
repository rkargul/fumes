import XCTest
@testable import FumesCore

/// A 403 pauses a provider until the user acts, and a manual refresh respects a
/// rate limit the provider imposed. Both are owner decisions, so both are pinned
/// at the coordinator and again where the manager wires them up.
final class ManualRefreshAndPauseTests: XCTestCase {

    private static let automaticTriggers: [RefreshCoordinator.Trigger] = [
        .scheduled, .popoverOpened, .systemWake, .networkRestored
    ]

    private static func usage() -> ProviderUsage {
        Fixtures.usage(percentages: [("session", 10)])
    }

    // MARK: - Rejection pauses the provider

    func testRejectionPausesEveryAutomaticTrigger() async throws {
        let coordinator = RefreshCoordinator()
        let counter = Counter()
        let now = Date()
        await coordinator.applyBackoff(
            for: .claude, error: .rejected(.claude), minimumInterval: 180, now: now
        )

        for trigger in Self.automaticTriggers {
            // Far past the floor and any backoff, so only the pause can stop it.
            let outcome = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger,
                now: now.addingTimeInterval(86_400)
            ) {
                await counter.increment()
                return Self.usage()
            }
            XCTAssertEqual(outcome, .paused, "\(trigger) must not ask a provider that refused us")
        }
        let count = await counter.value
        XCTAssertEqual(count, 0)
    }

    func testUserActionsResumeAPausedProvider() async throws {
        for trigger in [RefreshCoordinator.Trigger.manual, .authenticated] {
            let coordinator = RefreshCoordinator()
            let now = Date()
            await coordinator.applyBackoff(
                for: .claude, error: .rejected(.claude), minimumInterval: 180, now: now
            )

            let resumed = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger, now: now
            ) { Self.usage() }
            XCTAssertNotNil(resumed.usage, "\(trigger) is the user asking")

            let later = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: .scheduled,
                now: now.addingTimeInterval(181)
            ) { Self.usage() }
            XCTAssertNotNil(later.usage, "A successful \(trigger) resumes scheduled updates")
            let paused = await coordinator.isPaused(.claude)
            XCTAssertFalse(paused)
        }
    }

    // MARK: - Manual refresh against a rate limit

    func testManualRefreshDuringARateLimitSendsNothingAndDoesNotExtendIt() async throws {
        let coordinator = RefreshCoordinator()
        let counter = Counter()
        let now = Date()
        await coordinator.applyBackoff(
            for: .claude, error: .rateLimited(retryAfter: 600), minimumInterval: 180, now: now
        )

        for trigger in [RefreshCoordinator.Trigger.manual, .authenticated] {
            let outcome = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger,
                now: now.addingTimeInterval(360)
            ) {
                await counter.increment()
                return Self.usage()
            }
            XCTAssertEqual(outcome, .rateLimited(until: now.addingTimeInterval(600)))
        }

        let count = await counter.value
        XCTAssertEqual(count, 0, "The provider asked us to wait; the user asking does not change that")
        let deadline = await coordinator.backoffDeadline(for: .claude)
        XCTAssertEqual(deadline, now.addingTimeInterval(600), "A skipped attempt must not lengthen the wait")
    }

    func testManualRefreshStillBypassesTheFloorAndAnUnavailableBackoff() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        _ = try? await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { throw ProviderError.unavailable }
        await coordinator.applyBackoff(
            for: .claude, error: .unavailable, minimumInterval: 180, now: now
        )

        let manual = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .manual,
            now: now.addingTimeInterval(5)
        ) { Self.usage() }
        XCTAssertNotNil(manual.usage)
    }

    // MARK: - Waking and reconnecting

    func testConnectivityEventsClearAnUnavailableBackoff() async throws {
        for trigger in [RefreshCoordinator.Trigger.systemWake, .networkRestored] {
            let coordinator = RefreshCoordinator()
            let now = Date()
            _ = try? await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
            ) { throw ProviderError.unavailable }
            await coordinator.applyBackoff(
                for: .claude, error: .unavailable, minimumInterval: 180, now: now
            )

            // Past the floor, inside the 360 second backoff.
            let outcome = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger,
                now: now.addingTimeInterval(200)
            ) { Self.usage() }
            XCTAssertNotNil(outcome.usage, "\(trigger) should not wait out a backoff caused by being offline")
        }
    }

    func testScheduledRefreshStillHonorsAnUnavailableBackoff() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()
        await coordinator.applyBackoff(
            for: .claude, error: .unavailable, minimumInterval: 180, now: now
        )

        let outcome = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled,
            now: now.addingTimeInterval(200)
        ) { Self.usage() }
        XCTAssertEqual(outcome, .throttled)
    }

    func testConnectivityEventsDoNotClearARateLimit() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()
        await coordinator.applyBackoff(
            for: .claude, error: .rateLimited(retryAfter: 600), minimumInterval: 180, now: now
        )

        for trigger in [RefreshCoordinator.Trigger.systemWake, .networkRestored] {
            let outcome = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger,
                now: now.addingTimeInterval(200)
            ) { Self.usage() }
            XCTAssertEqual(outcome, .rateLimited(until: now.addingTimeInterval(600)))
        }
        let deadline = await coordinator.backoffDeadline(for: .claude)
        XCTAssertEqual(deadline, now.addingTimeInterval(600))
    }

    func testConnectivityEventsDoNotLiftARejection() async throws {
        let coordinator = RefreshCoordinator()
        await coordinator.applyBackoff(for: .claude, error: .rejected(.claude), minimumInterval: 180)

        for trigger in [RefreshCoordinator.Trigger.systemWake, .networkRestored] {
            let outcome = try await coordinator.refresh(
                provider: .claude, minimumInterval: 180, trigger: trigger
            ) { Self.usage() }
            XCTAssertEqual(outcome, .paused)
        }
    }

    /// A DNS failure on wake never reached the provider, so it must not hold
    /// back the refresh the network returning asks for a few seconds later.
    func testAnUnreachedAttemptDoesNotHoldBackTheNetworkReturning() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()
        _ = try? await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .systemWake, now: now
        ) { throw ProviderError.networkUnavailable }
        await coordinator.applyBackoff(
            for: .claude, error: .networkUnavailable, minimumInterval: 180, now: now
        )
        let deadline = await coordinator.backoffDeadline(for: .claude)
        XCTAssertNil(deadline, "DNS and connect failures do not back off")

        let popover = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .popoverOpened,
            now: now.addingTimeInterval(5)
        ) { Self.usage() }
        XCTAssertEqual(popover, .throttled, "Only connectivity events get this exemption")

        let restored = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .networkRestored,
            now: now.addingTimeInterval(5)
        ) { Self.usage() }
        XCTAssertNotNil(restored.usage)
    }

    func testDNSAndConnectFailuresAreNetworkUnavailable() {
        for code in [URLError.Code.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost] {
            XCTAssertEqual(URLSessionHTTPClient.mapURLError(URLError(code)), .networkUnavailable)
            XCTAssertNil(ProviderError.networkUnavailable.retryDelay(minimumInterval: 180))
        }
        XCTAssertEqual(URLSessionHTTPClient.mapURLError(URLError(.timedOut)), .unavailable)
    }

    // MARK: - Messages

    func testRateLimitedUntilSaysHowLongIsLeft() {
        let now = Date()
        let error = ProviderError.rateLimitedUntil(now.addingTimeInterval(240))
        XCTAssertEqual(error.userMessage(now: now), "Rate limited. Next try in 4m.")
        XCTAssertEqual(
            error.userMessage(now: now.addingTimeInterval(300)),
            "Rate limited. Trying again shortly."
        )
        XCTAssertNil(error.retryDelay(minimumInterval: 180), "Reporting a wait must not create a new one")
    }

    func testOtherRejectionsUseGenericWording() {
        let error = ProviderError.rejected(.githubCopilot)
        XCTAssertEqual(error.userMessage, "GitHub refused this app's request.")
        XCTAssertEqual(error.recoverySuggestion, "Automatic updates are paused until you retry.")
        XCTAssertEqual(ProviderError.rejected(nil).userMessage, "The provider refused this app's request.")
    }
}

// MARK: - Manager

@MainActor
final class ManagerPauseAndRateLimitTests: XCTestCase {

    private func makeManager(
        provider: MockProvider,
        coordinator: RefreshCoordinator = RefreshCoordinator()
    ) -> (UsageManager, () -> Void) {
        let name = "ManagerPauseAndRateLimitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let manager = UsageManager(
            registry: ProviderRegistry(providers: [provider]),
            cache: UsageCache(fileURL: directory.appendingPathComponent("cache.json")),
            coordinator: coordinator,
            preferencesStore: PreferencesStore(defaults: defaults),
            notificationState: NotificationStateStore(defaults: defaults)
        )
        manager.preferences.enabledProviders = [provider.id]
        manager.preferences.notificationsEnabled = false
        return (manager, {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        })
    }

    func testRejectionStopsAutomaticRefreshesUntilTheUserRetries() async {
        let provider = MockProvider(id: .claude, result: .failure(ProviderError.rejected(.claude)))
        let (manager, cleanup) = makeManager(provider: provider)
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .scheduled)
        XCTAssertEqual(manager.states[.claude], .failed(.rejected(.claude)))

        for trigger in [RefreshCoordinator.Trigger.scheduled, .popoverOpened, .systemWake, .networkRestored] {
            await manager.refresh(.claude, trigger: trigger)
            XCTAssertEqual(manager.states[.claude], .failed(.rejected(.claude)), "\(trigger) left the message alone")
        }
        var count = await provider.fetchCount
        XCTAssertEqual(count, 1, "Nothing automatic may ask again")

        await provider.setResult(.success(Fixtures.usage(percentages: [("session", 10)])))
        await manager.refresh(.claude, trigger: .manual)
        count = await provider.fetchCount
        XCTAssertEqual(count, 2)
        XCTAssertEqual(manager.states[.claude]?.usage?.limits.first?.percentage, 10)
    }

    func testGrantingAccessAlsoResumesAPausedProvider() async {
        let provider = MockProvider(id: .claude, result: .failure(ProviderError.rejected(.claude)))
        let (manager, cleanup) = makeManager(provider: provider)
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .scheduled)
        await manager.grantAuthorization(for: .claude)

        let count = await provider.fetchCount
        XCTAssertEqual(count, 2, "`.authenticated` is a user action")
    }

    func testManualRefreshDuringARateLimitExplainsInsteadOfSending() async throws {
        let coordinator = RefreshCoordinator()
        let provider = MockProvider(
            id: .claude,
            result: .success(Fixtures.usage(percentages: [("session", 42)])),
            minimumRefreshInterval: 180
        )
        let (manager, cleanup) = makeManager(provider: provider, coordinator: coordinator)
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .manual)
        await provider.setResult(.failure(ProviderError.rateLimited(retryAfter: 600)))
        await manager.refresh(.claude, trigger: .manual)
        let recorded = await coordinator.backoffDeadline(for: .claude)
        let deadline = try XCTUnwrap(recorded)

        await manager.refresh(.claude, trigger: .manual)

        let count = await provider.fetchCount
        XCTAssertEqual(count, 2, "The tap during the backoff must not reach the provider")
        let after = await coordinator.backoffDeadline(for: .claude)
        XCTAssertEqual(after, deadline, "Nor may it extend the backoff")

        guard case .stale(let kept, .rateLimitedUntil(let until)) = manager.states[.claude] else {
            return XCTFail("Expected the last numbers with an explanation, got \(String(describing: manager.states[.claude]))")
        }
        XCTAssertEqual(kept.limits.first?.percentage, 42)
        XCTAssertEqual(until, deadline)
        XCTAssertEqual(
            ProviderError.rateLimitedUntil(until).userMessage(now: until.addingTimeInterval(-240)),
            "Rate limited. Next try in 4m."
        )
    }

    func testManualRefreshDuringARateLimitWithNoDataStillExplains() async {
        let provider = MockProvider(
            id: .claude, result: .failure(ProviderError.rateLimited(retryAfter: 600)),
            minimumRefreshInterval: 180
        )
        let (manager, cleanup) = makeManager(provider: provider)
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .scheduled)
        await manager.refresh(.claude, trigger: .manual)

        guard case .failed(.rateLimitedUntil) = manager.states[.claude] else {
            return XCTFail("Expected a rate limit message, got \(String(describing: manager.states[.claude]))")
        }
        let count = await provider.fetchCount
        XCTAssertEqual(count, 1)
    }

    func testManualRefreshStillRetriesAnUnreachableProvider() async {
        let provider = MockProvider(
            id: .claude, result: .failure(ProviderError.unavailable), minimumRefreshInterval: 180
        )
        let (manager, cleanup) = makeManager(provider: provider)
        defer { cleanup() }

        await manager.refresh(.claude, trigger: .scheduled)
        await manager.refresh(.claude, trigger: .manual)

        let count = await provider.fetchCount
        XCTAssertEqual(count, 2)
    }
}

// MARK: - Provider mapping

final class RejectionMappingTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func copilotError(status: Int, headers: [String: String] = [:]) async -> ProviderError? {
        let http = MockHTTPClient(responses: [.success(HTTPResponse(status: status, headers: headers))])
        do {
            _ = try await GitHubCopilotUsageClient(http: http).fetchUsage(token: "t", now: now)
            return nil
        } catch {
            return error as? ProviderError
        }
    }

    func testCopilotForbiddenWithoutRateLimitHeadersIsARejection() async {
        let error = await copilotError(status: 403)
        XCTAssertEqual(error, .rejected(.githubCopilot))
    }

    func testCopilotForbiddenWithRetryAfterIsARateLimit() async {
        let error = await copilotError(status: 403, headers: ["Retry-After": "120"])
        XCTAssertEqual(error, .rateLimited(retryAfter: 120))
    }

    func testCopilotForbiddenWithAnExhaustedQuotaWaitsForTheReset() async {
        let error = await copilotError(status: 403, headers: [
            "X-RateLimit-Remaining": "0",
            "X-RateLimit-Reset": String(Int(now.timeIntervalSince1970) + 900)
        ])
        XCTAssertEqual(error, .rateLimited(retryAfter: 900))
    }

    func testCopilotRetryAfterWinsOverTheResetHeader() async {
        let error = await copilotError(status: 403, headers: [
            "Retry-After": "60",
            "X-RateLimit-Remaining": "0",
            "X-RateLimit-Reset": String(Int(now.timeIntervalSince1970) + 900)
        ])
        XCTAssertEqual(error, .rateLimited(retryAfter: 60))
    }

    func testCopilotForbiddenWithQuotaLeftIsStillARejection() async {
        let error = await copilotError(status: 403, headers: ["X-RateLimit-Remaining": "4999"])
        XCTAssertEqual(error, .rejected(.githubCopilot))
    }

    func testCopilotTooManyRequestsUsesTheResetHeader() async {
        let error = await copilotError(status: 429, headers: [
            "X-RateLimit-Reset": String(Int(now.timeIntervalSince1970) + 300)
        ])
        XCTAssertEqual(error, .rateLimited(retryAfter: 300))
    }

    // MARK: - Codex protocol mismatch

    private static let signedIn = #"{"id":2,"result":{"account":{"type":"chatgpt","planType":"plus"}}}"#

    private func codexError(_ lines: String...) -> ProviderError? {
        do {
            _ = try CodexAppServerClient.interpret(lines, now: now)
            return nil
        } catch {
            return error as? ProviderError
        }
    }

    func testCodexMethodNotFoundOnAccountReadIsAnUnsupportedVersion() {
        XCTAssertEqual(
            codexError(
                #"{"id":2,"error":{"code":-32601,"message":"method not found"}}"#,
                #"{"id":3,"error":{"code":-32601,"message":"method not found"}}"#
            ),
            .incompatible(reason: CodexAppServerClient.unsupportedVersionMessage)
        )
    }

    func testCodexInvalidParamsOnRateLimitReadIsAnUnsupportedVersion() {
        XCTAssertEqual(
            codexError(Self.signedIn, #"{"id":3,"error":{"code":-32602,"message":"invalid params"}}"#),
            .incompatible(reason: CodexAppServerClient.unsupportedVersionMessage)
        )
    }

    func testCodexUnsupportedVersionIsNotTransient() {
        let error = ProviderError.incompatible(reason: CodexAppServerClient.unsupportedVersionMessage)
        XCTAssertFalse(error.isTransient)
        XCTAssertNil(error.retryDelay(minimumInterval: 60))
        XCTAssertTrue(error.userMessage.hasPrefix("This version of the Codex CLI isn't supported"))
    }

    func testCodexOtherAccountReadErrorsStayUnavailable() {
        XCTAssertEqual(
            codexError(
                #"{"id":2,"error":{"code":-32603,"message":"internal"}}"#,
                #"{"id":3,"error":{"code":-32603,"message":"internal"}}"#
            ),
            .unavailable
        )
    }
}

// MARK: - Presentation

final class RejectionPresentationTests: XCTestCase {

    /// Built per test, not stored: XCTest creates every test instance before
    /// the run starts, so a stored `Date()` ages while earlier tests execute.
    private func usage(fetchedAt: Date = Date()) -> ProviderUsage {
        ProviderUsage(
            providerID: .claude,
            limits: [UsageLimit(id: "session", name: "5-hour session", percentage: 42, unit: .percentage)],
            fetchedAt: fetchedAt
        )
    }

    func testRejectedWithNoDataOffersRetry() {
        guard case .failure(_, let message, let suggestion, let action) =
            ProviderPresentation.row(for: .failed(.rejected(.claude)), provider: .claude)
        else { return XCTFail("Expected a failure row") }

        XCTAssertEqual(message, "Anthropic refused this app's request.")
        XCTAssertEqual(suggestion, ProviderError.rejected(.claude).recoverySuggestion)
        XCTAssertEqual(action, .init(title: "Retry", kind: .retry))
    }

    /// Paused numbers never age out on their own, so the row must say updates
    /// are paused and offer the action that resumes them.
    func testRejectedWithOldNumbersExplainsThePauseAndOffersRetry() {
        guard case .limits(let limits, _, let isStale, let note, let action) =
            ProviderPresentation.row(for: .stale(usage(), error: .rejected(.claude)), provider: .claude)
        else { return XCTFail("Expected limit rows") }

        XCTAssertEqual(limits.first?.percentage, 42)
        XCTAssertTrue(isStale)
        XCTAssertEqual(note, ProviderError.rejected(.claude).fullMessage)
        XCTAssertEqual(action, .init(title: "Retry", kind: .retry))
    }

    func testRateLimitNoteCountsDownFromThePopoverClock() {
        let now = Date()
        guard case .limits(_, _, _, let note, let action) = ProviderPresentation.row(
            for: .stale(usage(fetchedAt: now), error: .rateLimitedUntil(now.addingTimeInterval(240))),
            provider: .claude,
            now: now
        ) else { return XCTFail("Expected limit rows") }

        XCTAssertEqual(note, "Rate limited. Next try in 4m. Last updated just now.")
        XCTAssertEqual(action, .init(title: "Retry", kind: .retry))
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
