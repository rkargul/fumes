import SwiftUI
import FumesCore

/// Manual token entry for GitHub Copilot.
///
/// `GitHubAuthenticator.useManualToken(_:)` was implemented and unit tested but
/// unreachable, so the only way to connect Copilot was to have the GitHub CLI
/// installed and signed in. Anyone without it could not connect at all.
struct GitHubTokenSheet: View {
    let onCancel: () -> Void
    let onSubmit: (String) -> Void

    @State private var token = ""

    /// What the quota endpoint needs to know who is asking.
    private static let scope = "read:user"

    private var trimmed: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var createTokenURL: URL {
        URL(string: "https://github.com/settings/tokens/new?scopes=\(Self.scope)&description=\(AppInfo.name)")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connect with a personal access token", systemImage: "key")
                .font(.headline)

            Text("Create a token with the \(Self.scope) scope, then paste it here. Use this if you do not have the GitHub CLI installed.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            // Secure so the token is not left legible on screen or captured in a
            // screenshot while somebody is being helped through this.
            SecureField("Token", text: $token)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if !trimmed.isEmpty { onSubmit(trimmed) } }

            Text("The token is stored in your Keychain. It is never written to a file, never logged, and never leaves this Mac except in requests to GitHub. If GitHub does not accept it, it is removed again.")
                .secondaryCaption()
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Link("Create a token on GitHub", destination: createTokenURL)
                    .font(.caption)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Connect") { onSubmit(trimmed) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 420)
    }
}
