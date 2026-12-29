import Foundation

public actor GitHubCopilotProvider: UsageProvider {
    public nonisolated let id = ProviderID.githubCopilot
    public nonisolated let displayName = ProviderID.githubCopilot.displayName
    /// GitHub's API rate limits are generous relative to any sane refresh rate.
    public nonisolated let minimumRefreshInterval: TimeInterval = 60

    /// `nonisolated` because the connect flows in Settings need to reach it
    /// synchronously to pick a method. Safe: an immutable reference to an actor,
    /// so every call on it still hops onto that actor.
    public nonisolated let authenticator: GitHubAuthenticator
    private let client: GitHubCopilotUsageClient

    /// Which token GitHub last rate limited. A hash, so that a token that has
    /// been removed is not kept in memory for this.
    private var rateLimitedTokenHash: Int?

    public init(
        authenticator: GitHubAuthenticator = GitHubAuthenticator(),
        http: any HTTPClient = URLSessionHTTPClient()
    ) {
        self.authenticator = authenticator
        self.client = GitHubCopilotUsageClient(http: http)
    }

    public func authenticationStatus() async -> AuthenticationStatus {
        await authenticator.status()
    }

    /// Connecting happens through the explicit flows on `GitHubAuthenticator`
    /// (device flow, CLI import, manual token) because each needs different UI.
    /// This exists to satisfy the protocol and to validate what is stored.
    @discardableResult
    public func authenticate() async throws -> ProviderUsage {
        guard await authenticator.status() == .authenticated else {
            throw ProviderError.notAuthenticated
        }
        // The user asked to connect, so this is when a Keychain dialog belongs.
        return try await fetchUsage(allowingPrompt: true)
    }

    public func fetchUsage() async throws -> ProviderUsage {
        try await fetchUsage(allowingPrompt: false)
    }

    public func fetchUsageAllowingPrompt() async throws -> ProviderUsage {
        try await fetchUsage(allowingPrompt: true)
    }

    /// A read that needs a dialog throws `keychainAuthorizationRequired`, which
    /// the UI answers with a Grant Access action.
    private func fetchUsage(allowingPrompt: Bool) async throws -> ProviderUsage {
        let tokenChanges = await authenticator.tokenChanges
        let result: Result<ProviderUsage, Error>
        do {
            result = .success(try await fetchWithStoredToken(allowingPrompt: allowingPrompt))
        } catch {
            result = .failure(error)
        }
        // Another account may have been connected meanwhile. This answer, or
        // refusal, is then about the previous one.
        guard await authenticator.tokenChanges == tokenChanges else { throw ProviderError.canceled }
        return try result.get()
    }

    private func fetchWithStoredToken(allowingPrompt: Bool) async throws -> ProviderUsage {
        guard let credential = try await authenticator.credential(allowingPrompt: allowingPrompt) else {
            throw ProviderError.notAuthenticated
        }

        do {
            return try await client.fetchUsage(token: credential.token)
        } catch ProviderError.unauthorized {
            // The token was revoked or lost its scope. Say so precisely rather
            // than leaving the user guessing why numbers stopped updating, and
            // drop the cached copy, which is now known to be worthless.
            await authenticator.invalidateCache()
            Log.provider.notice("Copilot rejected the stored token")
            throw ProviderError.unauthorized
        } catch let error as ProviderError {
            if case .rateLimited = error { rateLimitedTokenHash = credential.token.hashValue }
            throw error
        }
    }

    /// Compares tokens rather than counting changes, because storing the same
    /// one again must not become a way around the limit.
    public func rateLimitIsForAnotherCredential() async -> Bool {
        guard let rateLimitedTokenHash,
              let credential = try? await authenticator.credential() else { return false }
        return credential.token.hashValue != rateLimitedTokenHash
    }

    public func disconnect() async {
        await authenticator.disconnect()
    }

    public func disconnectThrowing() async throws {
        try await authenticator.disconnectThrowing()
    }
}
