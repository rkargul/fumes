import Foundation

/// Both providers return ISO 8601 timestamps, inconsistently as to fractional
/// seconds. The parser is strict about this, so try both forms.
public enum ISO8601Date {
    /// `Date.ISO8601FormatStyle` is a `Sendable` value type, unlike
    /// `ISO8601DateFormatter`, so two shared instances need no locking and
    /// save building two formatters on every parse.
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func parse(_ string: String) -> Date? {
        if let date = try? fractional.parse(string) { return date }
        return try? plain.parse(string)
    }
}
