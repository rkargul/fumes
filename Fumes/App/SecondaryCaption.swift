import SwiftUI

extension View {
    /// The house style for an explanatory line: small type in the secondary
    /// color. Used under controls, beside quota figures, and for every footnote
    /// in Settings, which is 24 places that were each spelling out the same two
    /// modifiers.
    ///
    /// Deliberately does **not** include `.fixedSize(horizontal:vertical:)`.
    /// Only about a third of these lines are long enough to wrap, and applying
    /// it to a line that currently truncates would change the layout, so it
    /// stays explicit at the sites that actually want it.
    func secondaryCaption(_ font: Font = .caption) -> some View {
        self.font(font).foregroundStyle(.secondary)
    }
}
