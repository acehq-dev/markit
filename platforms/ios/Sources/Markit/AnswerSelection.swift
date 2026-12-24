#if canImport(UIKit)
import UIKit

/// A real text view over a text of the answer, there only while some of it is selected.
@MainActor final class AnswerSelection: NSObject, UIGestureRecognizerDelegate {
    /// A text and where it is.
    struct Spot { let block: LaidBlock; let parent: UIView; let frame: CGRect; let text: NSAttributedString; let wraps: Bool }

    let block: LaidBlock
    let text: CopyTextView
    private let layout: TextLayout
    private let inBlock: CGFloat?
    private let onEnd: () -> Void
    private var anchor = NSRange(location: 0, length: 0)
    private var outside: UITapGestureRecognizer?

    /// Selects the word at `point`, in the points of the spot's parent.
    init(_ spot: Spot, at point: CGPoint, onEnd: @escaping () -> Void) {
        block = spot.block
        self.onEnd = onEnd
        inBlock = spot.block is LaidBlock.Text ? 0 : nil
        layout = TextLayout(wraps: true)
        let words = NSMutableAttributedString(attributedString: spot.text)
        // The pieces below still draw what is behind the words.
        words.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: words.length))
        layout.replace(from: 0, with: words)
        let size = layout.extent(width: spot.wraps ? spot.frame.width : TextLayout.unwrappedWidth)
        text = CopyTextView(frame: CGRect(origin: spot.frame.origin, size: CGSize(width: spot.wraps ? spot.frame.width : ceil(size.width) + 2, height: max(spot.wraps ? spot.frame.height : 0, ceil(size.height)))),
                            textContainer: layout.container)
        super.init()
        text.isScrollEnabled = false
        text.scrollsToTop = false
        text.backgroundColor = .clear
        text.textContainerInset = .zero
        text.adjustsFontForContentSizeCategory = false
        text.allowsSelection = true
        spot.parent.addSubview(text)
        text.isSelectable = true
        text.becomeFirstResponder()
        anchor = word(at: text.convert(point, from: spot.parent))
        text.selectedRange = anchor

        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        spot.parent.window?.addGestureRecognizer(tap)
        outside = tap
    }

    private func word(at point: CGPoint) -> NSRange {
        guard let position = text.closestPosition(to: point) else { return NSRange(location: 0, length: 0) }
        let tokenizer = text.tokenizer
        guard let range = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.backward))
            ?? tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward)) else {
            return NSRange(location: text.offset(from: text.beginningOfDocument, to: position), length: 0)
        }
        return NSRange(location: text.offset(from: text.beginningOfDocument, to: range.start), length: text.offset(from: range.start, to: range.end))
    }

    /// The finger that started the selection moved on.
    func extend(to point: CGPoint) {
        let range = NSUnionRange(anchor, word(at: point))
        if range != text.selectedRange { text.selectedRange = range }
    }

    func offerMenu() {
        guard text.selectedRange.length > 0 else { onEnd(); return }
        if #available(iOS 16, *) {
            let menu = UIEditMenuInteraction(delegate: self)
            text.addInteraction(menu)
            let place = text.selectedTextRange.map { text.firstRect(for: $0) } ?? text.bounds
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: place.midX, y: place.minY)))
        } else {
            UIMenuController.shared.showMenu(from: text, rect: text.selectedTextRange.map { text.firstRect(for: $0) } ?? text.bounds)
        }
    }

    /// Stays over its text when that moves.
    func follow(_ frame: MarkitFrame) {
        guard let at = frame.blocks.firstIndex(where: { $0 === block }) else { onEnd(); return }
        if inBlock != nil, text.frame.minY != frame.tops[at] { text.frame.origin.y = frame.tops[at] }
    }

    func end() {
        if let outside { outside.view?.removeGestureRecognizer(outside) }
        outside = nil
        text.resignFirstResponder()
        text.removeFromSuperview()
    }

    @objc private func tappedOutside(_ tap: UITapGestureRecognizer) { onEnd() }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !text.bounds.contains(touch.location(in: text))
    }
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

@available(iOS 16, *)
extension AnswerSelection: UIEditMenuInteractionDelegate {
    nonisolated func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        MainActor.assumeIsolated { text.selectedTextRange.map { text.firstRect(for: $0) } ?? text.bounds }
    }
}
#endif
