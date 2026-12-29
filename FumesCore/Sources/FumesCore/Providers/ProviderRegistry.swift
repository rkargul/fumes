import Foundation

/// Holds the live providers. The UI resolves providers through this rather than
/// constructing them, which is what lets tests swap in mocks wholesale.
public final class ProviderRegistry: @unchecked Sendable {
    private let providers: [ProviderID: any UsageProvider]

    public init(providers: [any UsageProvider]) {
        self.providers = providers.reduce(into: [:]) { result, provider in
            result[provider.id] = provider
        }
    }

    public func provider(for id: ProviderID) -> (any UsageProvider)? {
        providers[id]
    }

    public var all: [any UsageProvider] {
        ProviderID.allCases.compactMap { providers[$0] }
    }

    /// The production set.
    public static func live() -> ProviderRegistry {
        // Only Copilot makes HTTP requests. Claude reads a file Claude Code's
        // status line writes, and Codex asks its CLI.
        let http = URLSessionHTTPClient()
        return ProviderRegistry(providers: [
            ClaudeProvider(),
            GitHubCopilotProvider(http: http),
            CodexProvider()
        ])
    }
}
