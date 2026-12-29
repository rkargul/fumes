import Foundation

/// What the popover should render for one provider, decided without SwiftUI.
///
/// The popover held this as a `switch` over `ProviderState` inside a `ViewBuilder`,
/// which made it untestable. It is also where the throttled-refresh spinner bug
/// actually surfaced: a provider that had never succeeded showed a spinner in
/// place of the error it should have kept. The decision lives here now, and the
/// view renders what it is told.
public enum ProviderPresentation {

    /// Something the user can do about the row.
    public struct Action: Sendable, Equatable {
        public let title: String
        public let kind: Kind

        public enum Kind: Sendable, Equatable {
            /// Send them to Settings to connect the provider.
            case connect
            /// Try the same request again.
            case retry
            /// Ask macOS for the permission the provider is waiting on. Separate
            /// from `retry` because retrying is silent by design and would fail
            /// in exactly the same way.
            case grantAccess
        }

        public init(title: String, kind: Kind) {
            self.title = title
            self.kind = kind
        }
    }

    public enum Row: Sendable, Equatable {
        /// A sentence, optionally with something to do about it.
        case message(text: String, action: Action?)
        /// Work in progress, with nothing worth showing yet.
        case working(text: String)
        /// The quota rows themselves, then any account details. `note` says why
        /// they may not be current, and `action` is offered under it when the
        /// numbers will not move again without the user.
        case limits([UsageLimit], details: [UsageDetail], isStale: Bool, note: String?, action: Action?)
        /// No data at all, with the failure spelled out.
        case failure(title: String, message: String, suggestion: String?, action: Action)
    }

    public static func row(
        for state: ProviderState,
        provider: ProviderID,
        now: Date = Date(),
        refreshInterval: RefreshInterval = .fiveMinutes
    ) -> Row {
        switch state {
        case .notConnected:
            return .message(
                text: "Not connected.",
                action: Action(title: "Connect", kind: .connect)
            )

        case .connecting:
            return .working(text: "Connecting…")

        case .loading(let previous):
            guard let previous else { return .working(text: "Loading…") }
            // Numbers from before this refresh started, kept rather than
            // replaced by a spinner. Only marked stale when they are actually
            // old: a refresh in flight does not make fresh numbers stale.
            let aged = UsageFormatting.isStale(
                previous.fetchedAt, for: provider, now: now, refreshInterval: refreshInterval
            )
            return .limits(
                previous.limits, details: previous.details, isStale: aged,
                note: note(for: previous, provider: provider, aged: aged, now: now), action: nil
            )

        case .loaded(let usage):
            if let reason = usage.unavailableReason {
                return .message(text: reason, action: nil)
            }
            // A refresh that never happens produces no error, so aging has to be
            // judged from the timestamp rather than from the state.
            let aged = UsageFormatting.isStale(
                usage.fetchedAt, for: provider, now: now, refreshInterval: refreshInterval
            )
            return .limits(
                usage.limits,
                details: usage.details,
                isStale: aged,
                note: note(for: usage, provider: provider, aged: aged, now: now),
                action: nil
            )

        case .failed(.claudeSetupRequired):
            return .message(
                text: ProviderError.claudeSetupRequired.fullMessage(now: now),
                action: Action(title: "Set Up…", kind: .connect)
            )

        case .failed(.claudeStatusLineReplaced):
            return .message(
                text: ProviderError.claudeStatusLineReplaced.fullMessage(now: now),
                action: Action(title: "Open Settings…", kind: .connect)
            )

        case .stale(let usage, .rejected(let by)):
            // Updates are paused rather than failing on a schedule, so the old
            // numbers will sit here indefinitely. The note has to say so in
            // full, and the row has to offer the one thing that resumes them.
            let error = ProviderError.rejected(by)
            return .limits(
                usage.limits, details: usage.details, isStale: true,
                note: error.fullMessage(now: now),
                action: Action(title: "Retry", kind: .retry)
            )

        case .stale(let usage, let error):
            return .limits(
                usage.limits, details: usage.details, isStale: true,
                note: "\(sentence(error.userMessage(now: now))) \(ageNote(for: usage, now: now))",
                action: Self.action(for: error)
            )

        case .failed(let error):
            return .failure(
                title: "Unable to update \(provider.displayName)",
                message: error.userMessage(now: now),
                suggestion: error.recoverySuggestion,
                action: Self.action(for: error)
            )
        }
    }

    // MARK: - Tabs

    /// What a provider's tab in the popover shows while its contents may be
    /// hidden behind another tab.
    ///
    /// A tab hides what it holds, and the app exists so a quota running out is
    /// never missed. So the tab carries the headline figure, banded like the
    /// menu bar, and a badge when the provider needs looking at.
    public struct Tab: Sendable, Equatable {
        public enum Figure: Sendable, Equatable {
            /// Already the figure the user asked for, used or remaining.
            case percentage(Int)
            /// Every quota is unlimited, so nothing can run out.
            case unlimited
            /// Not reporting a figure: failed, or an account with no quota.
            case none
            /// A figure is on its way: connecting, a first load, or a window
            /// that has reset since it was last read.
            case pending
        }

        public enum Badge: Sendable, Equatable {
            /// The numbers are old but nothing needs doing.
            case stale
            /// Something needs the user: an error, a grant, a connection.
            case attention
        }

        public let figure: Figure
        public let severity: UsageSeverity
        public let badge: Badge?
        public let accessibilityLabel: String
    }

    /// The tab for one provider.
    ///
    /// The badge is read off `row(for:)` rather than decided again from the
    /// state, so a tab and the contents it hides cannot disagree about whether
    /// something is wrong. The figure follows the menu bar's headline rules,
    /// so the tab and the menu bar cannot disagree about the number.
    public static func tab(
        for state: ProviderState,
        provider: ProviderID,
        now: Date = Date(),
        thresholds: [Double],
        value: UsageValue = .used,
        refreshInterval: RefreshInterval = .fiveMinutes
    ) -> Tab {
        let badge: Tab.Badge?
        switch row(for: state, provider: provider, now: now, refreshInterval: refreshInterval) {
        case .message(_, let action):
            badge = action == nil ? nil : .attention
        case .working:
            badge = nil
        case .limits(_, _, let isStale, _, let action):
            // Numbers are still on screen, so a failed refresh that only needs
            // retrying is the same news as old data: worth a mark, not an
            // alarm. Being offline would otherwise light every tab red. Only
            // what will not resolve without the user escalates.
            if let action, action.kind != .retry {
                badge = .attention
            } else {
                badge = isStale || action != nil ? .stale : nil
            }
        case .failure:
            badge = .attention
        }

        let figure = tabFigure(for: state, now: now, value: value)
        let severity: UsageSeverity
        if case .percentage = figure {
            severity = UsageFormatting.severity(
                for: state, thresholds: thresholds, window: .headline, now: now
            )
        } else {
            severity = .unknown
        }

        var label = provider.displayName
        switch figure {
        case .percentage(let shown):
            label += value == .used ? ", \(shown)% used" : ", \(shown)% remaining"
        case .unlimited: label += ", unlimited"
        case .none: label += ", no usage figure"
        case .pending: label += ", updating"
        }
        switch badge {
        case .attention: label += ", needs attention"
        case .stale: label += ", may be out of date"
        case nil: break
        }

        return Tab(figure: figure, severity: severity, badge: badge, accessibilityLabel: label)
    }

    private static func tabFigure(
        for state: ProviderState, now: Date, value: UsageValue
    ) -> Tab.Figure {
        switch state {
        case .notConnected, .failed:
            return .none
        case .connecting, .loading(nil):
            return .pending
        case .loading(let usage?), .loaded(let usage), .stale(let usage, _):
            if usage.unavailableReason != nil { return .none }
            guard let headline = usage.headlineLimit, let percentage = headline.percentage else {
                return usage.isEntirelyUnlimited ? .unlimited : .none
            }
            // Same call as the menu bar: a figure from before a reset is no
            // longer true, and an old alarming number is worse than none.
            if UsageFormatting.hasReset(headline, now: now) { return .pending }
            return .percentage(DisplayedPercentage.figure(percentage, as: value))
        }
    }

    /// Which tab the popover opens on.
    ///
    /// The one the user last picked, as long as it is still enabled; otherwise
    /// the first enabled provider. Never the provider in trouble: moving the
    /// view out from under the user is worse than the badge pointing there.
    public static func selectedTab(
        stored: ProviderID?, among enabled: [ProviderID]
    ) -> ProviderID? {
        if let stored, enabled.contains(stored) { return stored }
        return enabled.first
    }

    // MARK: - Helpers

    private static func action(for error: ProviderError) -> Action {
        switch error {
        case .notAuthenticated, .claudeSetupRequired, .claudeStatusLineReplaced:
            Action(title: "Connect", kind: .connect)
        case .keychainAuthorizationRequired:
            // The refresh path never prompts, so retrying would fail identically.
            // Only an explicit grant can move this forward.
            Action(title: "Grant Access", kind: .grantAccess)
        case .rejected:
            // Retry is the user action that lifts the pause. Spelled out rather
            // than left to `default` because it is load-bearing here.
            Action(title: "Retry", kind: .retry)
        default:
            Action(title: "Retry", kind: .retry)
        }
    }

    /// The text with a full stop on the end if it has no closing punctuation,
    /// so another sentence can follow it.
    private static func sentence(_ text: String) -> String {
        guard let last = text.last, !".!?…".contains(last) else { return text }
        return text + "."
    }

    /// What sits under a provider's figures: how old they are, when that is worth
    /// saying. For Claude it is always said, with why, since its age is the only
    /// thing that tells you how far to trust a reading: Fumes hears from Claude
    /// only while Claude Code is in use.
    private static func note(
        for usage: ProviderUsage, provider: ProviderID, aged: Bool, now: Date
    ) -> String? {
        if provider.ageReflectsActivity {
            // A session read from Claude Code always has a reset date. Without
            // one it is the 0% assumed after a reset, and use on claude.ai or
            // another Mac would not show in it, so the popover says so.
            if usage.limits.contains(where: { $0.window == .session && $0.resetDate == nil }) {
                return "\(ageNote(for: usage, now: now)) The 5-hour session has reset. New figures arrive when you next use Claude Code."
            }
            return "\(ageNote(for: usage, now: now)) Claude's figures update only while Claude Code is in use."
        }
        return aged ? ageNote(for: usage, now: now) : nil
    }

    private static func ageNote(for usage: ProviderUsage, now: Date) -> String {
        let relative = UsageFormatting
            .relativeUpdatedString(from: usage.fetchedAt, now: now)
            .replacingOccurrences(of: "Updated ", with: "")
        return "Last updated \(relative)."
    }
}
