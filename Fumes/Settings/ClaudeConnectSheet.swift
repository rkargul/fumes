import SwiftUI
import FumesCore

/// Shown before Claude is connected, in onboarding and in Settings.
///
/// Connecting edits a file that belongs to Claude Code, so this says exactly
/// what will change, shows the JSON that will be written, and refuses to go
/// ahead when it could not do so safely (a settings file that is not valid
/// JSON, or a status line it cannot keep running).
struct ClaudeConnectSheet: View {
    let connector: ClaudeStatusLineConnector?
    let onCancel: () -> Void
    let onConnect: () -> Void

    private enum Plan {
        case loading
        case ready(ClaudeConnectPreview)
        case refused(String)
    }

    @State private var plan = Plan.loading

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connect Claude", systemImage: "terminal")
                .font(.headline)

            Text("Claude Code can run a small command as its status line, and passes it your 5-hour and weekly limits. Fumes asks Claude Code to run a short script that Fumes keeps in its own folder. The script saves just those four numbers (two percentages and two reset times) for Fumes to read.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Text("Fumes does not read your Claude login, does not contact Anthropic, and keeps nothing else from Claude Code: no folders, prompts, session ids or costs.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            switch plan {
            case .loading:
                ProgressView().controlSize(.small)
            case .refused(let reason):
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .ready(let preview):
                change(preview)
            }

            Text("The figures update only while Claude Code is in use, and Claude Code only provides them on Pro, Max and Ultra plans, after its first reply in a session. Disconnecting puts your settings back.")
                .secondaryCaption()
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Change Settings and Connect", action: onConnect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isReady)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 460)
        .task { await load() }
    }

    private var isReady: Bool {
        if case .ready = plan { return true }
        return false
    }

    @ViewBuilder
    private func change(_ preview: ClaudeConnectPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This changes one key, \"statusLine\", in \(preview.settingsPath). Every other setting is kept, though the file may be re-indented and its keys re-ordered. A copy is saved beside it first, as \(preview.backupPrefix)…, and the three newest are kept.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal) {
                Text(preview.statusLineJSON)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))

            if let chained = preview.chainedCommand {
                Text("You already have a status line (\(chained)). It keeps running after Fumes' script, with its output unchanged.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func load() async {
        guard let connector else {
            plan = .refused("Claude is not available in this build.")
            return
        }
        do {
            plan = .ready(try connector.preview())
        } catch let error as ClaudeConnectError {
            plan = .refused(error.message)
        } catch {
            plan = .refused(ClaudeConnectError.writeFailed.message)
        }
    }
}
