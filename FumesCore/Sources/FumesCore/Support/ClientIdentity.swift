import Foundation

/// The client identity every provider request carries.
///
/// Requests identify honestly as Fumes. The endpoints may rate limit
/// non-first-party clients more aggressively; the app absorbs that through its
/// refresh floors and backoff (see `RefreshCoordinator`). Impersonating
/// official clients was removed deliberately.
///
/// Nothing here is a credential, and nothing describes the user.
public enum ClientIdentity {

    public static var userAgent: String {
        "Fumes/\(appVersion) (+https://github.com/rkargul/fumes)"
    }

    /// Codex folds this into its own user agent, so the requests it makes on our
    /// behalf say honestly who asked.
    public static let codexClientName = "fumes"

    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}
