import Foundation

/// How a quota's spending compares with its window running down evenly.
public struct UsagePace: Sendable, Equatable {
    /// Share of the window already elapsed, from 0 to 1. Where usage would sit
    /// if it were spent evenly across the window.
    public let elapsedFraction: Double

    /// How long before the reset the quota runs out if spending carries on at
    /// its average rate so far. Nil when it lasts until the reset.
    public let runsOutBeforeReset: TimeInterval?

    public init(elapsedFraction: Double, runsOutBeforeReset: TimeInterval?) {
        self.elapsedFraction = elapsedFraction
        self.runsOutBeforeReset = runsOutBeforeReset
    }

    /// Nil whenever the window's start cannot be known, since a marker placed
    /// on a guessed window would look exactly as authoritative as a real one.
    ///
    /// The calendar is only for monthly windows, which are GitHub's and turn over
    /// at midnight UTC, whatever time zone this Mac is in.
    public init?(for limit: UsageLimit, now: Date, calendar: Calendar = .utc) {
        guard !limit.isUnlimited,
              let percentage = limit.percentage,
              let reset = limit.resetDate,
              let start = limit.windowLength.map({ reset.addingTimeInterval(-$0) })
                  ?? limit.window?.start(endingAt: reset, calendar: calendar),
              start <= now, now < reset else { return nil }

        let length = reset.timeIntervalSince(start)
        let elapsed = now.timeIntervalSince(start)
        elapsedFraction = elapsed / length

        // A spent quota has nothing left to project; the reset line already
        // says when it comes back.
        guard percentage > 0, percentage < 100, elapsed > 0 else {
            runsOutBeforeReset = nil
            return
        }
        let runsOutAt = now.addingTimeInterval((100 - percentage) * elapsed / percentage)
        let lead = reset.timeIntervalSince(runsOutAt)
        // Under a minute is on pace as far as a minute-granularity caption can
        // tell, and floating point would otherwise turn exactly on pace into
        // "out ~1m before reset".
        runsOutBeforeReset = lead >= 60 ? lead : nil
    }
}

extension Calendar {
    public static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}

extension UsageWindow {
    /// When the window ending at `reset` began.
    func start(endingAt reset: Date, calendar: Calendar) -> Date? {
        switch self {
        case .session: reset.addingTimeInterval(-5 * 3600)
        case .weekly: reset.addingTimeInterval(-7 * 86400)
        case .monthly: calendar.date(byAdding: .month, value: -1, to: reset)
        }
    }
}
