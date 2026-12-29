import AppKit
import SwiftUI
import FumesCore

/// The sections of the settings window, in the order they are shown.
private enum SettingsTab: String, CaseIterable, Identifiable {
    case providers
    case menuBar
    case general
    case notifications

    var id: String { rawValue }

    var title: String {
        switch self {
        case .providers: "Providers"
        case .menuBar: "Menu Bar"
        case .general: "General"
        case .notifications: "Notifications"
        }
    }

    var symbol: String {
        switch self {
        case .providers: "key"
        case .menuBar: "menubar.rectangle"
        case .general: "gearshape"
        case .notifications: "bell"
        }
    }
}

struct SettingsView: View {
    /// Where the window opens the first time. After that it reopens at whatever
    /// size the user left it, which `MenuBarController` remembers.
    static let defaultSize = NSSize(width: 520, height: 580)

    /// Narrow enough to be usable on a small display, wide enough that the tab
    /// strip (four 88-point columns) never clips.
    static let minimumSize = NSSize(width: 460, height: 440)

    @Bindable var manager: UsageManager
    /// Reopens the first-run window; owned by the controller that presents it.
    let onShowFirstRun: () -> Void

    /// Remembered under its own defaults key, beside the window frame, rather
    /// than inside the preferences blob that every migration has to keep
    /// decodable. An unrecognized value falls back to the first tab.
    @AppStorage("FumesSettingsTab") private var storedTab = SettingsTab.providers.rawValue

    private var tab: Binding<SettingsTab> {
        Binding(
            get: { SettingsTab(rawValue: storedTab) ?? .providers },
            set: { storedTab = $0.rawValue }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if manager.preferencesAreReadOnly {
                readOnlyBanner
            }

            // A tab strip of our own rather than `TabView`. Recent macOS
            // collapses a window's `TabView` into a pop-up button, which buries
            // every section but one behind a menu; these are four permanent
            // sections and they should read as four tabs on every version.
            SettingsTabBar(selection: tab)
            Divider()

            selectedTab
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(
            minWidth: Self.minimumSize.width, maxWidth: .infinity,
            minHeight: Self.minimumSize.height, maxHeight: .infinity
        )
    }

    @ViewBuilder
    private var selectedTab: some View {
        switch tab.wrappedValue {
        case .providers: ProvidersSettings(manager: manager)
        case .menuBar: MenuBarSettings(manager: manager)
        case .general: GeneralSettings(manager: manager, onShowFirstRun: onShowFirstRun)
        case .notifications: NotificationSettings(manager: manager)
        }
    }

    /// Saving is refused while the stored value cannot be read, so that a
    /// transient decode problem cannot destroy a working configuration. Silence
    /// was the wrong answer: every change below this line would look applied and
    /// then be gone on the next launch.
    private var readOnlyBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Settings are not being saved.")
                    .font(.caption.weight(.medium))
                Text("Your stored settings could not be read. They are being left alone rather than overwritten, so changes made here will not survive a restart. Resetting discards them and starts saving again.")
                    .secondaryCaption(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button("Reset") { manager.discardUnreadablePreferences() }
                .controlSize(.small)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

// MARK: - Tab bar

private struct SettingsTabBar: View {
    @Binding var selection: SettingsTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element) { index, tab in
                SettingsTabButton(
                    tab: tab,
                    isSelected: tab == selection,
                    // Command-1 through Command-4, in the order shown.
                    shortcut: KeyEquivalent(Character("\(index + 1)"))
                ) {
                    selection = tab
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let shortcut: KeyEquivalent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 15))
                    .frame(height: 18)
                Text(tab.title)
                    .font(.caption)
            }
            // A fixed column keeps them evenly spaced, so the strip does not
            // reflow when a longer label is selected.
            .frame(width: 88)
            .padding(.vertical, 5)
            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.1) : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: .command)
        // Spoken as a tab rather than as a plain button, and the selected one
        // says so, which is what `TabView` gave for free.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(tab.title)
    }
}
