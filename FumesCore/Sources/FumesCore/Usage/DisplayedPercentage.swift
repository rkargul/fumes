import Foundation

/// The one place a used percentage becomes the whole number a person reads.
///
/// The menu bar, the popover summary, severity coloring, threshold crossing and
/// the notification body all go through here. They used to round on their own,
/// and disagreed: at 55.5% used the menu bar showed 45 left while the popover
/// said 44%, and at 89.6% the menu bar read "90%" in the normal color with no
/// 90% alert, because severity and thresholds compared the unrounded value.
/// People act on the number they see, so color and alerts are judged on it too.
///
/// The rule is round half up, except that the two ends of the scale are
/// reserved for the states they name:
///
/// - **100 only when the provider reports 100.** "100% used, 0% remaining"
///   tells someone they are locked out. At 99.6%, say one Copilot request left
///   of 300, that is false, so anything short of 100 shows at most 99.
/// - **0 only when the provider reports 0.** A third of a percent is a real
///   request spent, 1 of 300, and "0% used" would claim the window is
///   untouched, so anything above 0 shows at least 1.
///
/// Remaining is always `100 - used` of the displayed figure, never rounded
/// separately, so the two halves always sum to exactly 100.
public enum DisplayedPercentage {

    /// The used figure as displayed, 0 through 100.
    ///
    /// Clamps rather than trusts its input, because `ThresholdAlert` can be
    /// built with any value. NaN carries no usage to report and reads as 0.
    public static func used(_ percentage: Double) -> Int {
        guard !percentage.isNaN else { return 0 }
        if percentage >= 100 { return 100 }
        if percentage <= 0 { return 0 }
        return min(max(Int(percentage.rounded(.toNearestOrAwayFromZero)), 1), 99)
    }

    /// The remaining figure as displayed: whatever `used` leaves of 100.
    public static func remaining(_ percentage: Double) -> Int {
        100 - used(percentage)
    }

    /// Whichever of the two figures the user asked to see.
    public static func figure(_ percentage: Double, as value: UsageValue) -> Int {
        value == .used ? used(percentage) : remaining(percentage)
    }
}

extension UsageLimit {
    /// The used figure this limit displays, or nil when it reports none.
    public var displayedPercentage: Int? {
        percentage.map(DisplayedPercentage.used)
    }
}
