import AppKit
import SwiftUI

/// The color the app tints its own controls with: toggles, pickers, prominent
/// buttons, the selected settings tab.
///
/// This cannot be done from the asset catalogue. A macOS app may declare an
/// accent color asset and `NSAccentColorName` in its Info.plist, and
/// `Color.accentColor` still resolves to whatever the user picked in System
/// Settings, so the asset buys nothing. The tint therefore has to be applied to
/// each SwiftUI hierarchy explicitly, which `MenuBarController` does at the two
/// places it hosts one.
enum AppAccent {

    /// The clay orange of the app icon.
    ///
    /// Close to Claude's tint in `ProviderTint` but deliberately its own value:
    /// one answers "what color is this app", the other "which provider is this
    /// row", and Anthropic changing their orange should not repaint the app's
    /// checkboxes.
    static var nsColor: NSColor {
        .dynamic(light: (0.788, 0.392, 0.259), dark: (0.878, 0.541, 0.388))
    }

    static var color: Color { Color(nsColor: nsColor) }
}

extension NSColor {

    /// One color with a light and a dark variant, resolved against whatever
    /// appearance it is drawn in.
    ///
    /// A single fixed value cannot stay legible on both a white background and
    /// a black one: the darker variant is used on light, the brighter on dark.
    static func dynamic(
        light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (red, green, blue) = isDark ? dark : light
            return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        }
    }
}
