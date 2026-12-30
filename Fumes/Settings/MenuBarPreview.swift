import AppKit
import SwiftUI
import FumesCore

/// The menu bar as these settings would draw it.
///
/// Built from the same `menuBarRows` the status item uses, so a preview that
/// disagrees with the real thing is a bug rather than a possibility. Real state
/// is used once a provider is connected, and made-up figures before that, which
/// is the only way the preview says anything then.
struct MenuBarPreview: View {
    @Bindable var manager: UsageManager

    var body: some View {
        // Computed once per render and handed down, rather than re-derived by
        // each of the properties that need it.
        let isExample = !manager.hasAnyProviderConnected
        let rows = UsageFormatting.menuBarRows(
            entries: isExample ? Self.exampleEntries : manager.menuBarEntries,
            style: manager.preferences.menuBarStyle
        )
        let size = pointSize(stacked: rows.count > 1)
        let gap = lineSpacing(rows: rows, pointSize: size)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 4) {
                if let symbol = manager.preferences.menuBarIcon.symbolName {
                    glyph(symbol, rows: rows, pointSize: size)
                } else if rows.allSatisfy(\.isEmpty) {
                    // Every provider is switched off below: the menu bar item
                    // falls back to a gauge and the name.
                    Image(systemName: "gauge.with.dots.needle.33percent")
                    Text(AppInfo.name).font(.system(size: size))
                }
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        line(row, pointSize: size)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )

            if isExample {
                Text("Example figures. This will show your own once a provider is connected.")
                    .secondaryCaption()
            }
        }
    }

    /// The optional app glyph, colored by the same rule as the real one.
    private func glyph(
        _ symbol: String, rows: [[UsageFormatting.MenuBarSegment]], pointSize: CGFloat
    ) -> some View {
        let style = UsageFormatting.menuBarIconStyle(for: rows.flatMap { $0 })
        let critical = style.severity == .critical && manager.preferences.colorHighUsage
        return Image(systemName: symbol)
            .font(.system(size: pointSize))
            .foregroundStyle(critical ? Color.red : Color.primary)
            .opacity(style.isStale ? ProviderIcon.TintRole.staleAlpha : 1)
    }

    private func line(_ row: [UsageFormatting.MenuBarSegment], pointSize: CGFloat) -> Text {
        row.reduce(Text("")) { accumulated, segment in
            accumulated + Text(segment.leadingSeparator) + text(for: segment, pointSize: pointSize)
        }
        .font(.system(size: pointSize).monospacedDigit())
    }

    private func text(for segment: UsageFormatting.MenuBarSegment, pointSize: CGFloat) -> Text {
        let whole = segment.text as NSString
        let iconsOnly = manager.preferences.menuBarDisplayMode == .iconsOnly
        let figure = iconsOnly
            ? Text("")
            : Text(whole.substring(from: segment.markLength)).foregroundColor(color(for: segment))

        guard segment.markLength > 0 else { return figure }

        // Sized and offset exactly as the menu bar sizes its icon.
        let capHeight = NSFont.systemFont(ofSize: pointSize).capHeight
        let height = (capHeight * 1.4).rounded()
        let critical = manager.preferences.colorHighUsage && segment.emphasis == .critical
        let icon = ProviderIcon.tinted(
            segment.providerID,
            role: .init(critical: iconsOnly && critical, isStale: false),
            height: height
        )
        return Text(Image(nsImage: icon)).baselineOffset(((capHeight - height) / 2).rounded())
            + (iconsOnly
                ? Text("")
                : Text(whole.substring(with: NSRange(location: 1, length: segment.markLength - 1))))
            + figure
    }

    private func color(for segment: UsageFormatting.MenuBarSegment) -> Color {
        guard manager.preferences.colorHighUsage, segment.emphasis == .critical else {
            return .primary
        }
        return .red
    }

    private func pointSize(stacked: Bool) -> CGFloat {
        manager.preferences.menuBarDisplayMode.pointSize(
            manager.preferences.menuBarTextSize.pointSize(stacked: stacked)
        )
    }

    private func lineSpacing(rows: [[UsageFormatting.MenuBarSegment]], pointSize: CGFloat) -> CGFloat {
        guard rows.count > 1 else { return 0 }

        // The preview used to fudge its own spacing, which meant it was allowed
        // to disagree with the menu bar and did. Both now come from one number.
        //
        // A `VStack` stacks whole line boxes where `MenuBarLabelView` stacks the
        // glyphs, so the slack the real view leaves out has to be taken out
        // here too, which is what makes the gap on screen the same gap.
        let font = NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: .medium)
        let slack = font.ascender - font.capHeight - font.descender
        return manager.preferences.menuBarTextSize.stackedLineGap - slack
    }

    /// Shaped like a Max account mid-session: a quiet five hour window under a
    /// weekly one that is doing the real work, plus a Copilot month.
    private static let exampleEntries: [(id: ProviderID, state: ProviderState)] = {
        let now = Date()
        let claude = ProviderUsage(
            providerID: .claude,
            limits: [
                UsageLimit(
                    id: "session", name: "5-hour session", percentage: 32,
                    resetDate: now.addingTimeInterval(2 * 3600 + 14 * 60),
                    unit: .percentage, window: .session
                ),
                UsageLimit(
                    id: "weekly_all", name: "Weekly (all models)", percentage: 61,
                    resetDate: now.addingTimeInterval(3 * 86400),
                    unit: .percentage, window: .weekly
                )
            ],
            fetchedAt: now
        )
        let copilot = ProviderUsage(
            providerID: .githubCopilot,
            limits: [
                UsageLimit(
                    id: "premium_interactions", name: "AI credits", percentage: 40,
                    resetDate: now.addingTimeInterval(16 * 86400),
                    unit: .credits, window: .monthly
                )
            ],
            fetchedAt: now
        )
        return [(.claude, .loaded(claude)), (.githubCopilot, .loaded(copilot))]
    }()
}
