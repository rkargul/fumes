import Foundation
import ServiceManagement
import FumesCore

/// Launch at login via `SMAppService`, Apple's current mechanism.
///
/// Deliberately not a hand-installed LaunchAgent plist: `SMAppService` keeps
/// the setting visible and revocable in System Settings, where users expect it.
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// - Returns: the state actually achieved, so the toggle reflects reality
    ///   rather than the user's intent when registration fails.
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return enabled
        } catch {
            // Registration requires a properly signed bundle; unsigned dev
            // builds fail here.
            Log.app.error("Could not change launch at login")
            return isEnabled
        }
    }
}
