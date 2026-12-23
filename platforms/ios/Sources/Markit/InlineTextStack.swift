#if canImport(UIKit)
import UIKit

/// TextKit 1 text and the pane that shows it, so text can be measured and
/// decorated by range.
@MainActor final class InlineTextStack {
    let text: TextLayout
    let view: TextPane
    var storage: NSTextStorage { text.storage }
    private var layout: NSLayoutManager { text.layout }
    private var container: NSTextContainer { text.container }

    /// `text` may already hold laid-out text, which then belongs to this pane.
    init(_ text: TextLayout) {
        self.text = text
        view = TextPane(text)
    }

    /// Replaces the text from `start` on, keeping the layout of everything before it.
    func replace(from start: Int, with new: NSAttributedString) {
        // Text that grows keeps changing: a text view redraws only the lines that did.
        if start > 0 { view.wake() }
        text.replace(from: start, with: new)
        view.setNeedsDisplay()
    }

    func size(width: CGFloat = 0) -> CGSize { text.size(width: width) }

    /// Bounding rect of a character range in the pane's coordinates.
    func rect(for characters: NSRange) -> CGRect? {
        let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        return layout.boundingRect(forGlyphRange: glyphs, in: container)
    }

    func ensureLayout() { layout.ensureLayout(for: container) }

    /// The link attributes under a point in the pane's coordinates, if any.
    func link(at point: CGPoint) -> (url: URL, attributes: [NSAttributedString.Key: Any])? {
        guard storage.length > 0 else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container)
        let bounds = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard bounds.contains(point) else { return nil }
        let index = layout.characterIndexForGlyph(at: glyph)
        guard index < storage.length else { return nil }
        let attributes = storage.attributes(at: index, effectiveRange: nil)
        let link = attributes[.link] ?? attributes[TextLayout.hiddenLink]
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return nil }
        return (url, attributes)
    }

    func applyLinkStyle(_ theme: MarkitTheme) {
        if let color = theme.linkColor { view.linkColor = color } else if text.hasLinks { view.wake() }
    }
}

/// Shows laid-out text. Most text is read and scrolled past, and creating a
/// text view costs more than everything else about a paragraph, so the pane
/// draws the text itself until it is touched to be selected, changed, or read by VoiceOver or
/// another accessibility client. From then on a text view shows it.
@MainActor final class TextPane: UIView {
    private let text: TextLayout
    private(set) var textView: CopyTextView?

    weak var delegate: (any UITextViewDelegate)? { didSet { textView?.delegate = delegate } }
    /// Whether the text may be selected.
    var allowsSelection = false { didSet { textView?.allowsSelection = allowsSelection } }
    var linkColor: UIColor? { didSet { styleLinks() } }
    override var accessibilityValue: String? { didSet { textView?.accessibilityValue = accessibilityValue } }

    /// Larger text would need one large picture; a text view manages its own.
    private static let largestSide: CGFloat = 2_600, largestArea: CGFloat = 1_600_000

    init(_ text: TextLayout) {
        self.text = text
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("Use init(_:)") }

    /// Hands the text to a text view, for good.
    func wake() {
        guard textView == nil else { return }
        text.showLinks()
        let view = CopyTextView(frame: bounds, textContainer: text.container)
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.adjustsFontForContentSizeCategory = false
        view.delegate = delegate
        view.allowsSelection = allowsSelection
        view.accessibilityLabel = super.accessibilityLabel
        view.accessibilityValue = accessibilityValue
        textView = view
        styleLinks()
        addSubview(view)
        setNeedsDisplay()
    }

    /// Reads short text as one element, with `traits`. Text with links still
    /// needs its text view, which lets VoiceOver open them.
    func speak(as traits: UIAccessibilityTraits) {
        spoken = text.hasLinks ? nil : text.storage.source()
        accessibilityTraits = traits
    }
    private var spoken: String?

    private func styleLinks() {
        if let linkColor { textView?.linkTextAttributes = [.foregroundColor: linkColor] }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if max(bounds.width, bounds.height) > Self.largestSide || bounds.width * bounds.height > Self.largestArea { wake() }
        textView?.frame = bounds
    }

    override func draw(_ rect: CGRect) {
        guard textView == nil else { return }
        let glyphs = text.layout.glyphRange(for: text.container)
        text.layout.drawBackground(forGlyphRange: glyphs, at: .zero)
        text.layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if allowsSelection, self.point(inside: point, with: event) { wake() }
        return super.hitTest(point, with: event)
    }

    // The text view is the element; the pane only makes sure there is one.
    override var isAccessibilityElement: Bool {
        get { if spoken != nil { return true }; wake(); return false }
        set {}
    }
    override var accessibilityElements: [Any]? {
        get { if spoken != nil { return nil }; wake(); return textView.map { [$0] } }
        set {}
    }
    override func accessibilityElementCount() -> Int { if spoken != nil { return 0 }; wake(); return 1 }
    override var accessibilityLabel: String? {
        get { spoken ?? super.accessibilityLabel }
        set { super.accessibilityLabel = newValue; textView?.accessibilityLabel = newValue }
    }
}

/// Copies attachment runs as their original source.
///
/// A text view spends most of its creation on selection: gestures, loupes, drag
/// and drop. One that shows an answer while it streams is born without them and
/// gets them when it is first touched, or read by an accessibility client.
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
        UIPasteboard.general.string = attributedText.source(in: selectedRange)
    }
}
#endif
