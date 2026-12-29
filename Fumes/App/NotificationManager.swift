import Foundation
import UserNotifications
import FumesCore

/// Delivers threshold alerts as native notifications.
///
/// The decision about *which* alerts to deliver lives in `ThresholdTracker` in
/// the core package, where it is testable without this framework. This type is
/// only the delivery mechanism.
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private var isAuthorized = false

    /// Called when the user clicks a delivered notification. Wired by the app
    /// delegate to open the popover.
    var onActivate: (@MainActor () -> Void)?

    /// Alerts below this level are delivered silently. The lowest tier is a
    /// heads-up, not an interruption.
    static let soundThreshold: Double = 75

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        completionHandler()
        Task { @MainActor in
            self.onActivate?()
        }
    }

    /// Without this, macOS shows nothing while Fumes is the active app, for
    /// example with Settings open. Sound stays with the alerts that ask for it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let hasSound = notification.request.content.sound != nil
        completionHandler(hasSound ? [.banner, .list, .sound] : [.banner, .list])
    }

    func requestAuthorizationIfNeeded(enabled: Bool) async {
        guard enabled else { return }
        await ensureAuthorized()
    }

    /// Re-checks with the system rather than trusting a cached flag, so
    /// enabling notifications after launch, or granting permission in System
    /// Settings, takes effect without a relaunch.
    private func ensureAuthorized() async {
        let center = UNUserNotificationCenter.current()

        switch await Self.currentAuthorizationStatus() {
        case .authorized, .provisional:
            isAuthorized = true
        case .notDetermined:
            do {
                isAuthorized = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                // Registration fails for an unsigned bundle. Not fatal: the app
                // is still fully usable, it just cannot notify.
                Log.notifications.notice("Notification authorization unavailable")
                isAuthorized = false
            }
        case .denied:
            isAuthorized = false
        @unknown default:
            isAuthorized = false
        }
    }

    /// Reads only the status enum out of the callback.
    ///
    /// The async `notificationSettings()` hands back a whole
    /// `UNNotificationSettings`, which is not Sendable on older SDKs and so
    /// cannot cross into an isolated context. `UNAuthorizationStatus` is a
    /// plain enum, so lifting just that value compiles everywhere.
    private static func currentAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    func deliver(_ alerts: [ThresholdAlert]) async {
        // Authorization is confirmed at delivery time. Checking only at launch
        // meant that turning notifications on later left delivery silently dead.
        if !isAuthorized {
            await ensureAuthorized()
        }
        guard isAuthorized else {
            Log.notifications.notice("Skipped \(alerts.count, privacy: .public) alerts: not authorized")
            return
        }

        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = alert.threshold >= Self.soundThreshold ? .default : nil
            // One thread per provider, so alerts stack together in Notification Center.
            content.threadIdentifier = alert.providerID.rawValue

            // Identifier is unique per provider, window and threshold, so the
            // same alert can never be queued twice.
            let request = UNNotificationRequest(
                identifier: "\(alert.providerID.rawValue).\(alert.windowID).\(alert.threshold.saturatedInt)",
                content: content,
                trigger: nil
            )

            // Awaited, so "Delivered" is only logged for an alert that was.
            do {
                try await UNUserNotificationCenter.current().add(request)
                Log.notifications.info("Delivered \(alert.providerID.rawValue, privacy: .public) threshold \(alert.threshold.saturatedInt, privacy: .public)")
            } catch {
                Log.notifications.error("Failed to deliver a usage notification")
            }
        }
    }
}
