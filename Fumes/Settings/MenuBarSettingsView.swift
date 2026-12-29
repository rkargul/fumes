import SwiftUI
import FumesCore

struct MenuBarSettings: View {
    @Bindable var manager: UsageManager

    private var isFull: Bool { manager.preferences.menuBarDisplayMode == .full }

    private var displayModeCaption: String {
        switch manager.preferences.menuBarDisplayMode {
        case .full: "Figures, with the icons and countdown chosen below."
        case .compact: "Figures only, in a slightly smaller font. Icons and countdown are hidden."
        case .iconsOnly: "Only each provider's icon, as narrow as the menu bar item gets. An icon turns red once its usage is high."
        }
    }

    var body: some View {
        Form {
            Section("Preview") {
                MenuBarPreview(manager: manager)
            }

            Section("Display") {
                Picker("Mode", selection: $manager.preferences.menuBarDisplayMode) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(displayModeCaption)
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Icon") {
                Picker("Icon", selection: $manager.preferences.menuBarIcon) {
                    ForEach(MenuBarIcon.allCases) { icon in
                        if let symbol = icon.symbolName {
                            Label(icon.displayName, systemImage: symbol).tag(icon)
                        } else {
                            Text(icon.displayName).tag(icon)
                        }
                    }
                }

                // Off by default: an icon costs width in a strip nobody asked to
                // have widened.
                Text("An optional symbol before the figures. It takes the worst severity being shown, so it turns red when any provider is critical, and dims only when all the data has aged.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Show") {
                Toggle("Claude", isOn: menuBarBinding(for: .claude))
                Toggle("GitHub Copilot", isOn: menuBarBinding(for: .githubCopilot))
                Toggle("Codex", isOn: menuBarBinding(for: .codex))
            }

            Section("Layout") {
                // What is shown and how it is arranged are two questions. One
                // picker used to answer both, which is why asking for two lines
                // silently threw away the window you had chosen.
                Picker("Windows", selection: $manager.preferences.menuBarWindow) {
                    ForEach(MenuBarWindows.allCases) { window in
                        Text(window.displayName).tag(window)
                    }
                }

                if manager.preferences.menuBarWindow == .both {
                    Picker("Arrangement", selection: $manager.preferences.menuBarLayout) {
                        ForEach(MenuBarLayout.allCases) { layout in
                            Text(layout.displayName).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("Stacked puts the 5-hour session above the weekly quota; side by side keeps both on one line. A provider that reports only one window shows just that one.")
                        .secondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }

                Picker("Figure", selection: $manager.preferences.menuBarValue) {
                    ForEach(UsageValue.allCases) { value in
                        Text(value.displayName).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Text size", selection: $manager.preferences.menuBarTextSize) {
                    ForEach(MenuBarTextSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Detail") {
                Toggle("Provider icons", isOn: $manager.preferences.showProviderDots)
                    .disabled(!isFull)
                Text("Marks each figure with the provider's icon in its color: orange for Claude, purple for GitHub Copilot, green for Codex.")
                    .secondaryCaption()

                Toggle("Percent sign", isOn: $manager.preferences.showPercentages)
                    .disabled(manager.preferences.menuBarDisplayMode == .iconsOnly)

                Toggle("Time until reset", isOn: $manager.preferences.showResetCountdown)
                    .disabled(!isFull)
                Text("Adds the countdown to the next reset, for example \"2h14m\". Roughly doubles the width of each provider.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Color high usage", isOn: $manager.preferences.colorHighUsage)
                Text("Turns a figure red once it passes your highest notification threshold. Off keeps the menu bar monochrome; the popover and notifications still say when a quota is nearly gone.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    private func menuBarBinding(for id: ProviderID) -> Binding<Bool> {
        Binding(
            get: { manager.preferences.menuBarProviders.contains(id) },
            set: { isOn in
                if isOn {
                    manager.preferences.menuBarProviders.insert(id)
                } else {
                    manager.preferences.menuBarProviders.remove(id)
                }
            }
        )
    }
}
