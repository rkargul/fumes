import Foundation

/// Persists which notification thresholds have already fired.
///
/// Without this, quitting the app resets the tracker and every threshold fires
/// again on the next launch, which is exactly the repeat-notification behavior
/// the thresholds exist to prevent.
///
/// Kept separate from `Preferences` because this is bookkeeping the user never
/// sees or edits, not a setting.
public final class NotificationStateStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "notificationThresholdState"
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [String: Double] {
        lock.withLock {
            defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        }
    }

    public func save(_ state: [String: Double]) {
        lock.withLock {
            defaults.set(state, forKey: key)
        }
    }
}
