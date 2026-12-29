import Foundation

/// Every failure a provider can surface.
///
/// Deliberately closed and provider agnostic: raw HTTP errors and underlying
/// system errors are mapped into these cases so that nothing from a response
/// body or an auth header can reach the UI or the logs.
public enum ProviderError: Error, Sendable, Equatable {
    case notAuthenticated
    case authenticationExpired
    case unauthorized
    /// The macOS Keychain prompt was denied or dismissed.
    /// Distinct from `unauthorized`, which is the provider refusing us.
    case keychainAccessDenied
    /// macOS would have shown a Keychain permission dialog and we declined to
    /// let it, because nothing but an explicit user action may trigger one.
    ///
    /// Distinct from `keychainAccessDenied`: nobody has refused anything, the
    /// question has simply not been asked yet.
    case keychainAuthorizationRequired
    case rateLimited(retryAfter: TimeInterval?)
    /// A refresh the user asked for was not sent, because the provider's own
    /// rate limit has not yet run out.
    ///
    /// Distinct from `rateLimited`, which is the provider answering 429 just now.
    /// This carries an absolute deadline rather than a duration so the countdown
    /// stays true for as long as the message is on screen.
    case rateLimitedUntil(Date)
    /// The provider refused this client outright (HTTP 403).
    ///
    /// Distinct from `unauthorized`: the credential may be perfectly good.
    /// Polling into a refusal is the worst possible response, so automatic
    /// refreshes stop until the user acts. Carries the provider because the
    /// right wording depends on who refused.
    case rejected(ProviderID?)
    /// Claude is enabled but Claude Code's status line does not point at Fumes'
    /// bridge. This is also what somebody updating from a version that read
    /// Claude Code's sign-in sees: that mechanism is gone, and the new one needs
    /// setting up once.
    case claudeSetupRequired
    /// Fumes was connected to Claude Code's status line, and something else has
    /// since replaced it in settings.json. Shown rather than overwritten.
    case claudeStatusLineReplaced
    /// The provider answered in a way this version of Fumes, or of a tool it
    /// drives, does not speak. Waiting does not fix it; an update does.
    case incompatible(reason: String)
    case unavailable
    case unsupportedAccount(reason: String)
    case malformedResponse
    case networkUnavailable
    case canceled
    case unknown

    /// Short sentence for the popover. Written for a developer who wants to
    /// know what to do next, not what the HTTP status was.
    public var userMessage: String {
        userMessage(now: Date())
    }

    /// - Parameter now: only `rateLimitedUntil` reads it, to say how long is
    ///   left. Taken as an argument so the popover can pass its own clock.
    public func userMessage(now: Date) -> String {
        switch self {
        case .notAuthenticated:
            "Not connected."
        case .authenticationExpired:
            "Sign-in expired."
        case .unauthorized:
            "Access was refused."
        case .keychainAccessDenied:
            "macOS did not grant access to the Keychain."
        case .keychainAuthorizationRequired:
            "Waiting for permission to read the saved credential."
        case .rateLimited:
            "Rate limited by the provider."
        case .rateLimitedUntil(let until):
            if until > now, let countdown = UsageFormatting.compactResetCountdown(for: until, now: now) {
                "Rate limited. Next try in \(countdown)."
            } else {
                "Rate limited. Trying again shortly."
            }
        case .rejected(let provider):
            "\(provider?.vendorName ?? "The provider") refused this app's request."
        case .claudeSetupRequired:
            "Claude needs to be set up again."
        case .claudeStatusLineReplaced:
            "Claude Code's status line no longer sends limits to Fumes."
        case .incompatible(let reason):
            reason
        case .unavailable:
            "The provider is unreachable."
        case .unsupportedAccount(let reason):
            reason
        case .malformedResponse:
            "The provider returned data this app did not recognize."
        case .networkUnavailable:
            "No network connection."
        case .canceled:
            "Update canceled."
        case .unknown:
            "Update failed."
        }
    }

    /// Follow-up line offering the concrete next step, when there is one.
    public var recoverySuggestion: String? {
        switch self {
        case .notAuthenticated:
            "Connect this provider in Settings."
        case .authenticationExpired:
            "Sign in again, then retry."
        case .unauthorized:
            "Reconnect the provider in Settings."
        case .keychainAccessDenied:
            "Look for a Keychain permission dialog, which may be behind another window or on another desktop, and choose Always Allow."
        case .keychainAuthorizationRequired:
            "Grant access, then choose Always Allow in the dialog macOS shows. Choosing Allow instead means being asked again next time."
        case .rateLimited, .rateLimitedUntil:
            "The next update will happen automatically."
        case .claudeSetupRequired:
            "Fumes no longer reads Claude Code's sign-in. Connect Claude in Settings to read your limits from Claude Code's status line instead."
        case .claudeStatusLineReplaced:
            "Another status line has replaced Fumes' in ~/.claude/settings.json. Open Settings to reconnect (your new one keeps working alongside) or disconnect."
        case .rejected:
            "Automatic updates are paused until you retry."
        case .malformedResponse:
            "This usually means the provider changed its API."
        case .networkUnavailable, .unavailable:
            "Showing the last known values."
        case .unsupportedAccount, .incompatible, .canceled, .unknown:
            nil
        }
    }

    /// `userMessage` and, when there is one, `recoverySuggestion` as a single
    /// sentence pair.
    ///
    /// The two are almost always wanted together, and every caller that wanted
    /// them was assembling the same `compactMap`-and-join by hand.
    public var fullMessage: String {
        fullMessage(now: Date())
    }

    public func fullMessage(now: Date) -> String {
        [userMessage(now: now), recoverySuggestion]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    /// Whether an automatic retry is worth attempting.
    public var isTransient: Bool {
        switch self {
        case .rateLimited, .rateLimitedUntil, .unavailable, .networkUnavailable, .unknown: true
        case .notAuthenticated, .authenticationExpired, .unauthorized,
             .keychainAccessDenied, .keychainAuthorizationRequired,
             .rejected, .incompatible, .unsupportedAccount, .malformedResponse,
             .claudeSetupRequired, .claudeStatusLineReplaced,
             .canceled: false
        }
    }

    /// Whether the provider refused the credential itself, so a token that was
    /// only just stored is of no use and should not be kept.
    ///
    /// A dropped connection or a rate limit says nothing about the token, and
    /// deleting a good one over a network blip would be worse than leaving it.
    public var isCredentialRejection: Bool {
        switch self {
        case .unauthorized, .notAuthenticated, .authenticationExpired, .rejected, .unsupportedAccount: true
        case .keychainAccessDenied, .keychainAuthorizationRequired,
             .rateLimited, .rateLimitedUntil, .incompatible, .malformedResponse,
             .claudeSetupRequired, .claudeStatusLineReplaced,
             .unavailable, .networkUnavailable, .canceled, .unknown: false
        }
    }

    /// How long to leave a provider alone after this failure, or nil to carry on
    /// at the normal cadence.
    ///
    /// `Retry-After` was parsed into `rateLimited` and then discarded, so a 429
    /// changed nothing and the app kept asking on schedule, which is what earns a
    /// longer ban.
    ///
    /// `rateLimitedUntil` returns nil deliberately: it describes a backoff that
    /// is already running, and a skipped request must not lengthen it.
    ///
    /// `rejected` returns nil too, because it is not a timed wait at all. The
    /// coordinator pauses the provider outright until the user acts.
    ///
    /// `networkUnavailable` returns nil deliberately. The network monitor already
    /// triggers a refresh the moment connectivity comes back, and a pause here
    /// would only delay it. `unknown` is too broad to justify one.
    ///
    /// - Parameter minimumInterval: the provider's own floor, used as the unit so
    ///   that a slow provider backs off proportionally.
    public func retryDelay(minimumInterval: TimeInterval) -> TimeInterval? {
        guard isTransient else { return nil }
        switch self {
        case .rateLimited(let retryAfter):
            // Honor the provider's own number when it gave one, but never wait
            // less than its floor.
            return max(retryAfter ?? minimumInterval * 4, minimumInterval)
        case .unavailable:
            return minimumInterval * 2
        default:
            return nil
        }
    }
}

extension ProviderID {
    /// Who runs the service, which is who a refusal actually came from.
    /// "Anthropic refused" is the honest sentence; "Claude refused" is not.
    var vendorName: String {
        switch self {
        case .claude: "Anthropic"
        case .githubCopilot: "GitHub"
        case .codex: "OpenAI"
        }
    }
}
