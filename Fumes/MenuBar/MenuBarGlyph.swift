import AppKit
import FumesCore

/// The optional app glyph that leads the menu bar item.
///
/// One glyph cannot carry a per-provider color, so it follows
/// `UsageFormatting.menuBarIconStyle`: red when the worst figure shown is
/// critical, dimmed only when every shown provider has gone stale. It can
/// over-warn and never under-warn.
///
/// Drawn rather than handed over as a template. A template would let the menu
/// bar choose its shade, but it cannot also be red, and this one has to be.
/// The fill color is dynamic and resolved in the drawing handler, so it still
/// follows light and dark appearances without anything observing them.
enum MenuBarGlyph {

    /// - Parameters:
    ///   - highlightsCritical: the user's "Color high usage" choice. Off keeps
    ///     the glyph monochrome, like the figures.
    ///   - height: the point size to draw at, normally the figure font's.
    @MainActor
    static func image(
        _ icon: MenuBarIcon,
        style: UsageFormatting.MenuBarIconStyle,
        highlightsCritical: Bool,
        height: CGFloat
    ) -> NSImage? {
        guard let symbol = icon.symbolName else { return nil }

        let base = (style.severity == .critical && highlightsCritical)
            ? NSColor.systemRed
            : NSColor.labelColor
        let color = style.isStale
            ? base.withAlphaComponent(ProviderIcon.TintRole.staleAlpha)
            : base

        let configuration = NSImage.SymbolConfiguration(pointSize: height, weight: .regular)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }

        return NSImage(size: glyph.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // The transparency layer confines the `sourceIn` fill to the glyph
            // instead of whatever lies beneath it.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            glyph.draw(in: rect)
            color.set()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
            return true
        }
    }
}
