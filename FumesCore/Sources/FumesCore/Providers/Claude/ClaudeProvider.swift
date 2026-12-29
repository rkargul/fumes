import Foundation

/// Claude's limits, read from the file Claude Code's status line writes.
///
/// There is no network access and no credential here. Claude Code runs the
/// bridge (see `ClaudeBridge`) and hands it `rate_limits` on stdin; this reads
/// the four numbers the bridge kept. The data therefore changes only while
/// Claude Code is in use, which is why its age is shown as text and why
/// `ProviderID.ageReflectsActivity` exempts it from stale dimming: whether a
/// reading is still true is decided by `resets_at`, not by how long ago it came.
public actor ClaudeProvider: UsageProvider {
    public nonisolated let id = ProviderID.claude
    public nonisolated let displayName = ProviderID.claude.displayName

    /// A file read, so this could go faster, but nothing changes between
    /// Claude Code messages and there is no reason to spin.
    public nonisolated let minimumRefreshInterval: TimeInterval = 30

    public nonisolated let connector: ClaudeStatusLineConnector
    private let store: ClaudeSnapshotStore
    private let now: @Sendable () -> Date

    public init(
        connector: ClaudeStatusLineConnector = ClaudeStatusLineConnector(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.connector = connector
        self.store = ClaudeSnapshotStore(paths: connector.paths)
        self.now = now
    }

    public func authenticationStatus() async -> AuthenticationStatus {
        connector.state() == .connected ? .authenticated : .notAuthenticated
    }

    /// Connecting is an explicit user action: the UI has already shown exactly
    /// what changes in settings.json. Returns what is currently known, which
    /// right after connecting is usually nothing yet.
    @discardableResult
    public func authenticate() async throws -> ProviderUsage {
        do {
            try connector.connect()
        } catch let error as ClaudeConnectError {
            throw ProviderError.incompatible(reason: error.message)
        }
        return try await fetchUsage()
    }

    public func fetchUsage() async throws -> ProviderUsage {
        switch connector.state() {
        case .connected: break
        case .notConnected: throw ProviderError.claudeSetupRequired
        case .replaced: throw ProviderError.claudeStatusLineReplaced
        case .settingsUnreadable:
            throw ProviderError.incompatible(reason: ClaudeConnectError.settingsNotValidJSON.message)
        }
        return Self.usage(from: store.read(), now: now())
    }

    /// Launch housekeeping: keeps the bridge in place while settings.json still
    /// points at it, whatever happened to Fumes' data folder.
    public func repairBridge() async {
        connector.repairBridgeIfNeeded()
    }

    /// Restores the user's status line and removes the bridge and the reading.
    /// Throws when settings.json cannot be restored, in which case the bridge is
    /// kept so the status line keeps working.
    public func disconnectThrowing() async throws {
        do {
            try connector.disconnect()
        } catch let error as ClaudeConnectError {
            throw ProviderError.incompatible(reason: error.message)
        }
    }

    public func disconnect() async {
        try? await disconnectThrowing()
    }

    // MARK: - Mapping

    static func usage(from snapshot: ClaudeLimitsSnapshot?, now: Date) -> ProviderUsage {
        guard let snapshot else {
            return ProviderUsage(
                providerID: .claude, limits: [], fetchedAt: now,
                unavailableReason: "Waiting for Claude Code's first reading. Send a message in Claude Code to get one. Free plans do not include limits in Claude Code's status line."
            )
        }

        let current = snapshot.current(now: now)
        var limits: [UsageLimit] = []
        if let window = current.fiveHour {
            limits.append(limit(id: "session", name: "5-hour session", window: .session, from: window))
        } else if snapshot.fiveHour != nil, current.sevenDay != nil {
            // The session has reset and Claude Code has not reported since, so
            // nothing is known to be used. Left out, the menu bar's "5-hour
            // session" would fall back to the weekly figure without saying so.
            // No reset date: the next session starts with the next message.
            limits.append(UsageLimit(
                id: "session", name: "5-hour session", percentage: 0, unit: .percentage, window: .session
            ))
        }
        if let window = current.sevenDay {
            limits.append(limit(id: "weekly_all", name: "Weekly (all models)", window: .weekly, from: window))
        }

        // `fetchedAt` is when Claude Code last reported, not when this file was
        // read, so "updated N ago" is the age of the data.
        return ProviderUsage(
            providerID: .claude,
            limits: limits,
            fetchedAt: snapshot.receivedAt,
            unavailableReason: limits.isEmpty
                ? "Claude Code's last reading is from a window that has since reset. Use Claude Code to get a new one."
                : nil
        )
    }

    private static func limit(
        id: String, name: String, window: UsageWindow, from reading: ClaudeLimitsSnapshot.Window
    ) -> UsageLimit {
        UsageLimit(
            id: id,
            name: name,
            percentage: reading.usedPercentage,
            resetDate: reading.resetsAt,
            unit: .percentage,
            window: window
        )
    }
}
