import AppKit
import SwiftUI
import FumesCore

/// One tab per enabled provider, each carrying that provider's headline figure.
///
/// The strip is the popover's overview and the tab body is the detail. A tab
/// hides what it holds, so the figure is banded like the menu bar and a badge
/// marks a provider that needs looking at: a critical Codex reads red here
/// while you are reading Claude. What each tab shows is decided in
/// `ProviderPresentation.tab`; this only draws it.
struct ProviderTabBar: View {
    let providers: [ProviderID]
    @Binding var selection: ProviderID?
    let tab: (ProviderID) -> ProviderPresentation.Tab

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(providers.enumerated()), id: \.element) { index, id in
                ProviderTabSegment(
                    id: id,
                    tab: tab(id),
                    isSelected: id == selection,
                    pill: pill
                ) {
                    select(id)
                }
                .keyboardShortcut(Self.shortcut(for: index))
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary.opacity(0.6))
        )
        // Arrow keys step through the tabs. Kept as invisible buttons so they
        // go through the window's key equivalents like ⌘1–3, which works
        // without anything in the popover having to take focus first.
        .background {
            Group {
                Button("") { step(by: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("") { step(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Providers")
    }

    private func select(_ id: ProviderID) {
        guard id != selection else { return }
        if reduceMotion {
            selection = id
        } else {
            withAnimation(.snappy(duration: 0.2)) { selection = id }
        }
    }

    /// Wraps around, so the arrows cycle rather than stopping at the ends.
    private func step(by offset: Int) {
        guard !providers.isEmpty else { return }
        let current = selection.flatMap { providers.firstIndex(of: $0) } ?? 0
        let next = (current + offset + providers.count) % providers.count
        select(providers[next])
    }

    /// ⌘1 for the first tab and onwards. Past nine there is no digit left, and
    /// the shortcut is simply not offered rather than doubled up.
    private static func shortcut(for index: Int) -> KeyboardShortcut? {
        guard index < 9 else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
    }
}

private struct ProviderTabSegment: View {
    let id: ProviderID
    let tab: ProviderPresentation.Tab
    let isSelected: Bool
    let pill: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // One line, icon, name and figure, which is half the height of
            // stacking the figure underneath and still fits "Copilot 100%" in
            // a third of the popover. If anything has to give it is the name,
            // never the figure.
            HStack(spacing: 4) {
                ProviderIconView(id: id, size: 11)
                    // On the icon's corner, like an app icon badge, rather
                    // than the segment's: on one line the figure runs right up
                    // to the segment edge and a dot there reads as part of it.
                    .overlay(alignment: .topTrailing) { badge.offset(x: 3, y: -3) }
                Text(id.shortName)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                figure
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Self.pillColor)
                        .shadow(color: .black.opacity(0.18), radius: 0.5, y: 0.5)
                        .matchedGeometryEffect(id: "selection", in: pill)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(id.displayName)
        .accessibilityLabel(tab.accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var figure: some View {
        Group {
            switch tab.figure {
            case .percentage(let shown): Text("\(shown)%")
            case .unlimited: Text("\u{221E}")
            // An em dash for no value, as in the menu bar.
            case .none: Text("\u{2014}")
            case .pending: Text("\u{2026}")
            }
        }
        .font(.caption.weight(.medium).monospacedDigit())
        .foregroundStyle(figureColor)
        // Aging figures are dimmed, the same signal the menu bar uses.
        .opacity(tab.badge == .stale ? 0.7 : 1)
    }

    /// Banded only when it means something. A healthy figure stays neutral
    /// rather than taking the provider's color: the icon already says whose
    /// tab it is, and a strip of three colored numbers would read as three
    /// warnings.
    private var figureColor: Color {
        switch tab.severity {
        case .warning, .critical:
            ProviderTint.barColor(for: id, severity: tab.severity)
        case .healthy, .unknown:
            isSelected ? .primary : .secondary
        }
    }

    @ViewBuilder
    private var badge: some View {
        if let badge = tab.badge {
            Circle()
                .fill(badge == .attention
                      ? Color.red
                      : ProviderTint.barColor(for: id, severity: .warning))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }

    /// The raised segment, matching the system segmented control: white on
    /// light, a lifted gray on dark.
    private static let pillColor = Color(nsColor: .dynamic(
        light: (1, 1, 1), dark: (0.40, 0.40, 0.42)
    ))
}
