import AppKit
import FumesCore

extension MenuBarDisplayMode {
    /// Compact is the user's text size taken down a point, floored so the
    /// stacked sizes stay legible. The other modes draw at the size chosen.
    func pointSize(_ base: CGFloat) -> CGFloat {
        self == .compact ? max(8, base - 1) : base
    }
}

/// Draws the status item title on one or two lines.
///
/// A status item button renders a single line and nothing else, so stacking a
/// five hour session above a weekly quota needs its own drawing. Keeping it in a
/// view rather than a pre-rendered image means the label is redrawn by AppKit
/// whenever the menu bar's appearance changes, so `labelColor` stays correct
/// across light, dark and tinted menu bars without anything observing them.
@MainActor
final class MenuBarLabelView: NSView {

    /// One attributed string per line, top first.
    var rows: [NSAttributedString] = [] {
        didSet {
            guard rows != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// An optional glyph drawn before the rows, centered on the bar's height.
    var leadingImage: NSImage? {
        didSet {
            guard leadingImage !== oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }

    /// Space between the glyph and the figures.
    private static let imageGap: CGFloat = 4

    private var leadingWidth: CGFloat {
        leadingImage.map { ceil($0.size.width) + Self.imageGap } ?? 0
    }

    /// Breathing room either side, matching what a plain status item title gets.
    static let horizontalPadding: CGFloat = 6

    /// Daylight between the rows, in points.
    ///
    /// Real visible space, because the rows are laid out by the height of their
    /// glyphs rather than the height of their line boxes. Stacking whole line
    /// boxes needed a negative value simply to fit two rows into the bar, and at
    /// the larger text sizes that negative value ate the gap along with the
    /// slack, leaving the two lines all but touching.
    var lineGap: CGFloat = 3 {
        didSet {
            guard lineGap != oldValue else { return }
            needsDisplay = true
        }
    }

    /// Left free above the top row and below the bottom one, so the pair never
    /// sits flush against the edges of the bar.
    private static let verticalInset: CGFloat = 1

    /// The width the status item needs, padding included.
    var fittingWidth: CGFloat {
        guard !rows.isEmpty else { return 0 }
        let widest = rows.map { $0.size().width }.max() ?? 0
        return ceil(widest) + leadingWidth + Self.horizontalPadding * 2
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: fittingWidth, height: NSView.noIntrinsicMetric)
    }

    override var isFlipped: Bool { true }

    /// Clicks belong to the status item button underneath, which owns the
    /// popover and the right-click menu. Answering nil leaves it in charge.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty else { return }

        if let image = leadingImage {
            let size = image.size
            image.draw(
                in: NSRect(
                    x: Self.horizontalPadding,
                    y: ((bounds.height - size.height) / 2).rounded(),
                    width: size.width, height: size.height
                ),
                from: .zero, operation: .sourceOver, fraction: 1,
                respectFlipped: true, hints: nil
            )
        }

        // Cap height, not line height. Every glyph this view ever draws is a
        // digit, a percent sign, a dot, a dash, an ellipsis or an infinity, and
        // all of them live inside the cap box. Measuring the box the text
        // actually occupies is what lets the gap be a real gap.
        let fonts = rows.map(Self.font)
        let capHeights = fonts.map(\.capHeight)
        let capTotal = capHeights.reduce(0, +)

        // The requested gap, but never more than there is room for. Guards
        // against a shorter menu bar than assumed, a larger text size added
        // later, or a third row, none of which should be able to clip.
        let available = bounds.height - Self.verticalInset * 2
        let gap = rows.count > 1
            ? min(lineGap, max(0, (available - capTotal) / CGFloat(rows.count - 1)))
            : 0

        let total = capTotal + gap * CGFloat(rows.count - 1)
        var capTop = ((bounds.height - total) / 2).rounded()

        for (index, row) in rows.enumerated() {
            let font = fonts[index]
            // `draw(at:)` positions the line box, whose top sits an ascender
            // above the baseline, while the glyphs start only a cap height
            // above it.
            row.draw(at: NSPoint(
                x: Self.horizontalPadding + leadingWidth,
                y: capTop - (font.ascender - font.capHeight)
            ))
            capTop += capHeights[index] + gap
        }
    }

    /// The font a row is set in, read from the string itself so the measurement
    /// cannot fall out of step with what is drawn.
    private static func font(for row: NSAttributedString) -> NSFont {
        guard row.length > 0,
              let font = row.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else {
            return .systemFont(ofSize: NSFont.systemFontSize)
        }
        return font
    }
}
