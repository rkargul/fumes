import Foundation
import os

/// Unified logging, one category per subsystem area.
///
/// Nothing here should ever receive a credential. `Log.redact` exists so that
/// the safe thing is also the easy thing at the call site.
public enum Log {
    private static let subsystem = "com.fumes.app"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let provider = Logger(subsystem: subsystem, category: "provider")
    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let authentication = Logger(subsystem: subsystem, category: "authentication")
    public static let notifications = Logger(subsystem: subsystem, category: "notifications")

    /// Renders a secret as a non-reversible fingerprint so that logs can show
    /// "the token changed" without ever showing the token.
    ///
    /// Only the length is kept, plus the prefix when it is one of a short list
    /// of published token class markers (`gho_`, `ghu_`, `sk-ant-`), which name
    /// the kind of token and are no part of the secret. Any other prefix could
    /// be the start of a real secret, so it is never shown.
    public static func redact(_ secret: String?) -> String {
        guard let secret, !secret.isEmpty else { return "<none>" }
        guard let prefix = knownPrefixes.first(where: { secret.hasPrefix($0) }) else {
            return "<redacted \(secret.count) chars>"
        }
        return "<\(prefix)… \(secret.count) chars>"
    }

    /// Longest first, so `github_pat_` is not mistaken for something shorter.
    private static let knownPrefixes = ["github_pat_", "sk-ant-", "gho_", "ghu_", "ghp_", "ghs_"]

    /// Strips the query string and any user and password from a URL before
    /// logging it, since tokens are sometimes carried in either.
    public static func redact(_ url: URL?) -> String {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "<none>"
        }
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.string ?? "<unprintable>"
    }
}
