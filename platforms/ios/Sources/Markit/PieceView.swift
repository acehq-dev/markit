#if canImport(UIKit)
import UIKit

/// Draws one `Piece`. It has no text of its own to work out, so showing one costs a redraw.
final class PieceView: UIView {
    private(set) var piece: Piece?
    /// Inset of the text, and how wide whatever spreads is.
    private var left: CGFloat = 0, far: CGFloat = 0
    /// First point across that is drawn: a very long line is drawn only near the screen.
    private var from: CGFloat = 0
    /// A text view lies on top and shows the words while they are being selected.
    var covered = false { didSet { if covered != oldValue { setNeedsDisplay() } } }

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .topLeft
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    /// Room at the right for a slanted last letter.
    private static let slack: CGFloat = 2

    /// `top` is where the piece starts in the parent; `window` is the part across that is worth drawing.
    func show(_ piece: Piece, top: CGFloat, left: CGFloat = 0, far: CGFloat, window: Range<CGFloat>? = nil, look: MarkitLook) {
        let whole = piece.drawing.spreads ? far : look.up(piece.drawing.width + left + Self.slack)
        let part = window.map { $0.clamped(to: 0..<max(1, whole)) } ?? 0..<whole
        let place = CGRect(x: part.lowerBound, y: top, width: part.upperBound - part.lowerBound, height: piece.height)
        let fresh = self.piece !== piece || self.left != left || from != part.lowerBound || bounds.size != place.size || piece.drawing.spreads && self.far != far
        self.piece = piece; self.left = left; self.far = far; from = part.lowerBound
        if frame != place { frame = place }
        if fresh { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let piece, let context = UIGraphicsGetCurrentContext() else { return }
        if from != 0 { context.translateBy(x: -from, y: 0) }
        piece.drawing.draw(in: context, width: far, left: left, words: !covered)
    }
}

/// A short text that is tapped, such as Copy. Cheaper than a button and read out like one.
final class LabelView: UIControl {
    private var drawing: Drawing?
    private var place = CGPoint.zero

    init() {
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func show(_ drawing: Drawing, at place: CGPoint, name: String, in frame: CGRect) {
        accessibilityLabel = name
        if self.frame != frame { self.frame = frame }
        guard self.drawing !== drawing || self.place != place else { return }
        self.drawing = drawing; self.place = place
        setNeedsDisplay()
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.5 : 1 } }

    override func draw(_ rect: CGRect) {
        guard let drawing, let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: place.x, y: place.y)
        drawing.draw(in: context, width: bounds.width, left: 0, words: true)
    }
}
#endif
