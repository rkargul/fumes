import Foundation

/// Sanity checks for numbers decoded from a provider's JSON.
///
/// The values are untrusted, and `Int(_: Double)` traps on NaN, infinity and
/// anything out of range, so they are checked once where a response is mapped
/// instead of at every place that later converts or formats them.
enum WireNumber {
    /// Larger than any real percentage, count or quota.
    static let magnitudeLimit = 1e12

    /// Unix seconds up to roughly the year 5138.
    static let epochSecondsLimit = 1e11

    /// `value` when it is finite and of plausible size, otherwise nil.
    static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite, abs(value) <= magnitudeLimit else { return nil }
        return value
    }

    /// A count, clamped to `maximum`. Nil when the value is not finite.
    static func count(_ value: Double?, maximum: Double = 1e9) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(value, maximum)
    }

    /// A date from Unix seconds, or nil for anything outside a sane range.
    static func date(epochSeconds value: Double?) -> Date? {
        guard let value, value.isFinite, value >= 0, value < epochSecondsLimit else { return nil }
        return Date(timeIntervalSince1970: value)
    }
}
