import Foundation

/// A notification the app has decided to show.
public struct ThresholdAlert: Sendable, Equatable {
    public let providerID: ProviderID
    public let windowID: String
    public let windowName: String
    public let threshold: Double
    /// Raw, as the provider reported it. Shown through `DisplayedPercentage`,
    /// like every other figure, so the alert quotes what the menu bar shows.
    public let percentage: Double

    public var title: String {
        "\(providerID.displayName) usage reached \(Int(threshold))%"
    }

    /// Remaining is derived from the displayed used figure rather than rounded
    /// on its own, which could make the two halves sum to 101.
    public var body: String {
        let used = DisplayedPercentage.used(percentage)
        let remaining = DisplayedPercentage.remaining(percentage)
        return "\(windowName): \(used)% used, \(remaining)% remaining."
    }
}

/// Decides which threshold crossings deserve a notification.
///
/// Pure and synchronous so the rules are testable without the notification
/// framework. The firing state is keyed by provider, window and reset date, so
/// when a quota window rolls over the key changes and the thresholds naturally
/// become eligible again. No separate reset bookkeeping is needed.
///
/// Reset dates are matched with a tolerance rather than exactly, because
/// providers do not report the same instant twice: Claude's `resets_at` carries
/// sub-second server jitter and Codex's can move by seconds. Matched exactly,
/// every jittered poll looked like a brand new window and the same threshold
/// notified again and again.
public struct ThresholdTracker: Sendable {
    /// The thresholds Settings offers to switch on or off.
    ///
    /// Kept distinct from `defaultThresholds` because they answer different
    /// questions, which thresholds exist to choose from against which are on for
    /// a new install, even though they currently hold the same values. The
    /// settings pane used to repeat this list as its own literal.
    public static let selectableThresholds: [Double] = [50, 75, 90]

    public static let defaultThresholds: [Double] = selectableThresholds

    /// Thresholds a settings UI should offer, given what is already configured.
    ///
    /// Settings used to list `selectableThresholds` verbatim, so a stored value
    /// the user had set to something else was invisible: every box appeared
    /// unchecked, and ticking one wrote the defaults over the top of the real
    /// configuration. Including whatever is stored means the UI can only ever
    /// add to or remove from what the user actually has.
    ///
    /// Values outside 1...100 and non-finite values are dropped, because they
    /// can never be crossed and would render as meaningless rows.
    public static func selectableThresholds(including configured: [Double]) -> [Double] {
        let cleaned = (selectableThresholds + configured)
            .filter { $0.isFinite && $0 >= 1 && $0 <= 100 }
            // Rounded to one decimal so two values that differ only by floating
            // point noise collapse into a single row.
            .map { ($0 * 10).rounded() / 10 }
        return Array(Set(cleaned)).sorted()
    }

    /// How far apart two reset dates for the same window may be and still name
    /// the same window instance.
    ///
    /// Fifteen minutes is orders of magnitude above the jitter seen in practice,
    /// microseconds from Claude and seconds from Codex, and still far below the
    /// gap between two genuine instances of the shortest window, a five hour
    /// session, so a real rollover can never be mistaken for drift.
    static let resetTolerance: TimeInterval = 15 * 60

    /// How far below a fired level the figure must fall before the level can
    /// fire again. Without a reset date there is no rollover to re-arm on, so
    /// without this a window that dropped back stayed silent forever.
    static let rearmMargin: Double = 5

    /// Highest threshold already notified, per window instance.
    private var fired: [Key: Double] = [:]

    struct Key: Hashable, Codable, Sendable {
        let provider: ProviderID
        let windowID: String
        /// Distinguishes one occurrence of a window from the next.
        let resetTimestamp: Double?

        /// Whether `other` is this same window instance, allowing for jitter in
        /// the reported reset. A window with no reset date only ever matches
        /// another without one: nil carries no time to compare.
        func isSameInstance(as other: Key) -> Bool {
            guard provider == other.provider, windowID == other.windowID else { return false }
            switch (resetTimestamp, other.resetTimestamp) {
            case (nil, nil):
                return true
            case let (lhs?, rhs?):
                return abs(lhs - rhs) <= ThresholdTracker.resetTolerance
            default:
                return false
            }
        }
    }

    public init() {}

    /// - Parameter thresholds: usage percentages, not remaining capacity.
    public mutating func evaluate(
        _ usage: ProviderUsage,
        thresholds: [Double] = defaultThresholds
    ) -> [ThresholdAlert] {
        guard !thresholds.isEmpty else { return [] }
        let sorted = thresholds.sorted()

        // Supplementary figures, such as Claude's extra usage, are shown in the
        // popover but never notified about. See `UsageLimit.isSupplementary`.
        let tracked = usage.limits.filter { !$0.isSupplementary }
        let keys = tracked.map { limit in
            Key(
                provider: usage.providerID,
                windowID: limit.id,
                resetTimestamp: limit.resetDate?.timeIntervalSince1970
            )
        }

        // Matched before pruning, so the instance a jittered reset refers to is
        // carried to its new key rather than discarded as stale.
        for key in keys {
            adoptMatchingState(for: key)
        }
        pruneStaleKeys(keeping: Set(keys), for: usage.providerID)

        var alerts: [ThresholdAlert] = []
        for (limit, key) in zip(tracked, keys) {
            guard !limit.isUnlimited, let percentage = limit.percentage,
                  let displayed = limit.displayedPercentage else { continue }

            // Only the highest crossed threshold is worth a notification.
            // Jumping from 40% to 92% between two refreshes should produce one
            // alert saying 90%, not three saying 50, 75 and 90.
            //
            // Crossing is judged on the displayed figure, the same one
            // severity uses, so the alert fires the moment the menu bar reads
            // 90% and turns red, not a poll or two later at 90.0.
            rearm(key, displayed: Double(displayed), thresholds: sorted)
            guard let crossed = sorted.last(where: { Double(displayed) >= $0 }) else { continue }

            let alreadyFired = fired[key] ?? -1
            guard crossed > alreadyFired else { continue }

            fired[key] = crossed
            alerts.append(ThresholdAlert(
                providerID: usage.providerID,
                windowID: limit.id,
                windowName: limit.name,
                threshold: crossed,
                percentage: percentage
            ))
        }

        return alerts
    }

    /// Lowers a fired level once the figure has dropped `rearmMargin` under it.
    /// Only matters without a reset date: with one, the key changes at rollover.
    ///
    /// Lowered to the highest threshold still at or under the figure rather than
    /// cleared, so a drop from 92 to 80 leaves 75 spent instead of re-announcing
    /// it, while 90 can fire again on the way back up.
    private mutating func rearm(_ key: Key, displayed: Double, thresholds: [Double]) {
        guard let level = fired[key], displayed < level - Self.rearmMargin else { return }
        fired[key] = thresholds.last(where: { $0 <= displayed })
    }

    /// Moves state recorded under a jittered reset date onto `key`.
    ///
    /// Re-keyed to the latest timestamp, rather than left at the first one
    /// seen, so drift is always measured from the most recent poll and cannot
    /// accumulate past `resetTolerance` over a long window. Should more than
    /// one stored entry match, they are the same instance and collapse into
    /// one, keeping the highest level fired.
    private mutating func adoptMatchingState(for key: Key) {
        let matches = fired.filter { $0.key.isSameInstance(as: key) }
        guard let level = matches.values.max() else { return }
        for stored in matches.keys {
            fired[stored] = nil
        }
        fired[key] = level
    }

    /// Drops state for window instances that are no longer reported, so the
    /// map cannot grow without bound across many resets.
    private mutating func pruneStaleKeys(keeping live: Set<Key>, for provider: ProviderID) {
        fired = fired.filter { $0.key.provider != provider || live.contains($0.key) }
    }

    public mutating func reset() {
        fired = [:]
    }

    /// Exposed for persistence across launches.
    public var state: [String: Double] {
        get {
            fired.reduce(into: [:]) { result, pair in
                let reset = pair.key.resetTimestamp.map { String($0) } ?? "none"
                result["\(pair.key.provider.rawValue)|\(pair.key.windowID)|\(reset)"] = pair.value
            }
        }
        set {
            fired = newValue.reduce(into: [:]) { result, pair in
                // Only the window id can contain a separator: provider raw values
                // are ours, and the reset is a number or "none". So take the first
                // and last components and rejoin everything between them.
                //
                // Requiring exactly three dropped any window whose id contained a
                // `|`, and window ids come from provider payloads. A dropped entry
                // means the threshold fires all over again after a relaunch, which
                // is the repeat notification this state exists to prevent.
                let parts = pair.key.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count >= 3,
                      let provider = ProviderID(rawValue: String(parts[0])) else { return }

                result[Key(
                    provider: provider,
                    windowID: parts[1..<(parts.count - 1)].joined(separator: "|"),
                    resetTimestamp: Double(parts[parts.count - 1])
                )] = pair.value
            }
        }
    }
}
