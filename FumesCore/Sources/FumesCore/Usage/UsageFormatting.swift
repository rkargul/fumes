import Foundation

/// One of a provider's windows, resolved to the limit it names.
///
/// No longer the stored preference or the thing a picker lists; `MenuBarWindows`
/// is both of those. This is what a single figure is drawn from, which is why it
/// carries no display name and no longer needs to be `Codable`.
public enum MenuBarWindow: String, Sendable {
    /// Whatever is closest to running out.
    case headline
    /// Claude's five hour session, falling back to the headline for a provider
    /// that has no short window.
    case short
    /// The weekly window closest to running out, or a monthly one for a
    /// provider with no weekly window.
    case long

    func limit(in usage: ProviderUsage) -> UsageLimit? {
        switch self {
        case .headline: usage.headlineLimit
        case .short: usage.shortWindowLimit
        case .long: usage.longWindowLimit
        }
    }
}

/// Which windows the user asked the menu bar to report.
///
/// Separate from `MenuBarWindow`, which names exactly one window and is what
/// every figure is ultimately drawn from. This is the question the settings
/// picker asks, and it has an answer that `MenuBarWindow` cannot express:
/// both at once.
///
/// The raw values deliberately match `MenuBarWindow`'s, and the property is
/// stored under the same `menuBarWindow` key, so a preference written before
/// `both` existed still decodes to the window it named.
public enum MenuBarWindows: String, Codable, Sendable, CaseIterable, Identifiable {
    case headline
    case short
    case long
    /// The short window and the long one together, arranged by `MenuBarLayout`.
    case both

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .headline: "Closest to running out"
        case .short: "5-hour session"
        case .long: "Weekly"
        case .both: "Both"
        }
    }

    /// The single window to draw, or nil when both were asked for.
    var single: MenuBarWindow? {
        switch self {
        case .headline: .headline
        case .short: .short
        case .long: .long
        case .both: nil
        }
    }
}

/// Whether a figure counts what has been spent or what is left.
///
/// Named for the question rather than for a surface: the menu bar and the
/// popover each hold their own answer to it.
public enum UsageValue: String, Codable, Sendable, CaseIterable, Identifiable {
    case used
    case remaining

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .used: "Used"
        case .remaining: "Remaining"
        }
    }
}

/// How two windows are arranged, once both have been asked for.
///
/// Only about arrangement. Which windows are shown is `MenuBarWindows`, and
/// this used to decide both, which is why choosing two lines silently
/// overrode the window the user had picked.
public enum MenuBarLayout: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Both figures on one line, the short window first.
    case oneLine
    /// The short window above the long one.
    case twoLines

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .oneLine: "Side by side"
        case .twoLines: "Stacked"
        }
    }
}

/// How large the menu bar text is drawn. Point sizes live in the app layer,
/// which is the only part that draws anything.
public enum MenuBarTextSize: String, Codable, Sendable, CaseIterable, Identifiable {
    case small
    case medium
    case large

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}

/// Everything the user has chosen about how the menu bar reads.
///
/// Bundled rather than passed as eight arguments, so a new option cannot be
/// added in one call site and forgotten in another, and so the settings preview
/// is guaranteed to be styled exactly like the real thing.
public struct MenuBarStyle: Sendable, Equatable {
    public var showProviderDots: Bool
    public var showPercentages: Bool
    public var showResetCountdown: Bool
    /// How the two windows are arranged. Consulted only when `windows` is
    /// `.both`; with one window there is nothing to arrange.
    public var layout: MenuBarLayout
    public var windows: MenuBarWindows
    public var value: UsageValue
    public var thresholds: [Double]
    /// How often data is refreshed, which decides when it has aged into
    /// "stale". Defaults to the app's default so existing callers keep the
    /// fifteen minute behaviour they had.
    public var refreshInterval: RefreshInterval

    public init(
        showProviderDots: Bool = true,
        showPercentages: Bool = true,
        showResetCountdown: Bool = false,
        layout: MenuBarLayout = .twoLines,
        windows: MenuBarWindows = .headline,
        value: UsageValue = .used,
        thresholds: [Double] = ThresholdTracker.defaultThresholds,
        refreshInterval: RefreshInterval = .fiveMinutes
    ) {
        self.showProviderDots = showProviderDots
        self.showPercentages = showPercentages
        self.showResetCountdown = showResetCountdown
        self.layout = layout
        self.windows = windows
        self.value = value
        self.thresholds = thresholds
        self.refreshInterval = refreshInterval
    }

    public init(preferences: Preferences) {
        self.init(
            showProviderDots: preferences.showProviderDots,
            showPercentages: preferences.showPercentages,
            showResetCountdown: preferences.showResetCountdown,
            layout: preferences.menuBarLayout,
            windows: preferences.menuBarWindow,
            value: preferences.menuBarValue,
            thresholds: preferences.thresholds,
            refreshInterval: preferences.refreshInterval
        )
    }
}

/// Text shown in the menu bar and popover.
///
/// Pure string logic, kept out of the views so it can be tested and so the
/// wording stays consistent between the two surfaces.
public enum UsageFormatting {

    // MARK: - Menu bar

    /// Menu bar sized countdown to a reset, for example `2h14m`.
    ///
    /// Deliberately terser than `resetDescription`, which is written for the
    /// popover where there is room for words. Minute granularity is enough
    /// because the menu bar only redraws once a minute.
    ///
    /// Returns nil when there is nothing honest to say: no reset date at all.
    static func compactResetCountdown(for date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }

        return switch ResetInterval(seconds: date.timeIntervalSince(now)) {
        case .passed: "now"
        case .minutes(let minutes): "\(minutes)m"
        case .hoursAndMinutes(let hours, let minutes):
            minutes == 0 ? "\(hours)h" : "\(hours)h\(minutes)m"
        // Beyond a day, hours are noise. Copilot's monthly window lives here.
        case .days(let days): "\(days)d"
        }
    }

    /// A countdown bucketed the way both of this file's countdown strings bucket
    /// it.
    ///
    /// The two wordings differ on purpose, `2h14m` for the menu bar against
    /// `Resets in 2h 14m` for the popover, but the arithmetic choosing between
    /// minutes, hours plus minutes, and days was written out twice and had to
    /// stay in step by hand.
    private enum ResetInterval {
        case passed
        case minutes(Int)
        case hoursAndMinutes(hours: Int, minutes: Int)
        case days(Int)

        init(seconds: TimeInterval) {
            guard seconds > 0 else {
                self = .passed
                return
            }

            // One rounding for every bucket: whole minutes, rounded up, and
            // only then split into days, hours and minutes. Rounding up means
            // 30 seconds left never reads 0m. Doing it once, before choosing a
            // bucket, is what keeps 59m01s from reading "60m": it is 60
            // minutes, and 60 minutes is "1h". Each label then holds for
            // exactly one minute on either side of the hour.
            let totalMinutes = (seconds / 60).rounded(.up).saturatedInt
            if totalMinutes < 60 {
                self = .minutes(totalMinutes)
            } else if totalMinutes < 1440 {
                self = .hoursAndMinutes(hours: totalMinutes / 60, minutes: totalMinutes % 60)
            } else {
                self = .days(totalMinutes / 1440)
            }
        }
    }

    /// Separator between a percentage and its countdown.
    static let countdownSeparator = " \u{00B7} "

    /// Compact per-provider fragment, for example `C 32%`.
    ///
    /// States are deliberately terse and distinguishable at a glance:
    /// a number when known, `—` when the last update failed, `?` when the
    /// provider is not connected.
    /// - Parameter showResetCountdown: appends the time until the shown window
    ///   resets. Only ever added to a state that is actually reporting a
    ///   number, since a countdown next to an error or a placeholder would
    ///   imply data we do not have.
    static func menuBarFragment(
        for state: ProviderState,
        provider: ProviderID,
        showAbbreviation: Bool,
        showPercentage: Bool,
        showResetCountdown: Bool = false,
        window: MenuBarWindow = .headline,
        value: UsageValue = .used,
        now: Date = Date()
    ) -> String {
        let prefix = showAbbreviation ? "\(provider.menuBarMark) " : ""

        func withCountdown(_ text: String, _ usage: ProviderUsage) -> String {
            guard showResetCountdown,
                  let countdown = compactResetCountdown(
                      for: window.limit(in: usage)?.resetDate, now: now
                  ) else { return text }
            return text + countdownSeparator + countdown
        }

        switch state {
        case .notConnected:
            return "\(prefix)?"
        case .connecting:
            return "\(prefix)…"
        case .failed:
            // An em dash reads as "no value", which is more honest than 0%.
            return "\(prefix)\u{2014}"
        case .loading(let previous):
            guard let previous,
                  let percentage = displayPercentage(previous, window: window),
                  !hasReset(window.limit(in: previous), now: now) else {
                return "\(prefix)…"
            }
            return withCountdown(
                prefix + format(percentage, showPercentage: showPercentage, as: value), previous
            )
        case .loaded(let usage), .stale(let usage, _):
            guard let percentage = displayPercentage(usage, window: window) else {
                // An unlimited plan cannot run out; an account that reports no
                // quota is simply unknown. Opposite meanings, distinct glyphs.
                // Neither gets a countdown: nothing is counting down.
                return usage.isEntirelyUnlimited
                    ? "\(prefix)\u{221E}"
                    : "\(prefix)\u{2013}"
            }
            // The window has reset since this figure was fetched, so it is no
            // longer true. Show a pending glyph rather than an old, possibly
            // alarming number until the next poll brings the real one.
            if hasReset(window.limit(in: usage), now: now) {
                return "\(prefix)…"
            }
            return withCountdown(
                prefix + format(percentage, showPercentage: showPercentage, as: value), usage
            )
        }
    }

    /// True once a limit's reset moment has passed, so any figure it carries
    /// describes the window that just ended.
    public static func hasReset(_ limit: UsageLimit?, now: Date) -> Bool {
        guard let reset = limit?.resetDate else { return false }
        return reset <= now
    }

    /// Spacing between providers. Wide enough to read as a break without a divider.
    public static let separator = "   "

    /// Spacing between two windows of the SAME provider, side by side.
    ///
    /// Deliberately much narrower than `separator`: one space against three is
    /// what makes two figures read as one provider's pair rather than as two
    /// providers standing next to each other.
    static let windowSeparator = " "

    /// How a segment should be drawn, without naming a color.
    ///
    /// The decision lives here so it is testable, and so `MenuBarController` is
    /// left mapping two roles onto two `NSColor`s rather than holding banding
    /// logic of its own.
    public enum MenuBarEmphasis: Sendable, Equatable {
        /// Standard label color. The menu bar stays calm while you work.
        case normal
        /// The only state that earns color.
        case critical
    }

    /// One provider's slice of the menu bar title, with the styling that slice
    /// should get.
    ///
    /// Exists because the menu bar previously took the single worst severity
    /// across all providers and applied it to the whole string, so a critical
    /// Claude turned a perfectly healthy Copilot red. Each provider now carries
    /// its own severity and its own staleness.
    public struct MenuBarSegment: Sendable, Equatable {

        /// What separates this segment from the one before it.
        ///
        /// The row used to be joined on the index alone, which was enough while
        /// every segment was a different provider. Side by side puts two
        /// windows of one provider next to each other, and those two need a
        /// narrower gap than two providers do.
        public enum Lead: Sendable, Equatable {
            /// First in the row; nothing precedes it.
            case none
            /// A new provider begins here.
            case provider
            /// Another window of the provider already named to the left.
            case sibling
        }

        public let providerID: ProviderID
        public let text: String
        public let severity: UsageSeverity
        public let isStale: Bool
        /// How many UTF-16 units at the front of `text` are the provider mark
        /// and its trailing space, or zero when the mark is switched off.
        ///
        /// The mark is tinted by provider and the figure by severity, so the
        /// drawing code has to know where one ends and the other begins. Length
        /// rather than a range because the mark is always the prefix.
        public let markLength: Int
        public let lead: Lead

        /// What to draw ahead of this segment; empty for the first one.
        ///
        /// Owned here rather than by each drawing surface, so the menu bar and
        /// the settings preview cannot space a row differently.
        public var leadingSeparator: String {
            switch lead {
            case .none: ""
            case .provider: separator
            case .sibling: windowSeparator
            }
        }

        public var emphasis: MenuBarEmphasis {
            severity == .critical ? .critical : .normal
        }
    }

    /// One row of segments, a figure per provider for a single window.
    private static func segments(
        entries: [(id: ProviderID, state: ProviderState)],
        style: MenuBarStyle,
        window: MenuBarWindow,
        now: Date
    ) -> [MenuBarSegment] {
        entries.enumerated().map { index, entry in
            segment(
                for: entry, window: window, lead: index == 0 ? .none : .provider,
                marked: true, style: style, now: now
            )
        }
    }

    /// One provider's figure for one window.
    ///
    /// Extracted because a row is no longer always one segment per provider:
    /// side by side builds two from the same entry, and both have to be
    /// colored and marked by identical rules. `marked` is false for the second
    /// figure of a pair, which shares the first one's provider mark.
    private static func segment(
        for entry: (id: ProviderID, state: ProviderState),
        window: MenuBarWindow,
        lead: MenuBarSegment.Lead,
        marked: Bool,
        style: MenuBarStyle,
        now: Date
    ) -> MenuBarSegment {
        let showAbbreviation = marked && style.showProviderDots
        return MenuBarSegment(
            providerID: entry.id,
            text: menuBarFragment(
                for: entry.state, provider: entry.id,
                showAbbreviation: showAbbreviation, showPercentage: style.showPercentages,
                showResetCountdown: style.showResetCountdown, window: window,
                value: style.value, now: now
            ),
            // Colored from the window it is actually showing. A red weekly
            // figure must not turn a healthy session figure red beside it.
            severity: severity(
                for: entry.state, thresholds: style.thresholds, window: window, now: now
            ),
            isStale: isOutOfDate(
                entry.state, for: entry.id,
                now: now, refreshInterval: style.refreshInterval
            ),
            markLength: showAbbreviation
                ? (entry.id.menuBarMark as NSString).length + 1
                : 0,
            lead: lead
        )
    }

    /// The menu bar title split into the lines it should be drawn on.
    ///
    /// Which windows are shown and how they are arranged are two separate
    /// questions, `style.windows` and `style.layout`. They used to be one, so
    /// asking for two lines silently overrode the window that had been picked
    /// and there was no way to see both windows on a single line.
    ///
    /// Both windows collapse back to one row when no connected provider reports
    /// a long window distinct from its short one, so asking for both cannot
    /// leave a blank line under an account with nothing to put there.
    public static func menuBarRows(
        entries: [(id: ProviderID, state: ProviderState)],
        style: MenuBarStyle,
        now: Date = Date()
    ) -> [[MenuBarSegment]] {
        func row(
            _ entries: [(id: ProviderID, state: ProviderState)], _ window: MenuBarWindow
        ) -> [MenuBarSegment] {
            segments(entries: entries, style: style, window: window, now: now)
        }

        func onlyRow(_ segments: [MenuBarSegment]) -> [[MenuBarSegment]] {
            segments.isEmpty ? [] : [segments]
        }

        // A provider with no long window keeps its place among the short
        // figures and is simply absent from the long ones, rather than being
        // given a placeholder for a quota it does not have.
        let withLongWindow = entries.filter { $0.state.usage?.longWindowLimit != nil }

        guard let single = style.windows.single else {
            guard !withLongWindow.isEmpty else { return onlyRow(row(entries, .short)) }

            return switch style.layout {
            case .twoLines: [row(entries, .short), row(withLongWindow, .long)]
            case .oneLine: onlyRow(sideBySideRow(entries, style: style, now: now))
            }
        }

        return onlyRow(row(entries, single))
    }

    /// Both windows on one line: each provider's short figure, then its long
    /// one under the same mark.
    ///
    /// The pair shares a single provider mark, which is why the second segment
    /// asks for no abbreviation and leads with `windowSeparator`. Two segments
    /// rather than one merged string is what keeps each figure colored by its
    /// own window's severity.
    private static func sideBySideRow(
        _ entries: [(id: ProviderID, state: ProviderState)],
        style: MenuBarStyle,
        now: Date
    ) -> [MenuBarSegment] {
        var segments: [MenuBarSegment] = []

        for entry in entries {
            func add(_ window: MenuBarWindow, lead: MenuBarSegment.Lead, marked: Bool) {
                segments.append(segment(
                    for: entry, window: window, lead: lead, marked: marked,
                    style: style, now: now
                ))
            }

            add(.short, lead: segments.isEmpty ? .none : .provider, marked: true)
            if entry.state.usage?.longWindowLimit != nil {
                add(.long, lead: .sibling, marked: false)
            }
        }

        return segments
    }

    /// Spoken description of the whole menu bar item.
    ///
    /// Pure, so the wording is testable, and so the controller stops walking
    /// `menuBarEntries` twice more per redraw just to build it.
    ///
    /// - Parameter appName: taken as an argument rather than hardcoded, because
    ///   the string appears in VoiceOver and drifted out of date once already.
    /// - Parameter isConnected: whether any provider is connected, shown or not.
    public static func accessibilityDescription(
        entries: [(id: ProviderID, state: ProviderState)],
        appName: String,
        isConnected: Bool = false,
        refreshInterval: RefreshInterval = .fiveMinutes,
        now: Date = Date()
    ) -> String {
        guard !entries.isEmpty else {
            return "\(appName). " + (isConnected ? "No providers shown in the menu bar." : "No providers connected.")
        }

        // As in the menu bar, a figure from before the reset is not shown any more.
        func summary(_ limit: UsageLimit) -> String {
            if !limit.isUnlimited, limit.percentage != nil, hasReset(limit, now: now) {
                return "has reset, waiting for new figures"
            }
            return usageSummary(for: limit)
        }

        let parts = entries.map { entry -> String in
            guard let usage = entry.state.usage, let limit = usage.headlineLimit else {
                return "\(entry.id.displayName): \(entry.state.error?.userMessage ?? "no data")"
            }
            // Both windows are spoken whenever both exist, since a reading of
            // the session alone is exactly the thing the second line was added
            // to stop hiding.
            guard let short = usage.shortWindowLimit, let long = usage.longWindowLimit else {
                return "\(entry.id.displayName): \(summary(limit))"
            }
            return "\(entry.id.displayName): \(short.name), \(summary(short))."
                + " \(long.name), \(summary(long))"
        }

        // Aging is a function of elapsed time, not of the last refresh failing,
        // so it is judged from the timestamps rather than from the states.
        let isAging = entries.contains { entry in
            guard entry.state.usage != nil else { return false }
            return isOutOfDate(entry.state, for: entry.id, now: now, refreshInterval: refreshInterval)
        }

        return "\(appName). " + parts.joined(separator: ". ")
            + (isAging ? " Data may be out of date." : "")
    }

    /// Menu bar shows usage used, matching the notification thresholds.
    private static func displayPercentage(
        _ usage: ProviderUsage, window: MenuBarWindow = .headline
    ) -> Double? {
        window.limit(in: usage)?.percentage
    }

    /// Renders a used percentage as the figure the user asked to see.
    ///
    /// Severity is judged on what has been spent whichever way this is set, so
    /// a menu bar counting down from 100 still turns red on the way out. The
    /// number itself comes from `DisplayedPercentage`, the same as the popover
    /// and notifications, so the surfaces cannot disagree by one.
    private static func format(
        _ usedPercentage: Double, showPercentage: Bool, as value: UsageValue
    ) -> String {
        let shown = DisplayedPercentage.figure(usedPercentage, as: value)
        return showPercentage ? "\(shown)%" : "\(shown)"
    }

    /// Severity banded by the user's own notification thresholds.
    public static func severity(
        for state: ProviderState,
        thresholds: [Double],
        window: MenuBarWindow = .headline,
        now: Date = Date()
    ) -> UsageSeverity {
        guard let usage = state.usage, let limit = window.limit(in: usage) else { return .unknown }
        // A window that has already reset is not in danger any more, whatever
        // the figure fetched before the reset says.
        if hasReset(limit, now: now) { return .unknown }
        return limit.severity(thresholds: thresholds)
    }

    /// How to color a single app-wide glyph.
    ///
    /// The figures are colored per provider, but one icon cannot be. It takes
    /// the worst severity being shown, so it can only ever over-warn, never
    /// under-warn.
    public struct MenuBarIconStyle: Sendable, Equatable {
        public let severity: UsageSeverity
        public let isStale: Bool

        public init(severity: UsageSeverity, isStale: Bool) {
            self.severity = severity
            self.isStale = isStale
        }
    }

    /// - Note: stale only when *every* shown provider is stale. Dimming the app
    ///   glyph while one provider is still reporting fresh numbers would call the
    ///   whole item untrustworthy when it is not.
    public static func menuBarIconStyle(
        for segments: [MenuBarSegment]
    ) -> MenuBarIconStyle {
        guard !segments.isEmpty else {
            return MenuBarIconStyle(severity: .unknown, isStale: false)
        }
        return MenuBarIconStyle(
            severity: segments.map(\.severity).max() ?? .unknown,
            isStale: segments.allSatisfy(\.isStale)
        )
    }

    // MARK: - Refresh

    /// How often a provider is really polled, given the chosen interval and that
    /// provider's own floor.
    ///
    /// The interval picker is a single global setting, but providers clamp it
    /// upward (`UsageProvider.minimumRefreshInterval`), so "1 minute" was a
    /// promise the app could not keep for Claude. Naming the rate where it
    /// applies is more useful than one disclaimer under the picker.
    public static func effectiveRefreshDescription(
        interval: RefreshInterval,
        floor: TimeInterval
    ) -> String {
        guard let chosen = interval.seconds else { return "Only when you ask" }

        let effective = max(chosen, max(0, floor))
        let phrase = "Every \(durationPhrase(effective))"
        // Only mention the floor when it is actually the binding constraint.
        return effective > chosen ? phrase + " (this provider's own limit)" : phrase
    }

    private static func durationPhrase(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        guard total >= 60 else { return total == 1 ? "1 second" : "\(total) seconds" }

        let minutes = total / 60
        let remainder = total % 60
        let minutePart = minutes == 1 ? "1 minute" : "\(minutes) minutes"
        return remainder == 0 ? minutePart : "\(minutePart) \(remainder)s"
    }

    // MARK: - Popover

    /// "Updated 32 seconds ago". Deliberately explicit while data is fresh so
    /// the app does not look frozen, and coarser once it is old.
    public static func relativeUpdatedString(from date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never updated" }
        let seconds = max(0, now.timeIntervalSince(date))

        switch seconds {
        case ..<5:
            return "Updated just now"
        case ..<60:
            return "Updated \(seconds.saturatedInt) seconds ago"
        case ..<120:
            return "Updated 1 minute ago"
        case ..<3600:
            return "Updated \((seconds / 60).saturatedInt) minutes ago"
        case ..<7200:
            return "Updated 1 hour ago"
        case ..<86400:
            return "Updated \((seconds / 3600).saturatedInt) hours ago"
        default:
            let days = (seconds / 86400).saturatedInt
            return days == 1 ? "Updated 1 day ago" : "Updated \(days) days ago"
        }
    }

    /// The least age, in seconds, at which data is ever called stale.
    private static let minimumStaleAge: TimeInterval = 900

    /// How old data may get before the UI calls it stale, for a refresh
    /// setting: twice the interval, so one missed refresh is not an alarm, and
    /// never less than fifteen minutes.
    ///
    /// Manual mode refreshes only when asked, so age alone says little; it is
    /// judged against a generous fixed bound instead of always reading stale.
    static func staleThreshold(for refreshInterval: RefreshInterval) -> TimeInterval {
        guard let seconds = refreshInterval.seconds else { return 6 * 3600 }
        return max(minimumStaleAge, 2 * seconds)
    }

    /// Whether the menu bar should dim a provider. A provider exempt from aging
    /// would otherwise never dim, so for it a failed refresh is enough.
    static func isOutOfDate(
        _ state: ProviderState,
        for provider: ProviderID,
        now: Date,
        refreshInterval: RefreshInterval
    ) -> Bool {
        if provider.ageReflectsActivity, case .stale = state { return true }
        return isStale(state.usage?.fetchedAt, for: provider, now: now, refreshInterval: refreshInterval)
    }

    /// As `isStale(_:now:refreshInterval:)`, except for a provider whose data
    /// only moves with the user's own activity (Claude), where age alone never
    /// makes a reading stale.
    public static func isStale(
        _ date: Date?,
        for provider: ProviderID,
        now: Date = Date(),
        refreshInterval: RefreshInterval = .fiveMinutes
    ) -> Bool {
        if provider.ageReflectsActivity, date != nil { return false }
        return isStale(date, now: now, refreshInterval: refreshInterval)
    }

    /// Data older than `staleThreshold(for:)` is called out as stale in the UI.
    public static func isStale(
        _ date: Date?,
        now: Date = Date(),
        refreshInterval: RefreshInterval = .fiveMinutes
    ) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) > staleThreshold(for: refreshInterval)
    }

    /// "Resets in 2h 14m" for anything soon, an explicit day and time further
    /// out, because "resets in 12 days" is harder to act on than "Thursday".
    public static func resetDescription(
        for date: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let date else { return nil }
        return describe(date, now: now, calendar: calendar, verb: "Resets", passed: "Resetting now")
    }

    /// "runs out ~40m early", only when the quota is on course to run out before
    /// it resets. Approximate, because it extrapolates an average.
    ///
    /// Lower case and short because it rides on the end of the reset line,
    /// "Resets in 4h 22m · runs out ~1h 29m early", rather than taking a line
    /// of its own: "early" only means anything next to the reset it is early
    /// for, and the extra line made the tallest popover tab taller still.
    public static func paceDescription(for pace: UsagePace?) -> String? {
        guard let lead = pace?.runsOutBeforeReset else { return nil }
        let amount = switch ResetInterval(seconds: lead) {
        case .passed: "0m"
        case .minutes(let minutes): "\(minutes)m"
        case .hoursAndMinutes(let hours, let minutes):
            minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        case .days(let days): "\(days)d"
        }
        return "runs out ~\(amount) early"
    }

    /// "Next expires Thursday 14:00", for the soonest of several things that
    /// run out, such as Codex's reset credits.
    public static func nextExpiryDescription(
        for date: Date?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let date else { return nil }
        return describe(date, now: now, calendar: calendar, verb: "Next expires", passed: "Expiring now")
    }

    private static func describe(
        _ date: Date, now: Date, calendar: Calendar, verb: String, passed: String
    ) -> String {
        switch ResetInterval(seconds: date.timeIntervalSince(now)) {
        case .passed: passed
        case .minutes(let minutes): "\(verb) in \(minutes)m"
        case .hoursAndMinutes(let hours, let minutes):
            minutes == 0 ? "\(verb) in \(hours)h" : "\(verb) in \(hours)h \(minutes)m"
        case .days(let days):
            // Within the week a weekday and a time is the most actionable
            // thing to say. Past it the weekday alone is ambiguous, so it
            // becomes a date.
            "\(verb) \(localized(date, template: days <= 6 ? "EEEE HH:mm" : "d MMMM", calendar: calendar))"
        }
    }

    /// A date in the user's locale, from a template rather than a fixed format,
    /// so the field order follows their region.
    private static func localized(
        _ date: Date, template: String, calendar: Calendar
    ) -> String {
        FormatterCache.shared.dateFormatter(
            template: template, calendar: calendar, locale: .current
        ).string(from: date)
    }

    /// Describes a quota in the provider's own units, never as tokens unless
    /// the provider actually reports tokens.
    public static func quantityDescription(
        for limit: UsageLimit,
        locale: Locale = .current
    ) -> String? {
        if limit.isUnlimited { return "Unlimited" }
        guard let used = limit.used, let total = limit.limit else { return nil }

        let number = FormatterCache.shared.wholeNumberFormatter(locale: locale)

        guard let usedString = number.string(from: NSNumber(value: used)),
              let totalString = number.string(from: NSNumber(value: total)) else {
            return nil
        }

        return switch limit.unit {
        case .currency: "\(usedString) of \(totalString)"
        case .percentage: nil
        default: "\(usedString) of \(totalString) \(limit.unit.noun)"
        }
    }

    /// Headline figure for a provider row, for example "68% used".
    ///
    /// One figure, not both. Printing "68% used, 32% remaining" said the same
    /// thing twice in the space of a 320 point popover, so which half to keep
    /// is now the user's choice.
    public static func usageSummary(for limit: UsageLimit, as value: UsageValue = .used) -> String {
        if limit.isUnlimited { return "Unlimited" }
        guard let percentage = limit.percentage else { return "Usage not reported" }

        // Past the ceiling, "remaining" is meaningless and the number that
        // matters is what is now being paid for.
        if let overage = limit.overage, overage > 0 {
            let amount = overage.rounded().saturatedInt
            let noun = limit.unit.noun
            return noun.isEmpty
                ? "Quota used, \(amount) over"
                : "Quota used, \(amount) \(noun) over"
        }

        let shown = DisplayedPercentage.figure(percentage, as: value)
        return value == .used ? "\(shown)% used" : "\(shown)% remaining"
    }
}

/// Formatters are expensive to build and these run on every UI tick, so they
/// are built once per distinct configuration. Configured before they are
/// shared and never mutated afterwards, which is what makes reading from
/// several threads safe.
private final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()

    private struct DateKey: Hashable {
        let template: String
        let calendar: Calendar
        let locale: Locale
    }

    private let lock = NSLock()
    private var dateFormatters: [DateKey: DateFormatter] = [:]
    private var numberFormatters: [Locale: NumberFormatter] = [:]

    func dateFormatter(template: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let key = DateKey(template: template, calendar: calendar, locale: locale)
        lock.lock()
        defer { lock.unlock() }
        if let cached = dateFormatters[key] { return cached }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        dateFormatters[key] = formatter
        return formatter
    }

    func wholeNumberFormatter(locale: Locale) -> NumberFormatter {
        lock.lock()
        defer { lock.unlock() }
        if let cached = numberFormatters[locale] { return cached }

        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        formatter.maximumFractionDigits = 0
        numberFormatters[locale] = formatter
        return formatter
    }
}

extension Double {
    /// This value as an `Int`, without the trap.
    ///
    /// `Int(_:)` crashes on NaN, infinity and anything past `Int.max`, and the
    /// figures fed through here come from provider responses that are persisted
    /// in the cache, so one bad value would crash on every launch. Non-finite
    /// reads as 0 and the rest is clamped to a bound far beyond anything a
    /// quota, countdown or age could meaningfully be.
    public var saturatedInt: Int {
        guard isFinite else { return 0 }
        let bound = 1e15
        return Int(Swift.min(Swift.max(self, -bound), bound))
    }
}
