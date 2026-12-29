import SwiftUI
import FumesCore

struct GeneralSettings: View {
    @Bindable var manager: UsageManager
    let onShowFirstRun: () -> Void
    @State private var launchAtLoginFailed = false
    /// Held rather than read in `body`: `SMAppService.status` is a system call,
    /// and `body` reruns on every preference write. Read on appear.
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Refresh") {
                Picker("Interval", selection: Binding(
                    get: { manager.preferences.refreshInterval },
                    set: { manager.preferences.refreshInterval = $0 }
                )) {
                    ForEach(RefreshInterval.allCases) { interval in
                        Text(interval.displayName).tag(interval)
                    }
                }
                // Providers clamp this upward (Claude rate limits aggressively),
                // so each one reports the rate that actually applies to it, next
                // to that provider, rather than one disclaimer here.
                Text("How often usage is checked. Each provider's own limit may make it slower; the rate that applies is shown in Providers.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Popover") {
                // Asked separately from the menu bar's figure on purpose: the
                // bar is a glance and the panel is a read, and there is no
                // reason the two have to count the same way.
                Picker("Figure", selection: $manager.preferences.popoverValue) {
                    ForEach(UsageValue.allCases) { value in
                        Text(value.displayName).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                Text("Whether each quota in the popover shows how much you have used or how much is left.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(
                    // Reads the system, not our stored flag. Registration can
                    // fail (unsigned builds) or be revoked in System Settings,
                    // and a toggle that shows the wrong state is worse than none.
                    get: { launchAtLogin },
                    set: { newValue in
                        let actual = LaunchAtLogin.set(newValue)
                        launchAtLogin = actual
                        manager.preferences.launchAtLogin = actual
                        launchAtLoginFailed = actual != newValue
                    }
                ))

                if launchAtLoginFailed {
                    Text("macOS refused to change this. Unsigned or ad hoc signed builds cannot register a login item; check Login Items in System Settings.")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Shortcut") {
                Toggle(
                    "Toggle popover with \(GlobalShortcut.KeyCombo.default.display)",
                    isOn: $manager.preferences.globalShortcutEnabled
                )
                Text("Opens or closes the popover from anywhere. While on, \(GlobalShortcut.KeyCombo.default.display) is taken from other apps, such as Finder's Go to Utilities and Mail's Mark as Unread.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            PrivacySections(manager: manager, onShowFirstRun: onShowFirstRun)
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = LaunchAtLogin.isEnabled }
    }
}
