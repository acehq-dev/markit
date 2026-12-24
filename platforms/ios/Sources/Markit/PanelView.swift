#if canImport(UIKit)
import UIKit

/// The frame around code or a table, its header, and sideways scrolling when
/// the content is wider. Only pieces near the screen have views.
final class PanelView: UIView, UIScrollViewDelegate {
    private unowned let host: MarkitAnswerView
    private(set) var block: LaidBlock.Panel?
    private var look: MarkitLook?
    private var near: Range<CGFloat> = 0..<0
    /// Holds the pieces: the scroller, or a plain view when nothing scrolls.
    private(set) var strip = UIView()
    private var pieces: [PieceView] = []
    private var first = 0
    private var header: PieceView?
    private var copy: LabelView?
    private var footer: LabelView?
    private var copied: DispatchWorkItem?

    init(host: MarkitAnswerView) {
        self.host = host
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(strip)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitAnswerView") }

    /// Shows the pieces inside `near`, in points from the top of the panel.
    func show(_ block: LaidBlock.Panel, look: MarkitLook, top: CGFloat, near: Range<CGFloat>) {
        let place = CGRect(x: block.left, y: top, width: block.shownWidth, height: block.height)
        if frame != place { frame = place }
        let fresh = self.block !== block || self.look != look
        guard fresh || self.near != near else { return }
        self.block = block; self.look = look; self.near = near
        if fresh { arrange(block, look) }
        showPieces()
    }

    private func arrange(_ block: LaidBlock.Panel, _ look: MarkitLook) {
        let theme = look.theme, content = block.content, width = block.shownWidth
        layer.cornerRadius = theme.codeCornerRadius
        layer.borderWidth = theme.borderWidth
        backgroundColor = theme.codeBlockBackground
        colourBorder()

        let bottom = block.height - (content.footer?.piece.height ?? 0)
        let wide = content.width > width
        if wide != (strip is UIScrollView) {
            strip.removeFromSuperview(); pieces = []; first = 0
            strip = wide ? scroller() : UIView()
            insertSubview(strip, at: 0)
        }
        let place = CGRect(x: 0, y: 0, width: width, height: bottom)
        if strip.frame != place { strip.frame = place }
        if let scroller = strip as? UIScrollView {
            let size = CGSize(width: content.width, height: bottom)
            if scroller.contentSize != size { scroller.contentSize = size }
        }

        if let piece = content.header {
            let view = header ?? PieceView()
            if header == nil { header = view; addSubview(view) }
            view.show(piece, top: 0, far: width, look: look)
            labelCopy(done: copied != nil)
        } else { header?.removeFromSuperview(); header = nil; copy?.removeFromSuperview(); copy = nil }

        if let footer = content.footer {
            let view = self.footer ?? LabelView()
            if self.footer == nil {
                self.footer = view; addSubview(view)
                view.addTarget(self, action: #selector(toggle), for: .touchUpInside)
            }
            view.show(footer.piece.drawing, at: .zero, name: footer.name, in: CGRect(x: 0, y: bottom, width: width, height: footer.piece.height))
            view.accessibilityValue = content.folded == true ? "Collapsed" : "Expanded"
        } else { footer?.removeFromSuperview(); footer = nil }
    }

    private func scroller() -> UIScrollView {
        let scroller = UIScrollView()
        scroller.showsHorizontalScrollIndicator = false
        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.scrollsToTop = false
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.delegate = self
        return scroller
    }

    private func showPieces() {
        guard let block, let look else { return }
        let all = block.content.pieces, top = block.content.top
        let start = all.firstIndex { top + $0.top + $0.height >= near.lowerBound } ?? all.count
        let end = all[start...].firstIndex { top + $0.top > near.upperBound } ?? all.count
        if pieces.isEmpty || start >= first + pieces.count || end <= first { pieces.forEach { $0.removeFromSuperview() }; pieces = []; first = start }
        while !pieces.isEmpty, first < start { pieces.removeFirst().removeFromSuperview(); first += 1 }
        while !pieces.isEmpty, first + pieces.count > end { pieces.removeLast().removeFromSuperview() }
        while first > start { first -= 1; pieces.insert(add(), at: 0) }
        while first + pieces.count < end { pieces.append(add()) }
        // Wider than the text and only ever doubled, so a longer line does not redraw every other one. The scroller cuts it off.
        var far = block.shownWidth
        if block.content.table == nil { while far < block.content.width { far *= 2 } } else { far = block.content.width }
        let window = self.window(far)
        for (at, view) in pieces.enumerated() {
            let piece = all[first + at]
            view.show(piece, top: top + piece.top, left: block.content.side, far: far, window: window, look: look)
        }
    }
    private func add() -> PieceView { let view = PieceView(); strip.addSubview(view); return view }

    /// The part across that is drawn: all of it, unless it is far wider than the screen.
    private func window(_ far: CGFloat) -> Range<CGFloat>? {
        guard let scroller = strip as? UIScrollView, far > 4 * bounds.width else { return nil }
        let step = max(1, bounds.width / 2)
        let from = max(0, (scroller.contentOffset.x / step).rounded(.down) * step - bounds.width / 2)
        return from..<(from + 2.5 * bounds.width)
    }

    private var across: Range<CGFloat>?
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let block, block.content.width > 4 * bounds.width else { return }
        let now = window(block.content.width)
        if now != across { across = now; showPieces() }
    }

    // MARK: Header and footer

    private func labelCopy(done: Bool) {
        guard let block, let look, let labels = block.content.copy, let header = block.content.header else { return }
        let view = copy ?? LabelView()
        if copy == nil { copy = view; addSubview(view); view.addTarget(self, action: #selector(copyCode), for: .touchUpInside) }
        let label = done ? labels.after : labels.before, side = look.theme.codeInsets.right
        let frame = CGRect(x: block.width - side - FrameBuilder.copyWidth, y: 0, width: FrameBuilder.copyWidth + side, height: header.height - look.theme.borderWidth)
        view.show(label.drawing, at: CGPoint(x: look.down(FrameBuilder.copyWidth - label.size.width), y: look.down((frame.height - label.size.height) / 2)),
                  name: done ? "Copied" : "Copy code", in: frame)
    }

    @objc private func copyCode() {
        guard let block else { return }
        UIPasteboard.general.string = block.document.source(in: block.plan.range)
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        copied?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.copied = nil; self?.labelCopy(done: false) }
        copied = end
        labelCopy(done: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: end)
    }

    @objc private func toggle() { if let block { host.toggleFold(block.plan) } }

    // MARK: What the host asks

    var buttons: [UIView] { [copy, footer].compactMap { $0 } }

    /// Covers or uncovers the words of every piece that touches `area`, in this view's points.
    func cover(_ area: CGRect?) {
        for view in pieces { view.covered = area.map { $0.minY < view.frame.maxY - 1 && $0.maxY > view.frame.minY + 1 } ?? false }
    }

    func target(at point: CGPoint) -> Piece.Target? {
        guard let block, strip.frame.contains(point) else { return nil }
        let inside = strip.convert(point, from: self), y = inside.y - block.content.top
        guard let piece = block.content.pieces.first(where: { y >= $0.top && y < $0.top + $0.height }) else { return nil }
        return piece.target(at: CGPoint(x: inside.x - block.content.side, y: y - piece.top))
    }

    private func colourBorder() {
        guard let look else { return }
        let color = block?.content.table == nil ? look.theme.codeBorder : look.theme.tableBorder
        layer.borderColor = color.resolvedColor(with: traitCollection).cgColor
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previous) { colourBorder() }
    }
}

extension Piece {
    func target(at point: CGPoint) -> Target? {
        // A fingertip is wide.
        targets.first { $0.places.contains { $0.insetBy(dx: -4, dy: -2).contains(point) } }
    }
}
#endif
