import Foundation

/// Clears what earlier versions of Fumes left in the Keychain.
///
/// Fumes used to read Claude Code's OAuth token and, for a while, kept a copy of
/// it in an item of its own. Anthropic's terms say third-party apps may not
/// collect, store or intermediate Claude.ai credentials, so no copy may remain
/// on a Mac that updated from such a version.
///
/// Deleting an item can raise a Keychain dialog when its access list no longer
/// recognizes this app, and nothing may raise one unannounced. So launch only
/// tries the silent delete, and when that would have prompted, remembers it and
/// leaves the choice to a button the user presses.
public enum ClaudeLegacyToken {
    static let service = "com.fumes.claude-token"

    /// Deletes the item without ever allowing a dialog. An item that is not there
    /// is a success, so launch needs no enumeration of the Keychain, which is
    /// slow on a large one.
    /// - Returns: true when nothing remains, false when the user has to act.
    public static func removeSilently(from keychain: any KeychainAccessing) async -> Bool {
        do {
            try await keychain.delete(service: service, account: nil, allowingPrompt: false)
            return true
        } catch {
            Log.authentication.info("Old Claude token copy needs the user to remove it")
            return false
        }
    }

    /// The user asked for this, so a dialog is expected.
    public static func removeAllowingPrompt(from keychain: any KeychainAccessing) async throws {
        try await keychain.delete(service: service, account: nil, allowingPrompt: true)
    }
}
