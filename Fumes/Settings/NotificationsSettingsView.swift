import SwiftUI
import FumesCore

struct NotificationSettings: View {
    @Bindable var manager: UsageManager

    /// Whatever is stored joined with the standard offers. Sourcing the rows from
    /// the standard list alone made a stored `[60, 80]` show three unchecked
    /// boxes, and ticking one wrote the defaults over a real configuration.
    ///
    /// Rows are remembered for as long as the tab is open. Without that,
    /// unticking a custom value would remove its row and there would be no way
    /// to tick it again.
    @State private var seen: [Double] = []

    private var available: [Double] {
        ThresholdTracker.selectableThresholds(
            including: seen + manager.preferences.thresholds
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable notifications", isOn: $manager.preferences.notificationsEnabled)
            } footer: {
                Text("Each threshold notifies once per usage window, and becomes eligible again when that window resets.")
                    .secondaryCaption()
            }

            Section("Notify at") {
                ForEach(available, id: \.self) { threshold in
                    Toggle("\(label(for: threshold))% used", isOn: Binding(
                        get: { manager.preferences.thresholds.contains(threshold) },
                        set: { isOn in
                            var thresholds = Set(manager.preferences.thresholds)
                            if isOn {
                                thresholds.insert(threshold)
                            } else {
                                thresholds.remove(threshold)
                            }
                            manager.preferences.thresholds = thresholds.sorted()
                        }
                    ))
                    .disabled(!manager.preferences.notificationsEnabled)
                }

                // The menu bar turns red from these same numbers whether or not
                // notifications are on, which nobody could have guessed from a
                // tab called Notifications.
                Text("These also decide when the menu bar turns red: a figure goes red once it passes the highest one that is ticked, if Color high usage is on in the Menu Bar tab.")
                    .secondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                if manager.preferences.thresholds.isEmpty {
                    WarningText("With none ticked, the menu bar will never turn red, however high usage goes.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { seen = manager.preferences.thresholds }
        .onChange(of: manager.preferences.thresholds) { _, new in
            seen = Array(Set(seen + new))
        }
    }

    /// Whole numbers without a trailing ".0", and a stored fractional value as
    /// it is rather than silently rounded.
    private func label(for threshold: Double) -> String {
        threshold == threshold.rounded()
            ? String(Int(threshold))
            : threshold.formatted(.number.precision(.fractionLength(0...1)))
    }
}
