import AppKit
import SwiftUI
import FumesCore

struct ProvidersSettings: View {
    @Bindable var manager: UsageManager

    var body: some View {
        Form {
            ForEach(ProviderID.allCases, id: \.self) { provider in
                ProviderSettingsSection(manager: manager, provider: provider)
            }
        }
        .formStyle(.grouped)
    }
}

/// One provider's connect/disconnect section. The providers differ only in
/// their connect action and copy, so they share this one view and its
/// connecting/error state.
private struct ProviderSettingsSection: View {
    @Bindable var manager: UsageManager
    let provider: ProviderID

    @State private var error: String?
    @State private var isConnecting = false
    @State private var showClaudeSheet = false
    @State private var showTokenSheet = false
    /// How the Copilot token was obtained, read from the authenticator rather
    /// than guessed. Nil for the other providers and while nothing is stored.
    @State private var copilotSource: GitHubCredentialSource?

    private var isConnected: Bool {
        manager.preferences.enabledProviders.contains(provider)
    }

    private var state: ProviderState {
        manager.states[provider] ?? .notConnected
    }

    var body: some View {
        Section {
            ProviderDetails(
                state: state,
                isConnected: isConnected,
                updates: updateDescription,
                // Grant Keychain Access is the way out of that one, so Retry
                // would only offer a second, useless button beside it.
                showsRecoveryAction: state.error != .keychainAuthorizationRequired,
                needsReconnect: needsReconnect,
                onRetry: { Task { await manager.refresh(provider, trigger: .manual) } },
                onReconnect: reconnect
            )

            if isConnected {
                if provider == .githubCopilot, let copilotSource {
                    // `GitHubCredentialSource` has display strings for each case,
                    // but nothing showed them, so there was no way to tell how
                    // you were signed in or what to replace.
                    LabeledContent("Credential", value: copilotSource.displayName)
                }

                if state.error == .keychainAuthorizationRequired {
                    // Nothing else in the app may raise a Keychain dialog, so
                    // when permission is what is missing this button is the only
                    // way forward.
                    Button("Grant Keychain Access…") { grantAccess() }
                        .disabled(isConnecting)
                }
                // While connecting it would be undone as soon as that finishes.
                Button("Disconnect") { disconnect() }
                    .disabled(isConnecting)
            } else {
                connectButtons
            }

            if provider == .githubCopilot, isConnecting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking the token…")
                        .font(.caption)
                }
            }

            if let tool { ToolLocationRow(tool: tool) }

            Text(description)
                .secondaryCaption()
                .fixedSize(horizontal: false, vertical: true)

            if provider == .githubCopilot {
                // Stated plainly: the endpoint is undocumented. The request says honestly that it is Fumes asking (see
                // `ClientIdentity`), and this line used to claim the opposite.
                Text("Quota comes from an endpoint GitHub does not document. Fumes identifies itself as Fumes when it asks, and reads only your own quota. The same figures are available through the documented Copilot SDK.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error {
                ErrorText(error)
            }
        } header: {
            ProviderSectionHeader(provider: provider)
        }
        .task { await loadCopilotSource() }
        .sheet(isPresented: $showClaudeSheet) {
            ClaudeConnectSheet(
                connector: claudeProvider?.connector,
                onCancel: { showClaudeSheet = false },
                onConnect: {
                    showClaudeSheet = false
                    connectClaude()
                }
            )
        }
        .sheet(isPresented: $showTokenSheet) {
            GitHubTokenSheet(
                onCancel: { showTokenSheet = false },
                onSubmit: { token in
                    showTokenSheet = false
                    connectCopilot(using: .manualToken(token))
                }
            )
        }
    }

    @ViewBuilder
    private var connectButtons: some View {
        switch provider {
        case .claude:
            Button("Connect Claude…") { showClaudeSheet = true }
                .disabled(isConnecting)
        case .githubCopilot:
            Button("Import from GitHub CLI") { connectCopilot(using: .githubCLI) }
                .disabled(isConnecting)
            // For anybody without the GitHub CLI, who otherwise could not
            // connect at all.
            Button("Use a Personal Access Token…") { showTokenSheet = true }
                .disabled(isConnecting)
        case .codex:
            Button("Connect Codex") { connectCodex() }
                .disabled(isConnecting)
        }
    }

    /// The command line tool this provider needs, if any.
    private var tool: ExternalTool? {
        switch provider {
        case .claude: nil
        case .githubCopilot: .gh
        case .codex: .codex
        }
    }

    private var description: String {
        switch provider {
        case .claude:
            "Reads your 5-hour and weekly limits from Claude Code's status line. Fumes never touches your Claude login and does not contact Anthropic. Setup adds a status line command to ~/.claude/settings.json, after showing you the change. Needs a Pro, Max or Ultra plan."
        case .githubCopilot:
            "Uses the token `gh` already holds, or a personal access token you paste. Importing requires the GitHub CLI to be installed and signed in."
        case .codex:
            "Asks the Codex CLI for your limits through its app-server interface, so Codex keeps its own sign-in and this app never reads it. Requires Codex to be installed and signed in with ChatGPT."
        }
    }

    /// How often this provider is really polled.
    ///
    /// `minimumRefreshInterval` is `nonisolated`, so it reads straight off the
    /// registry with no `await`, and providers clamp the global interval upward.
    /// "1 minute" in the picker while Claude waits three was the least honest
    /// line in Settings, so the rate that applies is named where it applies.
    private var updateDescription: String {
        let floor = manager.registry.provider(for: provider)?.minimumRefreshInterval ?? 0
        // Claude is read from a file Claude Code writes, so the refresh interval
        // says nothing about when its figures change.
        if provider == .claude { return "When Claude Code is in use" }
        return UsageFormatting.effectiveRefreshDescription(
            interval: manager.preferences.refreshInterval, floor: floor
        )
    }

    // MARK: - Recovering

    /// A refused or missing credential needs connecting again, not retrying:
    /// retry would be answered from the remembered refusal and look like a dead
    /// button. Anything else (network, rate limit) is a plain retry.
    private var needsReconnect: Bool {
        switch state.error {
        case .notAuthenticated, .unauthorized, .keychainAccessDenied,
             .claudeSetupRequired, .claudeStatusLineReplaced: true
        default: false
        }
    }

    private func reconnect() {
        switch provider {
        case .claude:
            // Always through the sheet: it is what shows the change, and when
            // another status line has replaced ours, what will be kept.
            showClaudeSheet = true
        case .githubCopilot:
            if copilotSource == .manualToken {
                showTokenSheet = true
            } else {
                connectCopilot(using: .githubCLI)
            }
        case .codex:
            connectCodex()
        }
    }

    // MARK: - Connecting

    private var claudeProvider: ClaudeProvider? {
        manager.registry.provider(for: .claude) as? ClaudeProvider
    }

    /// Only reached from the sheet, which has shown exactly what will change.
    private func connectClaude() {
        error = nil
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await manager.connect(.claude)
            } catch {
                self.error = message(for: error)
            }
        }
    }

    private func disconnect() {
        error = nil
        Task {
            // For Claude, settings.json is restored first. When it cannot be (the
            // file is no longer valid JSON), the bridge stays so the status line
            // keeps working, and the user is told why.
            do {
                try await manager.disconnect(provider)
            } catch {
                self.error = message(for: error)
                return
            }
            copilotSource = nil
        }
    }

    /// The app is a menu bar accessory and so usually not frontmost, and a
    /// Keychain dialog would otherwise open behind whatever is fullscreen on
    /// another desktop.
    private func grantAccess() {
        error = nil
        isConnecting = true
        NSApp.activate()
        Task {
            defer { isConnecting = false }
            await manager.grantAuthorization(for: provider)
            if let stateError = manager.states[provider]?.error {
                error = stateError.fullMessage
            }
        }
    }

    private var copilotAuthenticator: GitHubAuthenticator? {
        (manager.registry.provider(for: .githubCopilot) as? GitHubCopilotProvider)?.authenticator
    }

    private func loadCopilotSource() async {
        guard provider == .githubCopilot, let authenticator = copilotAuthenticator else { return }
        copilotSource = await authenticator.credentialSource()
    }

    private func connectCopilot(using method: GitHubConnectMethod) {
        error = nil
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await manager.connectCopilot(using: method)
            } catch {
                self.error = message(for: error)
            }
            // Read again after a failure too: a refused token has been removed.
            await loadCopilotSource()
        }
    }

    private func connectCodex() {
        error = nil
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await manager.connect(.codex)
            } catch {
                self.error = message(for: error)
            }
        }
    }

    private func message(for error: Error) -> String {
        if let error = error as? GitHubAuthError, error == .githubCLINotAvailable {
            return "The GitHub CLI was not found or is not signed in. Run `gh auth login`, or choose its location below, and try again."
        }
        return ((error as? ProviderError) ?? .unknown).fullMessage
    }
}

// MARK: - Rows

/// Where a tool is run from, with a way to point at one installed elsewhere.
private struct ToolLocationRow: View {
    let tool: ExternalTool

    @State private var chosen: String?
    @State private var located: String?
    @State private var error: String?

    var body: some View {
        LabeledContent("Location of `\(tool.rawValue)`") {
            VStack(alignment: .trailing, spacing: 6) {
                Text(((chosen ?? located).map { ($0 as NSString).abbreviatingWithTildeInPath }) ?? "Not found")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(chosen ?? located ?? "")
                HStack {
                    if chosen != nil {
                        Button("Find Automatically") { choose(nil) }
                    }
                    Button("Choose Location…") { pick() }
                }
                .controlSize(.small)
            }
        }
        .onAppear(perform: load)

        if chosen != nil, located == nil {
            ErrorText("This file can no longer be used. Choose another, or let Fumes find it.")
        }
        if let error {
            ErrorText(error)
        }
    }

    private func load() {
        chosen = tool.chosenPath()
        located = tool.locate()
    }

    private func choose(_ path: String?) {
        error = tool.choose(path)
            ? nil
            : "Fumes can't use this file. It must be a program that only you or the system can change."
        load()
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.message = "Choose the \(tool.rawValue) program. `which \(tool.rawValue)` in Terminal shows where it is."
        panel.prompt = "Choose"
        // npm and version managers install into hidden folders. The link itself
        // is kept, because `node` sits beside it and not beside its target.
        panel.showsHiddenFiles = true
        panel.resolvesAliases = false
        panel.canChooseDirectories = false
        if let current = chosen ?? located {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        choose(url.path)
    }
}

private struct ProviderSectionHeader: View {
    let provider: ProviderID

    var body: some View {
        Label {
            Text(provider.displayName)
        } icon: {
            ProviderIconView(id: provider, size: 13)
        }
    }
}

/// Status, plan, polling rate, and what to do when it is broken.
///
/// Settings is where people go when something has stopped working, and this
/// used to be one line of text with no action. `ProviderError.recoverySuggestion`
/// was populated for most cases and thrown away here.
private struct ProviderDetails: View {
    let state: ProviderState
    let isConnected: Bool
    let updates: String
    let showsRecoveryAction: Bool
    let needsReconnect: Bool
    let onRetry: () -> Void
    let onReconnect: () -> Void

    var body: some View {
        LabeledContent("Status") {
            HStack(spacing: 6) {
                Circle()
                    .fill(indicatorColor)
                    .frame(width: 7, height: 7)
                Text(statusLabel)
            }
        }

        if isConnected {
            if let plan = state.usage?.planName {
                LabeledContent("Plan", value: plan)
            }

            LabeledContent("Updates", value: updates)

            if let fetchedAt = state.usage?.fetchedAt {
                LabeledContent(
                    "Last update",
                    value: UsageFormatting.relativeUpdatedString(from: fetchedAt)
                        .replacingOccurrences(of: "Updated ", with: "")
                )
            }
        }

        if isConnected, let error = state.error {
            if let suggestion = error.recoverySuggestion {
                Text(suggestion)
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsRecoveryAction {
                // A refused Keychain prompt needs reconnecting, not retrying.
                // Retry would be answered from the remembered refusal and look
                // like a dead button; reconnecting is the explicit "yes, ask me
                // again" that clears it.
                Button(needsReconnect ? "Reconnect" : "Retry") {
                    needsReconnect ? onReconnect() : onRetry()
                }
            }
        }
    }

    /// Branches on the state rather than on `enabledProviders` alone, which used
    /// to report "Connected" while a provider was still loading or had failed.
    private var statusLabel: String {
        guard isConnected else { return "Not connected" }
        switch state {
        case .notConnected: return "Not connected"
        case .connecting: return "Connecting…"
        case .loading(let previous): return previous == nil ? "Loading…" : "Updating…"
        case .loaded(let usage): return usage.unavailableReason ?? "Connected"
        case .stale(_, let error), .failed(let error): return error.userMessage
        }
    }

    private var indicatorColor: Color {
        guard isConnected else { return .secondary }
        return switch state {
        case .notConnected, .connecting, .loading: .secondary
        case .loaded: .green
        case .stale: .orange
        case .failed: .red
        }
    }
}
