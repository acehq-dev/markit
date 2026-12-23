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

/// A TextKit 1 text view, so text can be measured and decorated by range.
@MainActor final class InlineTextStack {
    let storage: NSTextStorage
    let layout: NSLayoutManager
    let view: CopyTextView
    private let container: SteadyTextContainer
    private let wraps: Bool

    /// Width for text that never wraps.
    private static let unwrappedWidth: CGFloat = 20_000

    init(wraps: Bool) {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = SteadyTextContainer(size: CGSize(width: wraps ? 0 : Self.unwrappedWidth, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        container.held = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = CopyTextView(frame: .zero, textContainer: container)
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.adjustsFontForContentSizeCategory = false
        self.storage = storage
        self.layout = layout
        self.container = container
        self.view = view
        self.wraps = wraps
    }

    /// Replaces the text from `start` on, keeping the layout of everything before it.
    func replace(from start: Int, with text: NSAttributedString) {
        storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start), with: text)
    }

    /// Size of the text laid out at `width` (ignored when it never wraps).
    /// The layout stays, so drawing the view at that width does not repeat it.
    func size(width: CGFloat = 0) -> CGSize {
        container.resize(to: wraps ? width : Self.unwrappedWidth)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        // Right-to-left lines sit at the far edge of the unbounded width; bring that edge in to the text.
        if !wraps, used.minX > 0 { container.resize(to: ceil(used.width)) }
        return CGSize(width: ceil(used.width), height: ceil(used.height))
    }

    /// Bounding rect of a character range in text view coordinates.
    func rect(for characters: NSRange) -> CGRect? {
        let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        return layout.boundingRect(forGlyphRange: glyphs, in: container)
    }

    func ensureLayout() { layout.ensureLayout(for: container) }

    /// The link attributes under a point in text view coordinates, if any.
    func link(at point: CGPoint) -> (url: URL, attributes: [NSAttributedString.Key: Any])? {
        guard storage.length > 0 else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container)
        let bounds = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard bounds.contains(point) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        let attributes = storage.attributes(at: index, effectiveRange: nil)
        guard let url = attributes[.link] as? URL ?? (attributes[.link] as? String).flatMap(URL.init(string:)) else { return nil }
        return (url, attributes)
    }

    func applyLinkStyle(_ theme: MarkitTheme) {
        if let color = theme.linkColor { view.linkTextAttributes = [.foregroundColor: color] }
    }
}

/// A container only its owner resizes. UITextView sets the container's size to
/// its own frame, and measures by resizing it and back; each change throws away
/// the layout, so text would be laid out three times to be shown once.
private final class SteadyTextContainer: NSTextContainer {
    var held = false
    override var size: CGSize {
        get { super.size }
        set { if !held { super.size = newValue } }
    }
    func resize(to width: CGFloat) {
        guard super.size.width != width else { return }
        super.size = CGSize(width: width, height: .greatestFiniteMagnitude)
    }
}

/// Copies attachment runs as their original source.
///
/// Most text is read and scrolled past, never selected, and a text view spends
/// most of its creation on selection: gestures, loupes, drag and drop. This one
/// is born without them and gets them when it is first touched, or read by
/// VoiceOver or another accessibility client.
final class CopyTextView: UITextView {
    private var ready = false
    private var awake = false
    /// Whether the text may be selected.
    var allowsSelection = false {
        didSet { if awake, oldValue != allowsSelection { super.isSelectable = allowsSelection } }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        ready = true
        super.isEditable = false
        super.isSelectable = false
    }
    required init?(coder: NSCoder) { fatalError("Use init(frame:textContainer:)") }

    // UITextView's initializer turns both on through these setters.
    override var isEditable: Bool {
        get { super.isEditable }
        set { if ready { super.isEditable = newValue } }
    }
    override var isSelectable: Bool {
        get { super.isSelectable }
        set { if ready { super.isSelectable = newValue } }
    }

    private func wake() {
        guard !awake, ready else { return }
        awake = true
        if allowsSelection { super.isSelectable = true }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if self.point(inside: point, with: event) { wake() }
        return super.hitTest(point, with: event)
    }
    override var isAccessibilityElement: Bool {
        get { wake(); return super.isAccessibilityElement }
        set { super.isAccessibilityElement = newValue }
    }
    override var canBecomeFirstResponder: Bool { wake(); return super.canBecomeFirstResponder }

    override func copy(_ sender: Any?) {
        var text = ""
        attributedText.enumerateAttribute(.markitRaw, in: selectedRange) { value, range, _ in
            text += (value as? String) ?? (attributedText.string as NSString).substring(with: range)
        }
        UIPasteboard.general.string = text
    }
}
#endif
