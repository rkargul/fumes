import AppKit
import SwiftUI
import FumesCore

/// What the app does with your data, and the few actions that follow from it.
///
/// This used to be static prose. Prose that states where data lives is more
/// convincing when it can take you there.
struct PrivacySections: View {
    @Bindable var manager: UsageManager
    let onShowFirstRun: () -> Void

    @State private var confirmingReset = false
    @State private var removalError: String?

    private let points = [
        "Your GitHub credential stays on this Mac, in the macOS Keychain.",
        "Fumes never reads or stores your Claude login. Claude's limits come from Claude Code's status line.",
        "Your usage data stays on this Mac.",
        "There is no analytics, telemetry, or remote logging.",
        "There is no account and no server belonging to this app.",
        "Requests go directly to GitHub, or to OpenAI through your Codex CLI, never through a proxy. Fumes sends nothing to Anthropic."
    ]

    var body: some View {
        Group {
            Section("Privacy") {
                ForEach(points, id: \.self) { point in
                    Label(point, systemImage: "checkmark.shield")
                        .font(.callout)
                }
            }

            Section("Stored on this Mac") {
                Text("The last known usage values, in Application Support. No provider responses and no usage history are kept. With Claude connected, the folder also holds the small status line script and the last four numbers it received (never anything else from Claude Code). Deleting the folder by hand can break your Claude Code status line: disconnect Claude in Providers instead.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                Button("Show Data Folder in Finder") { Self.revealDataFolder() }
            }

            if manager.hasLegacyClaudeToken {
                Section("Old Claude token") {
                    Text("An earlier version of Fumes kept a copy of a Claude token in your Keychain. Fumes no longer uses it, and the copy should not remain. macOS may ask you to confirm the removal.")
                        .secondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Remove Old Claude Token") {
                        removalError = nil
                        // The dialog, if any, opens behind a menu bar app.
                        NSApp.activate()
                        Task {
                            do {
                                try await manager.removeLegacyClaudeToken()
                            } catch {
                                removalError = ((error as? ProviderError) ?? .unknown).fullMessage
                            }
                        }
                    }
                    if let removalError { ErrorText(removalError) }
                }
            }

            Section("Reset") {
                Button("Show First-Run Setup Again", action: onShowFirstRun)
                Text("Reopens the welcome window. Nothing is disconnected.")
                    .secondaryCaption()

                Button("Reset Display Settings…") { confirmingReset = true }
                // Scoped on purpose; see `Preferences.resetDisplaySettings()`.
                Text("Puts the menu bar, notification and refresh options back to their defaults. Your connected providers and your sign-ins are left alone.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .confirmationDialog(
            "Reset display settings?",
            isPresented: $confirmingReset,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) {
                manager.preferences.resetDisplaySettings()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Providers stay connected.")
        }
    }

    /// Reveals the folder when it exists, and its parent when nothing has been
    /// written yet. Never creates it: `LegacyMigration` reads its existence as
    /// evidence of a previous install.
    private static func revealDataFolder() {
        let folder = FumesStorage.directoryURL
        if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            NSWorkspace.shared.open(folder.deletingLastPathComponent())
        }
    }
}
