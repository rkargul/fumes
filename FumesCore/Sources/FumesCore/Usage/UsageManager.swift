import Foundation
import Observation

/// Owns provider state and drives refreshes. The UI observes this and nothing
/// below it, so no view ever holds a provider or a credential.
@MainActor
@Observable
public final class UsageManager {
    /// Writable inside the module so tests can stage a state that normally only
    /// exists briefly mid-connect. The app only ever reads it.
    public internal(set) var states: [ProviderID: ProviderState] = [:]
    public private(set) var isOnline = true

    /// Counted rather than flagged.
    ///
    /// A Bool set with a `defer` was wrong whenever two refreshes overlapped,
    /// which the timer tick and a popover open do routinely: whichever finished
    /// first cleared it, so the spinner vanished and the Refresh button came back
    /// while the other was still running.
    ///
    /// Counted per provider refresh rather than per `refreshAll`, because the
    /// scheduled tick no longer waits for its refreshes to finish: a provider
    /// that is still going keeps the count up after its tick has moved on.
    ///
    /// Internal rather than private so the tests can drive the count directly.
    var activeRefreshes = 0
    public var isRefreshing: Bool { activeRefreshes > 0 }

    /// True when stored preferences existed but could not be read.
    ///
    /// Every save is then refused, so that a transient decode problem cannot
    /// destroy a working configuration. Mirrored here rather than read through
    /// `PreferencesStore` so the UI observes it, because otherwise the user
    /// changes a setting, watches it apply, and loses it on quit with nothing but
    /// a log line to say why.
    public private(set) var preferencesAreReadOnly = false

    public var preferences: Preferences {
        didSet {
            guard preferences != oldValue else { return }
            preferencesStore.save(preferences)
            // State changes happen synchronously here so a preference write can
            // never land out of order with, or on top of, an in-flight connect.
            // Only genuinely async follow-up work is deferred to a Task.
            applyPreferences(previous: oldValue)
        }
    }

    /// Exposed so connection flows that need provider-specific UI (the GitHub
    /// device flow, CLI import) can reach the same instance the manager uses,
    /// rather than constructing a second one.
    public let registry: ProviderRegistry
    private let cache: UsageCache
    private let coordinator: RefreshCoordinator
    private let preferencesStore: PreferencesStore
    private let networkMonitor: NetworkMonitor
    private let notificationState: NotificationStateStore
    private let keychain: any KeychainAccessing
    private var tracker = ThresholdTracker()
    private var timerTask: Task<Void, Never>?
    private var claudeTask: Task<Void, Never>?
    private var claudeResetTask: Task<Void, Never>?

    /// How the refresh timer waits between ticks. Injected so tests can tick it
    /// on cue rather than wait out a real interval.
    var timerSleep: @Sendable (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }

    /// Runs after a refresh has put up its loading state and before it asks
    /// the coordinator. Nil in the app. It exists so tests can land another
    /// refresh in exactly the window the guarded restores below protect, which
    /// otherwise only opens under unlucky scheduling.
    var willConsultCoordinator: (@MainActor (ProviderID) async -> Void)?

    /// Injected so tests can drive notifications without the system framework.
    public var notificationSink: (@MainActor ([ThresholdAlert]) async -> Void)?

    /// Called when the user turns notifications on after launch, so the app can
    /// request authorization at that point rather than only at startup.
    public var notificationAuthorizationHandler: (@MainActor () async -> Void)?

    public init(
        registry: ProviderRegistry,
        cache: UsageCache = UsageCache(),
        coordinator: RefreshCoordinator = RefreshCoordinator(),
        preferencesStore: PreferencesStore = PreferencesStore(),
        networkMonitor: NetworkMonitor = NetworkMonitor(),
        notificationState: NotificationStateStore = NotificationStateStore(),
        keychain: any KeychainAccessing = KeychainStore()
    ) {
        self.keychain = keychain
        self.registry = registry
        self.cache = cache
        self.coordinator = coordinator
        self.preferencesStore = preferencesStore
        self.networkMonitor = networkMonitor
        self.notificationState = notificationState
        self.preferences = preferencesStore.load()
        self.preferencesAreReadOnly = preferencesStore.didFailToLoad
        // Restore which thresholds have already fired, so quitting and
        // relaunching does not replay every notification for the current window.
        self.tracker.state = notificationState.load()
    }

    /// Discards a stored preferences value that could not be read, and writes
    /// what is currently in memory in its place, so settings persist again.
    public func discardUnreadablePreferences() {
        preferencesStore.discardUnreadableValue()
        preferencesStore.save(preferences)
        preferencesAreReadOnly = preferencesStore.didFailToLoad
    }

    // MARK: - Lifecycle

    public func start() async {
        // Reads the cache file off the main thread. Must precede
        // `primeFromCache`, which is what actually consumes it, and the
        // migration below, which edits it.
        await cache.load()
        await migrateClaude()
        await primeFromCache()
        await syncAuthenticationStates()

        networkMonitor.start { [weak self] in
            Task { @MainActor in
                self?.isOnline = true
                await self?.refreshAll(trigger: .networkRestored)
            }
        }
        isOnline = networkMonitor.isOnline

        // Not awaited, for the same reason the timer does not wait: a provider
        // that hangs at launch must not hold back the schedule for the others.
        startRefreshes(trigger: .scheduled)
        startTimer()
        watchClaude()
    }

    public func stop() {
        timerTask?.cancel()
        timerTask = nil
        claudeTask?.cancel()
        claudeTask = nil
        claudeResetTask?.cancel()
        claudeResetTask = nil
        networkMonitor.stop()
    }

    /// Shows cached numbers immediately on launch, marked as what they are:
    /// the last known values, not a fresh reading.
    private func primeFromCache() async {
        for id in ProviderID.allCases {
            guard preferences.enabledProviders.contains(id) else {
                states[id] = .notConnected
                continue
            }
            if let cached = await cache.usage(for: id) {
                states[id] = .loading(previous: cached)
            } else {
                states[id] = .loading(previous: nil)
            }
        }
    }

    /// Everything about moving Claude from reading Claude Code's sign-in to
    /// reading its status line. None of it touches Claude Code's Keychain items,
    /// and none of it may show a Keychain dialog.
    ///
    /// - A copy of the token that older versions kept is deleted, silently when
    ///   macOS allows it, otherwise offered as a button (see `ClaudeLegacyToken`).
    /// - Numbers cached from the old source are dropped unless Claude is already
    ///   connected through the status line, so no figure from the previous
    ///   mechanism is shown as current.
    /// - Someone who had Claude enabled keeps it enabled. Its first refresh then
    ///   fails with `claudeSetupRequired`, which is the "set up again" state.
    func migrateClaude() async {
        hasLegacyClaudeToken = !(await ClaudeLegacyToken.removeSilently(from: keychain))

        if let provider = registry.provider(for: .claude),
           await provider.authenticationStatus() != .authenticated {
            await cache.remove(.claude)
        }
        if let provider = registry.provider(for: .claude) as? ClaudeProvider {
            // Settings may still point at a bridge whose files are gone.
            await provider.repairBridge()
        }
    }

    /// True while a copy of an old Claude token remains in Fumes' Keychain item
    /// and macOS would not let the launch cleanup delete it without a dialog.
    public private(set) var hasLegacyClaudeToken = false

    /// The user pressing "Remove old Claude token". A dialog is expected here.
    public func removeLegacyClaudeToken() async throws {
        try await ClaudeLegacyToken.removeAllowingPrompt(from: keychain)
        hasLegacyClaudeToken = false
    }

    /// Only providers the user has *not* enabled are worth asking about.
    ///
    /// The result was being discarded for enabled ones, because the condition
    /// requires the provider to be absent from `enabledProviders`. For Claude,
    /// which is the provider that is normally enabled, that meant a Keychain read
    /// at every launch whose answer was then thrown away, before the cached
    /// numbers were even on screen.
    private func syncAuthenticationStates() async {
        for id in ProviderID.allCases where !preferences.enabledProviders.contains(id) {
            guard let provider = registry.provider(for: id) else { continue }
            if await provider.authenticationStatus() == .notAuthenticated {
                states[id] = .notConnected
            }
        }
    }

    /// Each tick starts its refreshes and moves on.
    ///
    /// It used to wait for all of them, so one provider that never answered
    /// stopped the schedule for every provider. Ticks cannot pile requests up
    /// behind a slow provider instead, because the coordinator joins a later
    /// tick onto the request still in flight, and gives up on that request at
    /// its deadline.
    ///
    /// Internal so tests can start it without the rest of `start()`.
    func startTimer() {
        timerTask?.cancel()
        guard let seconds = preferences.refreshInterval.seconds else { return }

        let sleep = timerSleep
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await sleep(seconds)
                guard !Task.isCancelled else { return }
                self?.startRefreshes(trigger: .scheduled)
            }
        }
    }

    /// Shows Claude's figures as soon as Claude Code has written them, also when
    /// refreshing is set to Manual: it reads a local file and sends nothing.
    ///
    /// Internal so tests can start it without the rest of `start()`.
    func watchClaude() {
        claudeTask?.cancel()
        guard let provider = registry.provider(for: .claude) as? ClaudeProvider else { return }
        let changes = FileChanges.of(provider.connector.paths.snapshotURL)
        claudeTask = Task { [weak self] in
            for await _ in changes {
                await self?.refresh(.claude, trigger: .dataChanged)
            }
        }
    }

    /// Reads Claude's file again once a window it reports has reset.
    ///
    /// Nothing else would: an idle Claude Code writes nothing, and the schedule
    /// may be half an hour away or set to Manual, which left the figure pending
    /// all that time.
    private func refreshClaudeAtNextReset(of usage: ProviderUsage) {
        claudeResetTask?.cancel()
        claudeResetTask = nil
        let now = Date()
        guard let reset = usage.limits.compactMap(\.resetDate).filter({ $0 > now }).min() else { return }
        claudeResetTask = Task { [weak self] in
            // Just past the reset, so the window counts as over when it is read.
            try? await Task.sleep(for: .seconds(reset.timeIntervalSince(now) + 0.5))
            guard !Task.isCancelled else { return }
            // In a task of its own, since showing the result replaces this one.
            Task { await self?.refresh(.claude, trigger: .dataChanged) }
        }
    }

    /// Reacts only to what actually changed.
    ///
    /// An earlier version rewrote every provider's state on any preference
    /// write, so toggling something unrelated like "show percent sign" would
    /// reset a provider that was mid-connect and discard its cache.
    private func applyPreferences(previous: Preferences) {
        if preferences.refreshInterval != previous.refreshInterval {
            startTimer()
        }

        if preferences.notificationsEnabled && !previous.notificationsEnabled {
            // Authorization was not requested at launch if notifications were
            // off, so it has to be requested now or delivery stays dead.
            Task { await notificationAuthorizationHandler?() }
        }

        let removed = previous.enabledProviders.subtracting(preferences.enabledProviders)
        guard !removed.isEmpty else { return }

        for id in removed {
            states[id] = .notConnected
            Task { await cache.remove(id) }
        }
    }

    // MARK: - Refresh

    /// Refreshes every enabled provider and returns when all have finished.
    public func refreshAll(trigger: RefreshCoordinator.Trigger = .manual) async {
        for task in startRefreshes(trigger: trigger) {
            await task.value
        }
    }

    /// Starts a refresh of every enabled provider, without waiting for any.
    ///
    /// Providers refresh concurrently and independently. One failing or hanging
    /// must never delay or blank another, so each gets its own task, and each
    /// task holds its own place in `activeRefreshes` until it is done.
    @discardableResult
    private func startRefreshes(trigger: RefreshCoordinator.Trigger) -> [Task<Void, Never>] {
        preferences.enabledProviders.map { id in
            activeRefreshes += 1
            return Task { @MainActor in
                defer { self.activeRefreshes -= 1 }
                await self.refresh(id, trigger: trigger)
            }
        }
    }

    /// - Parameter allowingPrompt: whether this refresh may raise a system
    ///   authorization dialog. False everywhere except `grantAuthorization`, so a
    ///   Keychain prompt can only ever be the result of the user asking for one.
    public func refresh(
        _ id: ProviderID,
        trigger: RefreshCoordinator.Trigger = .manual,
        allowingPrompt: Bool = false
    ) async {
        guard let provider = registry.provider(for: id),
              preferences.enabledProviders.contains(id) else { return }

        // A provider that refused this app stays exactly as it is until the
        // user acts. Checked before the offline branch, which would otherwise
        // replace the rejection with "No network connection" and hide why the
        // numbers stopped updating.
        if !trigger.isUserAction, await coordinator.isPaused(id) {
            return
        }

        guard networkMonitor.isOnline || trigger == .manual || !id.needsNetwork else {
            markOffline(id)
            return
        }

        // A tick the coordinator will turn away must not flash the spinner and
        // put the same state back. User actions are left to run: they report a
        // rate limit themselves.
        if !trigger.isUserAction,
           await coordinator.wouldSkip(
               provider: id, minimumInterval: provider.minimumRefreshInterval, trigger: trigger
           ) {
            // An attempt that failed for want of a network is never skipped here,
            // so this note is from `markOffline` and is no longer true.
            if trigger == .networkRestored, case .stale(let usage, .networkUnavailable) = states[id] {
                states[id] = .loaded(usage)
            }
            return
        }

        let priorState = states[id]
        let previous = priorState?.usage
        let loading = ProviderState.loading(previous: previous)
        states[id] = loading
        await willConsultCoordinator?(id)

        // A manual refresh no longer wipes the throttle up front. The
        // coordinator lets user actions past the minimum interval and past our
        // own backoff after an unreachable provider, but not past a rate limit
        // the provider imposed: asking again inside it is what turns a short
        // limit into a long one.
        do {
            let outcome = try await coordinator.refresh(
                provider: id,
                minimumInterval: provider.minimumRefreshInterval,
                trigger: trigger,
                deadline: allowingPrompt ? RefreshCoordinator.interactiveOperationDeadline : nil,
                allowingPrompt: allowingPrompt,
                operation: {
                    if allowingPrompt {
                        try await provider.fetchUsageAllowingPrompt()
                    } else {
                        try await provider.fetchUsage()
                    }
                }
            )
            guard isStillConnected(id) else { return }

            switch outcome {
            case .fetched(let usage):
                await apply(usage, for: id)
                Log.provider.info("Refreshed \(id.rawValue, privacy: .public)")
            case .rateLimited(let until) where trigger.isUserAction:
                // Nothing was sent, so say why rather than appear to ignore the
                // tap. Not routed through `handleFailure`: that would record a
                // fresh backoff and lengthen the very wait being reported.
                guard states[id] == loading else { return }
                let error = ProviderError.rateLimitedUntil(until)
                states[id] = previous.map { .stale($0, error: error) } ?? .failed(error)
            case .throttled, .rateLimited, .paused:
                // Put back exactly what was on screen.
                //
                // Rebuilding this from `previous` lost information: a provider
                // that has never succeeded has no previous usage, so a `.failed`
                // carrying an error message and a Retry button became a spinner
                // that nothing cleared until the next scheduled tick.
                restore(priorState ?? .loading(previous: nil), replacing: loading, for: id)
            }
        } catch {
            guard isStillConnected(id) else { return }
            if Self.isCancellation(error) {
                // Nothing went wrong, so nothing is reported, but the spinner
                // this call put up has to come down again.
                restore(priorState ?? .loading(previous: nil), replacing: loading, for: id)
                return
            }
            await handleFailure(
                error, for: id,
                previous: previous,
                minimumInterval: provider.minimumRefreshInterval
            )
        }
    }

    /// Shows a fresh reading, remembers it, and checks it against thresholds.
    private func apply(_ usage: ProviderUsage, for id: ProviderID) async {
        states[id] = .loaded(usage)
        if id == .claude { refreshClaudeAtNextReset(of: usage) }
        await cache.store(usage)
        // A disconnect can land while the cache write is suspended. Undo the
        // write rather than leave numbers on disk for a provider that is off,
        // and do not notify about it.
        guard isStillConnected(id) else {
            await cache.remove(id)
            return
        }
        await evaluateNotifications(for: usage)
    }

    /// Whether a result that has just arrived may still be shown.
    ///
    /// A provider disconnected while its request was in flight must not come
    /// back: the result would overwrite `.notConnected`, refill the cache that
    /// disconnecting just cleared, and could even fire a notification.
    private func isStillConnected(_ id: ProviderID) -> Bool {
        preferences.enabledProviders.contains(id)
    }

    /// Puts back `prior`, but only over the state this call itself set.
    ///
    /// `prior` was captured before an await. If anything else wrote the state
    /// meanwhile, such as a concurrent refresh that finished with newer
    /// numbers, that write is newer than `prior` and is kept.
    private func restore(_ prior: ProviderState, replacing own: ProviderState, for id: ProviderID) {
        guard states[id] == own else { return }
        states[id] = prior
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? ProviderError) == .canceled
    }

    /// The user asking for whatever permission the provider is waiting on.
    ///
    /// Nothing else in the app may trigger a Keychain dialog, so without this a
    /// provider sitting in `keychainAuthorizationRequired` would stay there.
    public func grantAuthorization(for id: ProviderID) async {
        await refresh(id, trigger: .authenticated, allowingPrompt: true)
    }

    private func markOffline(_ id: ProviderID) {
        isOnline = false
        if let previous = states[id]?.usage {
            states[id] = .stale(previous, error: .networkUnavailable)
        } else {
            states[id] = .failed(.networkUnavailable)
        }
    }

    /// Degrades to stale data wherever possible. Losing the numbers because a
    /// single request failed is worse than showing numbers from ten minutes ago.
    private func handleFailure(
        _ error: Error,
        for id: ProviderID,
        previous: ProviderUsage?,
        minimumInterval: TimeInterval
    ) async {
        let providerError = (error as? ProviderError) ?? .unknown

        Log.provider.error("Refresh failed for \(id.rawValue, privacy: .public): \(String(describing: providerError), privacy: .public)")

        // Respects a rate limit rather than continuing to poll into it, which is
        // what turns a temporary 429 into a persistent one, and pauses a
        // provider that refused this app outright.
        await coordinator.applyBackoff(
            for: id, error: providerError, minimumInterval: minimumInterval
        )

        if let previous {
            states[id] = .stale(previous, error: providerError)
        } else {
            states[id] = .failed(providerError)
        }
    }

    private func evaluateNotifications(for usage: ProviderUsage) async {
        // Evaluated and persisted even while notifications are off, so turning
        // them on later does not announce every threshold already crossed.
        // Only delivery is gated.
        let before = tracker.state
        let alerts = tracker.evaluate(usage, thresholds: preferences.thresholds)

        // Saved even when nothing fired, because `evaluate` also prunes state
        // for rolled-over windows, but only when it actually changed.
        let after = tracker.state
        if after != before { notificationState.save(after) }

        guard preferences.notificationsEnabled, !alerts.isEmpty else { return }
        await notificationSink?(alerts)
    }

    // MARK: - Connection

    /// Connects a provider with a single request.
    ///
    /// Authenticating already reads usage, and that reading is what gets shown.
    /// Following it with a refresh, as this used to, sent a second request
    /// straight after the first, which is a second request inside a rate limit.
    public func connect(_ id: ProviderID) async throws {
        guard let provider = registry.provider(for: id) else { return }
        states[id] = .connecting
        do {
            let usage = try await authenticate(provider)
            // The folder may have been deleted and made again, which ends the old watch.
            if id == .claude, claudeTask != nil { watchClaude() }
            preferences.enabledProviders.insert(id)
            // Stored menu bar choices predate any provider added later, and
            // would otherwise hide one the user has just connected.
            preferences.menuBarProviders.insert(id)
            await apply(usage, for: id)
            Log.provider.info("Connected \(id.rawValue, privacy: .public)")
        } catch {
            let providerError = (error as? ProviderError) ?? .unknown
            // Or every press of Connect would send another request into the limit.
            if case .rateLimited = providerError {
                await coordinator.applyBackoff(
                    for: id, error: providerError, minimumInterval: provider.minimumRefreshInterval
                )
            }
            states[id] = .failed(providerError)
            throw error
        }
    }

    /// Acquires a GitHub token, connects Copilot with it, and removes it again
    /// when GitHub refuses it.
    ///
    /// Acquiring and connecting are kept as two steps on purpose. Only a failure
    /// after the token has been written needs cleaning up, and clearing the
    /// Keychain on an acquisition failure would delete a working credential the
    /// user already had.
    public func connectCopilot(using method: GitHubConnectMethod) async throws {
        guard let provider = registry.provider(for: .githubCopilot) as? GitHubCopilotProvider else { return }
        let authenticator = provider.authenticator

        switch method {
        case .githubCLI:
            try await authenticator.importFromGitHubCLI()
        case .manualToken(let token):
            try await authenticator.useManualToken(token)
        }

        do {
            try await connect(.githubCopilot)
        } catch {
            // `connect` leaves `enabledProviders` untouched on failure, so
            // without this the user reads "not connected" while a known-bad
            // credential sits in the Keychain, invisible, indefinitely.
            if (error as? ProviderError)?.isCredentialRejection == true {
                // Does not throw, so what the user reads is why GitHub refused.
                await authenticator.disconnect()
            }
            throw error
        }
    }

    /// Goes through the coordinator like any refresh, so connecting joins a
    /// request already in flight rather than racing it, records the attempt
    /// against the provider's floor, and is bounded by a deadline.
    ///
    /// `authenticate()` is the call that may show the Keychain dialog, which is
    /// why it gets the longer interactive deadline.
    private func authenticate(_ provider: any UsageProvider) async throws -> ProviderUsage {
        // A wait imposed on the previous account says nothing about this one.
        if await provider.rateLimitIsForAnotherCredential() {
            await coordinator.clearRateLimit(for: provider.id)
        }
        let outcome = try await coordinator.refresh(
            provider: provider.id,
            minimumInterval: provider.minimumRefreshInterval,
            trigger: .authenticated,
            deadline: RefreshCoordinator.interactiveOperationDeadline,
            allowingPrompt: true,
            operation: { try await provider.authenticate() }
        )
        switch outcome {
        case .fetched(let usage):
            return usage
        case .rateLimited(let until):
            throw ProviderError.rateLimitedUntil(until)
        case .throttled, .paused:
            // Neither applies to a user action, which passes the floor and
            // lifts a pause. Reported as a failure rather than trusted blindly.
            throw ProviderError.unavailable
        }
    }

    /// Calls the provider once. Throws when it cannot disconnect, and it then
    /// stays connected.
    public func disconnect(_ id: ProviderID) async throws {
        guard let provider = registry.provider(for: id) else { return }
        let wasEnabled = preferences.enabledProviders.contains(id)
        let shown = states[id]
        // Dropped from the enabled set first, so a refresh that completes while
        // the provider below is disconnecting already sees it as gone.
        preferences.enabledProviders.remove(id)
        do {
            try await provider.disconnectThrowing()
        } catch {
            if wasEnabled {
                preferences.enabledProviders.insert(id)
                states[id] = shown
                await refresh(id, trigger: .manual)
            }
            throw error
        }
        await cache.remove(id)
        states[id] = .notConnected
    }

    // MARK: - Derived state for the UI

    public var lastUpdated: Date? {
        states.values.compactMap { $0.usage?.fetchedAt }.max()
    }

    /// Providers the user chose to show in the menu bar, in a stable order.
    public var menuBarEntries: [(id: ProviderID, state: ProviderState)] {
        ProviderID.allCases
            .filter {
                preferences.menuBarProviders.contains($0)
                    && preferences.enabledProviders.contains($0)
            }
            .map { ($0, states[$0] ?? .notConnected) }
    }

    public var hasAnyProviderConnected: Bool {
        !preferences.enabledProviders.isEmpty
    }
}
