import Foundation
import XCTest
@testable import FumesCore

/// Returns queued responses in order, and records what was sent.
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [Result<HTTPResponse, Error>]
    private(set) var sentRequests: [HTTPRequest] = []
    /// Incremented on every send, used to prove coalescing works.
    private(set) var callCount = 0
    var onSend: (@Sendable () -> Void)?

    init(responses: [Result<HTTPResponse, Error>]) {
        self.queued = responses
    }

    convenience init(json: String, status: Int = 200) {
        self.init(responses: [.success(HTTPResponse(status: status, body: Data(json.utf8)))])
    }

    convenience init(error: Error) {
        self.init(responses: [.failure(error)])
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        onSend?()
        // `withLock` rather than lock/unlock: the latter is unavailable from an
        // async context because a suspension could cross the critical section.
        let next: Result<HTTPResponse, Error>? = lock.withLock {
            sentRequests.append(request)
            callCount += 1
            return queued.isEmpty ? nil : queued.removeFirst()
        }

        guard let next else { throw ProviderError.unavailable }
        return try next.get()
    }

    func header(_ name: String, atIndex index: Int = 0) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard index < sentRequests.count else { return nil }
        return sentRequests[index].headers.first {
            $0.key.caseInsensitiveCompare(name) == .orderedSame
        }?.value
    }
}

/// In-memory Keychain so tests never touch the real one.
final class MockKeychain: KeychainAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    var readError: ProviderError?
    /// Models an item whose access list no longer recognizes this app: a delete
    /// that may not prompt throws, one that may succeeds.
    var deleteRequiresPrompt = false
    /// The user refusing the dialog a delete raised.
    var deleteError: ProviderError?

    init(storage: [String: Data] = [:]) {
        self.storage = storage
    }

    /// Records what the caller asked for, so tests can assert that the refresh
    /// path never allows a prompt.
    private(set) var lastAllowedPrompt: Bool?

    /// One entry per read, which on the real Keychain is one authorization.
    private(set) var readAttempts: [String] = []

    /// When set, the order `services(matchingPrefix:)` returns, standing in for
    /// the real store's newest-first guarantee.
    var serviceOrder: [String]?

    func read(service: String, account: String?, allowingPrompt: Bool) throws -> Data? {
        lock.lock()
        lastAllowedPrompt = allowingPrompt
        readAttempts.append(service)
        let error = readError
        let value = storage[service]
        lock.unlock()

        if let error { throw error }
        return value
    }

    func write(_ data: Data, service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[service] = data
    }

    /// Every delete and whether it allowed a dialog, so tests can prove a
    /// cleanup nobody asked for could not have raised one.
    private(set) var deletes: [(service: String, allowingPrompt: Bool)] = []

    func delete(service: String, account: String?, allowingPrompt: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        deletes.append((service, allowingPrompt))
        if deleteRequiresPrompt, !allowingPrompt { throw ProviderError.keychainAuthorizationRequired }
        if let deleteError { throw deleteError }
        storage[service] = nil
    }

    func services(matchingPrefix prefix: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let serviceOrder { return serviceOrder.filter { $0.hasPrefix(prefix) } }
        return storage.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }

    var storedServices: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage.keys.sorted()
    }
}

/// A one-way gate for holding an async operation at a known point.
actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

/// Provider whose behavior each test dictates.
actor MockProvider: UsageProvider {
    nonisolated let id: ProviderID
    nonisolated let displayName: String
    nonisolated let minimumRefreshInterval: TimeInterval

    private var result: Result<ProviderUsage, Error>
    /// Every request this provider would have sent, whether it was asked for
    /// usage directly or while authenticating.
    private(set) var fetchCount = 0
    private var delay: Duration?
    /// Holds each fetch until opened, standing in for a provider that hangs.
    private var gate: Latch?
    var status: AuthenticationStatus = .authenticated

    init(
        id: ProviderID,
        result: Result<ProviderUsage, Error>,
        minimumRefreshInterval: TimeInterval = 0,
        delay: Duration? = nil
    ) {
        self.id = id
        self.displayName = id.displayName
        self.result = result
        self.minimumRefreshInterval = minimumRefreshInterval
        self.delay = delay
    }

    func setResult(_ newResult: Result<ProviderUsage, Error>) {
        result = newResult
    }

    func setGate(_ newGate: Latch?) {
        gate = newGate
    }

    private(set) var restoredTo: Bool?

    func authenticationStatus() async -> AuthenticationStatus { status }
    /// Reads usage, as every real provider's `authenticate()` does, so tests
    /// can count what connecting costs.
    func authenticate() async throws -> ProviderUsage {
        status = .authenticated
        return try await fetchUsage()
    }

    func restoreConnection(isEnabled: Bool) async {
        restoredTo = isEnabled
        status = isEnabled ? .authenticated : .notAuthenticated
    }

    func fetchUsage() async throws -> ProviderUsage {
        fetchCount += 1
        if let delay { try? await Task.sleep(for: delay) }
        if let gate { await gate.wait() }
        return try result.get()
    }

    func disconnect() async { status = .notAuthenticated }
}

enum Fixtures {
    /// Captured from a live Copilot Business account on 15 August 2026.
    /// Identifying fields replaced.
    static let copilotUser = """
    {
      "login": "example-user",
      "copilot_plan": "business",
      "access_type_sku": "copilot_for_business_seat_quota",
      "quota_reset_date": "2026-09-01",
      "quota_reset_date_utc": "2026-09-01T00:00:00.000Z",
      "organization_login_list": ["example-org"],
      "token_based_billing": true,
      "chat_enabled": true,
      "quota_snapshots": {
        "chat": {"overage_count": 0, "overage_permitted": false, "percent_remaining": 100.0,
                 "quota_id": "chat", "quota_remaining": 0.0, "unlimited": true,
                 "has_quota": true, "token_based_billing": true, "credits_used": 0,
                 "remaining": 0, "entitlement": 0},
        "completions": {"overage_count": 0, "overage_permitted": false, "percent_remaining": 100.0,
                        "quota_id": "completions", "quota_remaining": 0.0, "unlimited": true,
                        "has_quota": true, "token_based_billing": true, "credits_used": 0,
                        "remaining": 0, "entitlement": 0},
        "premium_interactions": {"overage_count": 0, "overage_permitted": true,
                                 "percent_remaining": 78.8, "quota_id": "premium_interactions",
                                 "quota_remaining": 11830.2, "unlimited": false,
                                 "has_quota": true, "token_based_billing": true,
                                 "credits_used": 3170, "remaining": 11830, "entitlement": 15000}
      }
    }
    """

    static func usage(
        provider: ProviderID = .claude,
        percentages: [(String, Double)],
        resetDate: Date? = nil
    ) -> ProviderUsage {
        ProviderUsage(
            providerID: provider,
            limits: percentages.map { id, percent in
                UsageLimit(id: id, name: id, percentage: percent, resetDate: resetDate, unit: .percentage)
            },
            fetchedAt: Date()
        )
    }

    /// Same, but with each window's cadence declared, which is what the stacked
    /// menu bar rows are selected by.
    static func windowedUsage(
        provider: ProviderID = .claude,
        windows: [(String, UsageWindow, Double)],
        resetDate: Date? = nil,
        fetchedAt: Date = Date()
    ) -> ProviderUsage {
        ProviderUsage(
            providerID: provider,
            limits: windows.map { id, window, percent in
                UsageLimit(
                    id: id, name: id, percentage: percent, resetDate: resetDate,
                    unit: .percentage, window: window
                )
            },
            fetchedAt: fetchedAt
        )
    }
}

/// Hands out ticks one at a time, so a test decides exactly when a timer fires.
actor TickSource {
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func next() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func fire() {
        if waiters.isEmpty {
            permits += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Polls `condition` until it holds, failing the test if it never does.
///
/// For outcomes that arrive on tasks the test did not start and cannot await.
/// The limit is generous so a loaded machine does not fail it; a passing test
/// returns as soon as the condition holds.
@MainActor
func waitUntil(
    _ description: String,
    timeout: Duration = .seconds(5),
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () async -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out waiting until \(description)", file: file, line: line)
}

extension UsageFormatting {
    /// The single headline row, which is what the menu bar drew before windows
    /// and layouts existed. Empty when nothing is connected.
    static func headlineRow(
        entries: [(id: ProviderID, state: ProviderState)],
        showAbbreviations: Bool = true,
        showPercentages: Bool = true,
        thresholds: [Double] = ThresholdTracker.defaultThresholds,
        showResetCountdown: Bool = false,
        now: Date = Date()
    ) -> [MenuBarSegment] {
        menuBarRows(
            entries: entries,
            style: MenuBarStyle(
                showProviderDots: showAbbreviations,
                showPercentages: showPercentages,
                showResetCountdown: showResetCountdown,
                windows: .headline,
                thresholds: thresholds
            ),
            now: now
        ).first ?? []
    }

    /// A row as one string, each segment behind its own leading separator.
    static func joinedTitle(_ row: [MenuBarSegment]) -> String {
        row.map { $0.leadingSeparator + $0.text }.joined()
    }
}
