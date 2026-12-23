#if canImport(UIKit)
import UIKit

/// What block views need from the inline view that owns them.
@MainActor protocol InlineBlockHost: AnyObject {
    var theme: MarkitTheme { get }
    var styler: MarkitStyler { get }
    var codeCollapse: MarkitCodeCollapse? { get }
    var isTextSelectable: Bool { get }
    /// A block's height changed outside a render (image loaded, code expanded).
    func blockDidChangeHeight(_ block: InlineBlockView)
    /// Handles a tapped link. True lets the text view open it.
    func open(_ url: URL, attributes: [NSAttributedString.Key: Any]) -> Bool
    func loadImage(_ url: String) async -> UIImage?
    /// Whether the host draws diagrams; when false they stay code blocks.
    var drawsDiagrams: Bool { get }
    /// The host's drawing of a diagram, or nil to keep the code block.
    func drawDiagram(language: String, source: String) async -> UIView?
}

/// One block in a `MarkitInlineView`. Heights are cached per width, so a
/// settled block is measured once and only changed blocks lay out again.
@MainActor class InlineBlockView: UIView {
    weak var host: (any InlineBlockHost)?
    private(set) var document: MarkitDocument
    private(set) var plan: InlineBlockPlan
    private var measured: (width: CGFloat, height: CGFloat)?

    init(host: any InlineBlockHost, document: MarkitDocument, plan: InlineBlockPlan) {
        self.host = host
        self.document = document
        self.plan = plan
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitInlineView") }

    /// Whether this view can show `plan` by updating in place.
    func accepts(_ plan: InlineBlockPlan) -> Bool { plan.kind == self.plan.kind }

    func update(document: MarkitDocument, plan: InlineBlockPlan) {
        let change = BlockChange.start(from: self.document, self.plan.range, to: document, plan.range)
        self.document = document
        self.plan = plan
        if let change { contentDidChange(from: change) }
    }

    /// Theme, traits or options changed.
    func restyle() { contentDidChange(from: 0) }

    /// Subclasses rebuild their content here and call `super`. Everything
    /// before `start` (UTF-16, from the start of the block) looks as it did.
    func contentDidChange(from start: Int) {
        measured = nil
        setNeedsLayout()
    }

    final func height(for width: CGFloat) -> CGFloat {
        if let measured, measured.width == width { return measured.height }
        let height = max(0, ceil(measure(width: width)))
        measured = (width, height)
        return height
    }

    /// Height at `width`; called only when the cache misses.
    func measure(width: CGFloat) -> CGFloat { 0 }

    /// Reports a height change that no render caused.
    func heightDidChange() {
        measured = nil
        setNeedsLayout()
        host?.blockDidChangeHeight(self)
    }

    /// Called once when the view leaves the inline view.
    func discard() {}

    var styler: MarkitStyler { host?.styler ?? MarkitStyler(theme: .standard, traits: traitCollection) }
    var theme: MarkitTheme { host?.theme ?? .standard }
}

#endif
