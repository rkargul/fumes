import XCTest
@testable import FumesCore

final class RefreshCoordinatorTests: XCTestCase {

    /// The headline requirement: several UI events arriving at once must
    /// produce one provider request, not one per event.
    ///
    /// Deterministic by construction, in two independent ways. The first
    /// request is held open by a gate, so callers that arrive during it hit the
    /// in-flight branch. And the interval is set far larger than the test, so a
    /// caller that somehow arrives *after* the first completes is throttled
    /// rather than issuing a second request. Either way the provider is hit
    /// exactly once, which is the property that actually matters.
    ///
    /// An earlier version released the gate as soon as the first operation
    /// started, which raced: spawning a joiner Task does not mean it has
    /// reached the coordinator yet. It passed locally and failed under CI load.
    func testConcurrentTriggersProduceASingleRequest() async throws {
        let coordinator = RefreshCoordinator()
        let counter = Counter()
        let gate = Gate()
        let now = Date()

        let first = Task {
            try await coordinator.refresh(
                provider: .claude, minimumInterval: 3600, trigger: .scheduled, now: now
            ) {
                await counter.increment()
                await gate.signalStarted()
                await gate.waitUntilReleased()
                return Fixtures.usage(percentages: [("session", 42)])
            }
        }

        await gate.waitUntilStarted()

        let joiners = (0..<19).map { _ in
            Task {
                try await coordinator.refresh(
                    provider: .claude, minimumInterval: 3600, trigger: .scheduled, now: now
                ) {
                    await counter.increment()
                    return Fixtures.usage(percentages: [("session", 99)])
                }
            }
        }

        // Give every joiner the chance to reach the actor before releasing.
        for _ in 0..<50 { await Task.yield() }
        await gate.release()

        _ = try await first.value
        for joiner in joiners {
            if let result = try await joiner.value.usage {
                XCTAssertEqual(
                    result.limits.first?.percentage, 42,
                    "A joiner must receive the in-flight result, never its own"
                )
            }
        }

        let count = await counter.value
        XCTAssertEqual(count, 1, "Overlapping refreshes must coalesce into one request")
    }

    func testJoinersReceiveTheSameResult() async throws {
        let coordinator = RefreshCoordinator()
        let gate = Gate()
        let now = Date()

        let first = Task {
            try await coordinator.refresh(
                provider: .claude, minimumInterval: 3600, trigger: .scheduled, now: now
            ) {
                await gate.signalStarted()
                await gate.waitUntilReleased()
                return Fixtures.usage(percentages: [("session", 42)])
            }
        }

        await gate.waitUntilStarted()

        let second = Task {
            try await coordinator.refresh(
                provider: .claude, minimumInterval: 3600, trigger: .scheduled, now: now
            ) {
                Fixtures.usage(percentages: [("session", 99)])
            }
        }

        for _ in 0..<50 { await Task.yield() }
        await gate.release()

        let firstResult = try await first.value
        let secondResult = try await second.value
        XCTAssertEqual(firstResult.usage?.limits.first?.percentage, 42)
        XCTAssertEqual(secondResult.usage?.limits.first?.percentage, 42, "The joiner sees the in-flight result")
    }

    /// Claude's endpoint rate limits per token, so scheduled refreshes inside
    /// the floor must be dropped rather than sent.
    func testScheduledRefreshInsideTheMinimumIntervalIsThrottled() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        let first = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertNotNil(first.usage)

        let second = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled,
            now: now.addingTimeInterval(60)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertEqual(second, .throttled, "A scheduled refresh inside the floor must be skipped")
    }

    func testRefreshIsAllowedOnceTheIntervalHasElapsed() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        _ = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { Fixtures.usage(percentages: [("session", 10)]) }

        let later = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled,
            now: now.addingTimeInterval(181)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertNotNil(later.usage)
    }

    /// The user pressing Refresh must always do something visible.
    func testManualRefreshBypassesTheThrottle() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        _ = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { Fixtures.usage(percentages: [("session", 10)]) }

        let manual = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .manual,
            now: now.addingTimeInterval(1)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertNotNil(manual.usage)
    }

    func testPopoverOpenRespectsTheThrottle() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        _ = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { Fixtures.usage(percentages: [("session", 10)]) }

        let opened = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .popoverOpened,
            now: now.addingTimeInterval(5)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertEqual(opened, .throttled, "Opening the popover repeatedly must not hammer the provider")
    }

    func testProvidersAreThrottledIndependently() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        _ = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled, now: now
        ) { Fixtures.usage(percentages: [("session", 10)]) }

        let copilot = try await coordinator.refresh(
            provider: .githubCopilot, minimumInterval: 60, trigger: .scheduled,
            now: now.addingTimeInterval(1)
        ) { Fixtures.usage(provider: .githubCopilot, percentages: [("premium", 20)]) }
        XCTAssertNotNil(copilot.usage, "One provider's throttle must not gate the other")
    }

    func testFailurePropagatesToTheCaller() async {
        let coordinator = RefreshCoordinator()
        do {
            _ = try await coordinator.refresh(
                provider: .claude, minimumInterval: 0, trigger: .manual
            ) { throw ProviderError.unavailable }
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error as? ProviderError, .unavailable)
        }
    }

    /// A failed request must not leave the coordinator believing one is still
    /// running, which would wedge every later refresh.
    func testCoordinatorRecoversAfterAFailure() async throws {
        let coordinator = RefreshCoordinator()
        _ = try? await coordinator.refresh(
            provider: .claude, minimumInterval: 0, trigger: .manual
        ) { throw ProviderError.unavailable }

        let second = try await coordinator.refresh(
            provider: .claude, minimumInterval: 0, trigger: .manual
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertNotNil(second.usage)
    }

    // MARK: - Backoff

    /// `Retry-After` used to be parsed and thrown away, so a 429 changed nothing
    /// and the app kept polling into the rate limit that produced it.
    func testRateLimitBacksOffForTheRequestedTime() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        await coordinator.applyBackoff(
            for: .claude,
            error: .rateLimited(retryAfter: 600),
            minimumInterval: 180,
            now: now
        )

        let duringBackoff = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled,
            now: now.addingTimeInterval(400)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertEqual(
            duringBackoff, .rateLimited(until: now.addingTimeInterval(600)),
            "Still inside the window the provider asked for"
        )

        let afterBackoff = try await coordinator.refresh(
            provider: .claude, minimumInterval: 180, trigger: .scheduled,
            now: now.addingTimeInterval(601)
        ) { Fixtures.usage(percentages: [("session", 10)]) }
        XCTAssertNotNil(afterBackoff.usage)
    }

    /// Without `Retry-After` the provider's own floor sets the scale, so a slow
    /// provider waits proportionally longer.
    func testRateLimitWithoutRetryAfterUsesTheProviderFloor() async {
        let coordinator = RefreshCoordinator()
        let now = Date()

        await coordinator.applyBackoff(
            for: .claude, error: .rateLimited(retryAfter: nil), minimumInterval: 180, now: now
        )

        let deadline = await coordinator.backoffDeadline(for: .claude)
        XCTAssertEqual(deadline, now.addingTimeInterval(720))
    }

    /// The network monitor already refreshes the moment connectivity returns.
    /// Backing off here would only delay that.
    func testNetworkFailureDoesNotBackOff() async throws {
        let coordinator = RefreshCoordinator()
        let now = Date()

        await coordinator.applyBackoff(
            for: .claude, error: .networkUnavailable, minimumInterval: 180, now: now
        )

        let deadline = await coordinator.backoffDeadline(for: .claude)
        XCTAssertNil(deadline)
    }

    /// Waiting does not fix a rejected token, so a pause would only hide it.
    func testPermanentFailuresDoNotBackOff() async {
        let coordinator = RefreshCoordinator()

        for error in [ProviderError.unauthorized, .malformedResponse, .notAuthenticated] {
            await coordinator.applyBackoff(
                for: .githubCopilot, error: error, minimumInterval: 60
            )
            let deadline = await coordinator.backoffDeadline(for: .githubCopilot)
            XCTAssertNil(deadline, "\(error) should not pause refreshes")
        }
    }

    // Replaced `testManualRefreshIgnoresTheBackoff` and
    // `testClearingTheThrottleAlsoClearsTheBackoff`: the owner decided a manual
    // refresh must respect a provider's `Retry-After`, and `clearThrottle`,
    // which wiped it, is gone. See `ManualRefreshAndPauseTests`.
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Lets a test hold an operation open until it chooses to release it, so
/// "these two requests overlap" is a fact rather than a race.
private actor Gate {
    private var hasStarted = false
    private var isReleased = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func signalStarted() {
        hasStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
    }

    func waitUntilStarted() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        isReleased = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }

    func waitUntilReleased() async {
        guard !isReleased else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }
}
