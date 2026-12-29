import Foundation

/// Serialises refreshes per provider.
///
/// Several things can ask for a refresh at once: the timer, the popover
/// opening, a manual tap, waking from sleep, the network coming back. Without
/// coalescing those would become simultaneous requests to the same provider,
/// which is exactly what gets an app rate limited.
///
/// A caller arriving while a request is in flight joins that request rather
/// than starting another. A caller arriving inside the provider's minimum
/// interval is refused outright.
///
/// Every request has a hard deadline. Joining is what keeps traffic down, but
/// it also means one request that never returns would capture every later
/// trigger for that provider, the user's own taps included, for as long as the
/// app runs.
public actor RefreshCoordinator {
    /// How long a request may run before its callers are told it failed.
    ///
    /// Longer than every timeout underneath it, the HTTP client's 20 seconds and
    /// Codex's 15, so it only ever fires for something those did not catch: a
    /// hang above the transport, or a tool that ignores its own timeout.
    public static let defaultOperationDeadline: Duration = .seconds(60)

    /// For a request that may put a system dialog in front of the user.
    ///
    /// A Keychain prompt waits for as long as the user takes to read it, and
    /// failing the request while the dialog is still up would report a problem
    /// that does not exist. Still finite, so even this cannot wedge a provider.
    public static let interactiveOperationDeadline: Duration = .seconds(300)

    /// A prompting request is not interchangeable with a silent one: the user
    /// asked for the dialog, and joining a fetch that was never allowed to show
    /// it would hand back its result without ever prompting.
    private struct FlightKey: Hashable {
        let provider: ProviderID
        let allowingPrompt: Bool
    }

    private var inFlight: [FlightKey: Task<ProviderUsage, Error>] = [:]
    private var lastAttempt: [ProviderID: Date] = [:]
    /// Set when a provider has told us to wait, either with `Retry-After` or by
    /// failing in a way that says asking again soon is pointless.
    private var backoffs: [ProviderID: Backoff] = [:]
    /// Providers that refused this client. Nothing automatic may ask them again
    /// until the user does; see `ProviderError.rejected`. Held in memory only,
    /// since relaunching is itself a user action.
    private var paused: Set<ProviderID> = []
    /// Providers whose last attempt died before reaching them, so it cost
    /// nothing against their rate limit and should not hold back the refresh
    /// that the network returning, or the Mac waking, asks for.
    private var lastAttemptUnreached: Set<ProviderID> = []

    private let operationDeadline: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    /// - Parameters:
    ///   - operationDeadline: how long a request may run, unless the caller asks
    ///     for something else.
    ///   - sleep: how the deadline waits. Injected so tests can expire a deadline
    ///     on cue rather than sitting through it.
    public init(
        operationDeadline: Duration = RefreshCoordinator.defaultOperationDeadline,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.operationDeadline = operationDeadline
        self.sleep = sleep
    }

    private struct Backoff {
        let until: Date
        /// A wait the provider imposed. Unlike our own caution after an
        /// unreachable provider, nothing the user does shortens it, short of
        /// connecting with a different credential.
        let isRateLimit: Bool
    }

    public enum Trigger: Sendable {
        case scheduled
        case popoverOpened
        case manual
        case systemWake
        case networkRestored
        case authenticated
        /// A local file a provider reads has just changed.
        case dataChanged

        /// Something the user did, as opposed to something that merely
        /// happened. Only these may lift a pause, bypass the rate floor, or
        /// show a message about why nothing was sent.
        public var isUserAction: Bool {
            switch self {
            case .manual, .authenticated: true
            case .scheduled, .popoverOpened, .systemWake, .networkRestored, .dataChanged: false
            }
        }

        /// Manual taps and fresh authentication bypass the rate floor, because
        /// the user is watching and expects something to happen.
        /// Changed data does too: skipping it would leave the older figure up.
        var ignoresMinimumInterval: Bool { isUserAction || self == .dataChanged }

        /// Connectivity coming back is exactly when an `.unavailable` backoff
        /// stops being informative: the failure behind it was very likely this
        /// Mac being asleep or offline, not the provider.
        var isConnectivityEvent: Bool {
            switch self {
            case .systemWake, .networkRestored: true
            case .scheduled, .popoverOpened, .manual, .authenticated, .dataChanged: false
            }
        }

        /// Whether our own backoff after an unreachable provider still applies.
        /// A provider's rate limit always does, whoever is asking.
        var clearsUnavailableBackoff: Bool { isUserAction || isConnectivityEvent }
    }

    /// What became of a refresh request.
    ///
    /// Replaces a bare `ProviderUsage?`, where nil meant every kind of "not
    /// sent" at once, and the caller could not tell a routine throttle from a
    /// rate limit the user ought to be told about.
    public enum Outcome: Sendable, Equatable {
        case fetched(ProviderUsage)
        /// Inside the minimum interval, or our own backoff after a failure.
        case throttled
        /// The provider's rate limit has not run out yet. Nothing was sent, and
        /// the deadline was left exactly where it was.
        case rateLimited(until: Date)
        /// The provider refused this client and is waiting on the user.
        case paused

        public var usage: ProviderUsage? {
            if case .fetched(let usage) = self { return usage }
            return nil
        }
    }

    /// - Parameter deadline: overrides the coordinator's deadline for this
    ///   request. Callers joining it wait under whatever the request started with.
    /// - Throws: whatever the operation throws, or `ProviderError.unavailable`
    ///   when it runs past its deadline.
    public func refresh(
        provider: ProviderID,
        minimumInterval: TimeInterval,
        trigger: Trigger,
        now: Date = Date(),
        deadline: Duration? = nil,
        allowingPrompt: Bool = false,
        operation: @escaping @Sendable () async throws -> ProviderUsage
    ) async throws -> Outcome {
        let flightKey = FlightKey(provider: provider, allowingPrompt: allowingPrompt)
        // Join a request already running rather than issuing a second one.
        if let existing = inFlight[flightKey] {
            return .fetched(try await existing.value)
        }

        if trigger.isUserAction {
            // The user retrying is the only thing that resumes a paused
            // provider. If it is still refused, the failure pauses it again.
            paused.remove(provider)
        } else if paused.contains(provider) {
            Log.provider.debug("Skipped \(provider.rawValue, privacy: .public) refresh, paused after rejection")
            return .paused
        }

        if let backoff = backoffs[provider], now < backoff.until {
            if backoff.isRateLimit {
                Log.provider.debug("Skipped \(provider.rawValue, privacy: .public) refresh, rate limited")
                return .rateLimited(until: backoff.until)
            }
            guard trigger.clearsUnavailableBackoff else {
                Log.provider.debug("Skipped \(provider.rawValue, privacy: .public) refresh, still backing off")
                return .throttled
            }
            backoffs[provider] = nil
        }

        let lastWasFree = trigger.isConnectivityEvent && lastAttemptUnreached.contains(provider)
        if !trigger.ignoresMinimumInterval, !lastWasFree,
           let last = lastAttempt[provider], now.timeIntervalSince(last) < minimumInterval {
            Log.provider.debug("Skipped \(provider.rawValue, privacy: .public) refresh, inside minimum interval")
            return .throttled
        }

        lastAttempt[provider] = now
        lastAttemptUnreached.remove(provider)
        let limit = deadline ?? operationDeadline
        let task = Task { [sleep] in
            try await Self.run(operation, for: provider, deadline: limit, sleep: sleep)
        }
        inFlight[flightKey] = task

        // Reached at the deadline at the latest, so the slot can never be held
        // by a request that is not coming back.
        defer { inFlight[flightKey] = nil }
        return .fetched(try await task.value)
    }

    /// Whether a refresh with these arguments would be turned away without
    /// sending anything. Read-only, so the manager can leave the state on screen
    /// alone instead of flashing a spinner for a tick that is throttled anyway.
    /// A request already in flight is never skipped: it is joined.
    public func wouldSkip(
        provider: ProviderID,
        minimumInterval: TimeInterval,
        trigger: Trigger,
        now: Date = Date()
    ) -> Bool {
        if inFlight[FlightKey(provider: provider, allowingPrompt: false)] != nil
            || inFlight[FlightKey(provider: provider, allowingPrompt: true)] != nil {
            return false
        }
        if !trigger.isUserAction, paused.contains(provider) { return true }
        if let backoff = backoffs[provider], now < backoff.until {
            if backoff.isRateLimit { return !trigger.isUserAction }
            if !trigger.clearsUnavailableBackoff { return true }
        }
        let lastWasFree = trigger.isConnectivityEvent && lastAttemptUnreached.contains(provider)
        if !trigger.ignoresMinimumInterval, !lastWasFree,
           let last = lastAttempt[provider], now.timeIntervalSince(last) < minimumInterval {
            return true
        }
        return false
    }

    /// Runs `operation`, giving up on it at `deadline`.
    ///
    /// Not a task group: a group waits for every child before it returns, so an
    /// operation that ignores cancellation, such as a Keychain call or a blocked
    /// read, would hold the group, and the callers, exactly as long as before.
    /// The race here resolves on whichever finishes first and abandons the other.
    private static func run(
        _ operation: @escaping @Sendable () async throws -> ProviderUsage,
        for provider: ProviderID,
        deadline: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> ProviderUsage {
        let work = Task { try await operation() }
        return try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            let timer = Task {
                // Cancelled when the work finishes first.
                do { try await sleep(deadline) } catch { return }
                guard once.resume(with: .failure(ProviderError.unavailable)) else { return }
                Log.provider.error(
                    "Gave up on \(provider.rawValue, privacy: .public) refresh after \(String(describing: deadline), privacy: .public)"
                )
                // Best effort: the operation may not notice, but nothing is
                // waiting on it any more either way.
                work.cancel()
            }
            Task {
                let result = await work.result
                timer.cancel()
                once.resume(with: result)
            }
        }
    }

    /// Records how long to leave a provider alone after a failure.
    ///
    /// A rejection pauses the provider until the user acts. A failure that
    /// never reached the provider is noted so it does not count against the
    /// rate floor when connectivity returns. Anything else waits for as long as
    /// `retryDelay` says, which for most failures is not at all.
    public func applyBackoff(
        for provider: ProviderID,
        error: ProviderError,
        minimumInterval: TimeInterval,
        now: Date = Date()
    ) {
        switch error {
        case .rejected:
            paused.insert(provider)
            Log.provider.notice("Paused \(provider.rawValue, privacy: .public) after the provider refused this app")
            return
        case .networkUnavailable:
            lastAttemptUnreached.insert(provider)
        default:
            break
        }

        guard let delay = error.retryDelay(minimumInterval: minimumInterval) else { return }
        let isRateLimit: Bool
        if case .rateLimited = error { isRateLimit = true } else { isRateLimit = false }
        backoffs[provider] = Backoff(until: now.addingTimeInterval(delay), isRateLimit: isRateLimit)
        Log.provider.notice(
            "Backing off \(provider.rawValue, privacy: .public) for \(Int(delay), privacy: .public)s"
        )
    }

    /// Forgets a wait the provider imposed. Only for when it was imposed on a
    /// credential that has since been replaced by a different one.
    public func clearRateLimit(for provider: ProviderID) {
        guard backoffs[provider]?.isRateLimit == true else { return }
        backoffs[provider] = nil
    }

    /// Whether automatic refreshes are suspended for this provider. The manager
    /// checks this before touching state, so a pause is not overwritten by,
    /// say, an offline note that then hides why nothing is updating.
    public func isPaused(_ provider: ProviderID) -> Bool {
        paused.contains(provider)
    }

    /// Exposed so tests can assert the pause without sleeping through it.
    func backoffDeadline(for provider: ProviderID) -> Date? {
        backoffs[provider]?.until
    }
}

/// A continuation two racers share, of which only the first may resume.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    /// - Returns: whether this call was the one that resumed it.
    @discardableResult
    func resume(with result: Result<Value, Error>) -> Bool {
        let pending: CheckedContinuation<Value, Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
        return pending != nil
    }
}
