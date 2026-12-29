import AppKit
import SwiftUI
import FumesCore

/// First run. Any provider on its own makes the app useful, so nothing here
/// insists on connecting more than one.
struct OnboardingView: View {
    /// The onboarding window's size, which `MenuBarController` sizes its hosting
    /// window from.
    static let windowSize = CGSize(width: 460, height: 520)

    @Bindable var manager: UsageManager
    let onFinish: () -> Void

    @State private var showClaudeSheet = false
    @State private var message: String?

    private var hasConnection: Bool {
        !manager.preferences.enabledProviders.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(AppInfo.name)
                    .font(.title2.weight(.semibold))
                Text("Your AI usage, always at a glance.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                ConnectRow(
                    title: "GitHub Copilot",
                    detail: "Uses the token the GitHub CLI already holds.",
                    isConnected: manager.preferences.enabledProviders.contains(.githubCopilot),
                    action: connectCopilot
                )

                ConnectRow(
                    title: "Claude",
                    detail: "Reads your limits from Claude Code's status line.",
                    isConnected: manager.preferences.enabledProviders.contains(.claude),
                    action: { showClaudeSheet = true }
                )

                ConnectRow(
                    title: "Codex",
                    detail: "Asks the Codex CLI, which keeps its own sign-in.",
                    isConnected: manager.preferences.enabledProviders.contains(.codex),
                    action: connectCodex
                )
            }

            if let message {
                Text(message)
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            Text("Connect any of them, or all. Your credentials stay on this Mac.")
                .secondaryCaption()

            Text("Fumes lives in the menu bar. Click its icon for your usage, right-click for a menu.")
                .secondaryCaption()

            HStack {
                Spacer()
                Button(hasConnection ? "Done" : "Skip for now") {
                    manager.preferences.hasCompletedFirstRun = true
                    onFinish()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .sheet(isPresented: $showClaudeSheet) {
            ClaudeConnectSheet(
                connector: (manager.registry.provider(for: .claude) as? ClaudeProvider)?.connector,
                onCancel: { showClaudeSheet = false },
                onConnect: {
                    showClaudeSheet = false
                    connectClaude()
                }
            )
        }
    }

    private func connectCopilot() {
        message = nil
        Task {
            do {
                try await manager.connectCopilot(using: .githubCLI)
            } catch let error as GitHubAuthError where error == .githubCLINotAvailable {
                message = "The GitHub CLI is not installed or not signed in. Run `gh auth login`, then try again."
            } catch {
                message = ((error as? ProviderError) ?? .unknown).userMessage
            }
        }
    }

    private func connectCodex() {
        message = nil
        Task {
            do {
                try await manager.connect(.codex)
            } catch {
                message = ((error as? ProviderError) ?? .unknown).userMessage
            }
        }
    }

    /// Only reached from the sheet, which has shown exactly what will change.
    private func connectClaude() {
        message = nil
        Task {
            do {
                try await manager.connect(.claude)
            } catch {
                message = ((error as? ProviderError) ?? .unknown).fullMessage
            }
        }
    }
}

private struct ConnectRow: View {
    let title: String
    let detail: String
    let isConnected: Bool
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if isConnected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else {
                Button("Connect", action: action)
            }
        }
    }
}
