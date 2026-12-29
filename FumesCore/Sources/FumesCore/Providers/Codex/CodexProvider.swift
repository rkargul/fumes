import Foundation

public actor CodexProvider: UsageProvider {
    public nonisolated let id = ProviderID.codex
    public nonisolated let displayName = ProviderID.codex.displayName
    /// Every read launches a fresh `codex app-server` process, which is quick
    /// but not free, so Codex is polled far less often than an HTTP provider.
    public nonisolated let minimumRefreshInterval: TimeInterval = 300

    private let client: CodexAppServerClient

    public init() {
        self.client = CodexAppServerClient()
    }

    init(client: CodexAppServerClient) {
        self.client = client
    }

    /// Codex owns the sign-in, so without a request all that can be known is
    /// whether it is installed.
    public func authenticationStatus() async -> AuthenticationStatus {
        client.isInstalled ? .authenticated : .notAuthenticated
    }

    @discardableResult
    public func authenticate() async throws -> ProviderUsage {
        try await fetchUsage()
    }

    public func fetchUsage() async throws -> ProviderUsage {
        try await client.fetchUsage()
    }

    /// Nothing is stored: the sign-in belongs to Codex, and stays signed in.
    public func disconnect() async {}
}
