import Foundation

/// Whether a provider currently holds usable credentials.
public enum AuthenticationStatus: Sendable, Equatable {
    case notAuthenticated
    case authenticated
    case expired
}

/// A source of AI usage data.
///
/// Implementations own their own authentication and wire format. Nothing above
/// this protocol may know how a provider talks to its backend, which is what
/// keeps an undocumented endpoint contained to a single file.
public protocol UsageProvider: Actor {
    nonisolated var id: ProviderID { get }
    nonisolated var displayName: String { get }

    /// Shortest interval this provider tolerates between requests, in seconds.
    /// The refresh engine clamps to this regardless of user preference.
    nonisolated var minimumRefreshInterval: TimeInterval { get }

    func authenticationStatus() async -> AuthenticationStatus

    /// Verifies the connection by reading usage, and returns that reading.
    ///
    /// Returned rather than discarded so connecting costs one request: the
    /// manager shows this result instead of following it with a refresh.
    @discardableResult
    func authenticate() async throws -> ProviderUsage
    func fetchUsage() async throws -> ProviderUsage

    /// Fetch with system authorization dialogs allowed.
    ///
    /// `fetchUsage()` must never trigger one, since it runs on a timer. This is
    /// the path taken only when the user has asked for authorization, so the
    /// Keychain dialog appears at a moment they chose.
    func fetchUsageAllowingPrompt() async throws -> ProviderUsage

    /// Whether the provider's last rate limit was for a credential other than
    /// the one stored now, so that waiting it out serves nothing.
    func rateLimitIsForAnotherCredential() async -> Bool

    func disconnect() async

    /// `disconnect()` for providers that can fail at it and need to say why.
    func disconnectThrowing() async throws
}

public extension UsageProvider {
    func disconnectThrowing() async throws { await disconnect() }

    /// Only a provider that stores a credential itself can tell.
    func rateLimitIsForAnotherCredential() async -> Bool { false }

    nonisolated var minimumRefreshInterval: TimeInterval { 60 }

    /// Same as the silent fetch by default. Only a provider reading a Keychain
    /// item has anything for the user to authorize.
    func fetchUsageAllowingPrompt() async throws -> ProviderUsage {
        try await fetchUsage()
    }
}
