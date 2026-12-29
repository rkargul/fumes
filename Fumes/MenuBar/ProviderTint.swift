import AppKit
import SwiftUI
import FumesCore

/// The color a provider is identified by.
///
/// Shared rather than private to the menu bar, because the settings preview has
/// to draw exactly the same dots as the menu bar itself; two copies of these
/// numbers would drift the moment one is adjusted.
enum ProviderTint {

    /// Two variants each, because a single fixed color cannot stay legible on
    /// both a white menu bar and a black one: the darker value is used on
    /// light, the brighter on dark.
    static func color(for provider: ProviderID) -> NSColor {
        switch provider {
        // Anthropic's clay orange.
        case .claude: .dynamic(light: (0.76, 0.37, 0.24), dark: (0.85, 0.47, 0.34))
        // GitHub's purple, which is what Copilot is drawn in across its own UI.
        case .githubCopilot: .dynamic(light: (0.51, 0.31, 0.87), dark: (0.64, 0.44, 0.97))
        // OpenAI's teal green, kept clear of the amber and red severity bands.
        case .codex: .dynamic(light: (0.05, 0.55, 0.43), dark: (0.18, 0.76, 0.60))
        }
    }

    static func swiftUIColor(for provider: ProviderID) -> Color {
        Color(nsColor: color(for: provider))
    }

    /// The color a usage bar is filled with.
    ///
    /// Healthy is the provider's own color rather than green, so a row is
    /// recognizable as Claude or Copilot before any of its words are read.
    ///
    /// That costs something, and the amber is what pays for it: warning used to
    /// be plain `.orange`, which is very nearly the clay orange Claude is drawn
    /// in, so a healthy Claude bar and a warning one would have been the same
    /// bar. Amber is far enough round the wheel to still register as a change.
    /// Critical stays system red, which no provider color comes near.
    static func barColor(for provider: ProviderID, severity: UsageSeverity) -> Color {
        switch severity {
        case .critical: .red
        case .warning: Color(nsColor: .dynamic(light: (0.85, 0.65, 0.13), dark: (0.95, 0.77, 0.24)))
        case .healthy, .unknown: swiftUIColor(for: provider)
        }
    }
}

/// Point sizes for the menu bar text.
///
/// The enum itself lives in the core, which draws nothing and so has no
/// business naming point sizes. Stacked figures have to fit two lines into the
/// same bar one line had, so they are smaller at every setting.
extension MenuBarTextSize {
    func pointSize(stacked: Bool) -> CGFloat {
        switch (self, stacked) {
        case (.small, false): 11
        case (.medium, false): 12
        case (.large, false): 14
        case (.small, true): 9
        case (.medium, true): 10
        case (.large, true): 11
        }
    }

    /// Daylight between two stacked rows.
    ///
    /// `MenuBarLabelView` lays the rows out by their cap height, so this is
    /// space the user can see rather than slack being taken back out of a line
    /// box. Two rows of cap height are roughly 1.4 times the point size, which
    /// is what leaves less room to spare the larger the text gets; the view
    /// clamps whatever is asked for here to what the bar can actually hold.
    var stackedLineGap: CGFloat {
        switch self {
        case .small: 4
        case .medium: 3
        case .large: 2
        }
    }
}

/// A provider's icon at `size` points, in the provider's own color. The popover
/// header, the tab bar and Settings all drew this by hand.
struct ProviderIconView: View {
    let id: ProviderID
    let size: CGFloat

    var body: some View {
        ProviderIcon.image(for: id)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(ProviderTint.swiftUIColor(for: id))
    }
}

/// The mark drawn wherever a provider is identified, in place of a plain dot.
///
/// A generic SF Symbol referenced by name, never the provider's own logo: the
/// logos are their owners' trademarks and cannot be shipped under MIT. Symbols
/// scale to every size and take whatever tint they are given.
enum ProviderIcon {

    /// The one place providers are mapped to SF Symbols (all on macOS 14).
    static func symbolName(for provider: ProviderID) -> String {
        switch provider {
        case .claude: "bubble.left.fill"
        case .githubCopilot: "airplane"
        case .codex: "terminal.fill"
        }
    }

    static func image(for provider: ProviderID) -> Image {
        Image(systemName: symbolName(for: provider))
    }

    /// The icon filled with `color`, for places that draw an `NSImage` as is,
    /// such as a text attachment, rather than tinting a template.
    ///
    /// Tinted inside the drawing handler so a dynamic color is resolved against
    /// the appearance at draw time, which keeps the mark right when the menu bar
    /// flips between light and dark. The transparency layer confines the
    /// `sourceIn` fill to the icon instead of whatever lies beneath it.
    @MainActor static func tinted(_ provider: ProviderID, role: TintRole, height: CGFloat) -> NSImage {
        let key = TintKey(provider: provider, role: role, height: height)
        if let cached = cache[key] { return cached }
        let image = makeTinted(provider, color: role.color(for: provider), height: height)
        if cache.count > 32 { cache.removeAll() }
        cache[key] = image
        return image
    }

    /// What a mark is tinted by, as a value that compares equal across calls.
    ///
    /// Keyed on this rather than on an `NSColor`: `ProviderTint.color(for:)` and
    /// `withAlphaComponent` return a new, identity-compared instance every time,
    /// so a color key never matched and every label rebuild redrew all the icons.
    /// The color is built only on a miss, and still resolved at draw time.
    enum TintRole: Hashable {
        /// The provider's own color.
        case provider
        /// The provider's own color, dimmed because the data is aging.
        case providerStale
        /// Severity red, which replaces the provider color on a critical figure.
        case critical
        case criticalStale

        init(critical: Bool, isStale: Bool) {
            self = switch (critical, isStale) {
            case (false, false): .provider
            case (false, true): .providerStale
            case (true, false): .critical
            case (true, true): .criticalStale
            }
        }

        /// How far aging figures are faded. Low enough to be unmistakable beside
        /// a fresh reading, high enough to stay legible on its own.
        /// `MenuBarController.attributedRow` explains why dimming is the signal.
        static let staleAlpha: CGFloat = 0.45

        func color(for provider: ProviderID) -> NSColor {
            switch self {
            case .provider: ProviderTint.color(for: provider)
            case .providerStale: ProviderTint.color(for: provider).withAlphaComponent(Self.staleAlpha)
            case .critical: .systemRed
            case .criticalStale: NSColor.systemRed.withAlphaComponent(Self.staleAlpha)
            }
        }
    }

    private struct TintKey: Hashable {
        let provider: ProviderID
        let role: TintRole
        let height: CGFloat
    }

    /// Images are lazy drawing closures, so reusing one is safe and saves
    /// rebuilding it on every label redraw. Stale variants are separate roles,
    /// so they are cached separately.
    @MainActor private static var cache: [TintKey: NSImage] = [:]

    @MainActor
    private static func makeTinted(_ provider: ProviderID, color: NSColor, height: CGFloat) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: height, weight: .regular)
        let base = NSImage(
            systemSymbolName: symbolName(for: provider),
            accessibilityDescription: provider.displayName
        )?.withSymbolConfiguration(config) ?? NSImage()
        let size = NSSize(width: height, height: height)
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            let natural = base.size
            if natural.width > 0, natural.height > 0 {
                let scale = min(rect.width / natural.width, rect.height / natural.height)
                let fitted = NSSize(width: natural.width * scale, height: natural.height * scale)
                base.draw(in: NSRect(
                    x: rect.midX - fitted.width / 2,
                    y: rect.midY - fitted.height / 2,
                    width: fitted.width,
                    height: fitted.height
                ))
            }
            color.set()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
            return true
        }
    }
}
