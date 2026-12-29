import Foundation

/// Where the popover's quick-link button sends the user for each provider.
///
/// Bundle identifiers name real shipping apps and may drift; when none of them
/// is installed the web URL is used, so a stale identifier degrades to the
/// dashboard rather than to a dead button.
public struct ProviderLink: Sendable, Equatable {
    /// Bundle identifiers of a native app to prefer, in order.
    public let appBundleIdentifiers: [String]
    /// Opened when no listed app is installed.
    public let url: URL
    /// Tooltip and accessibility label.
    public let title: String
}

public extension ProviderID {
    var quickLink: ProviderLink {
        switch self {
        case .claude:
            ProviderLink(
                appBundleIdentifiers: ["com.anthropic.claudefordesktop"],
                url: URL(string: "https://console.anthropic.com")!,
                title: "Open Claude dashboard"
            )
        case .githubCopilot:
            ProviderLink(
                appBundleIdentifiers: [],
                url: URL(string: "https://github.com/settings/copilot")!,
                title: "Open GitHub Copilot settings"
            )
        case .codex:
            ProviderLink(
                appBundleIdentifiers: ["com.openai.codex"],
                url: URL(string: "https://chatgpt.com")!,
                title: "Open Codex dashboard"
            )
        }
    }
}
