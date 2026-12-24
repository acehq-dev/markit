#if canImport(UIKit)
import UIKit

/// Text in TextKit 1 form, without a view. TextKit only asks that one thread
/// at a time uses it, so an answer's text is laid out in the background and
/// then handed to the text view that shows it.
final class TextLayout: @unchecked Sendable {
    let storage = NSTextStorage()
    let layout: NSLayoutManager
    let container: NSTextContainer
    private let wraps: Bool
    /// Links are kept under another name while the text is drawn without a
    /// text view: TextKit alone underlines links and colours them itself.
    private var hidesLinks = true
    static let hiddenLink = NSAttributedString.Key("dev.markit.link")

    /// Width for text that never wraps.
    static let unwrappedWidth: CGFloat = 20_000

    init(wraps: Bool, layout: NSLayoutManager = NSLayoutManager()) {
        self.layout = layout
        let container = SteadyTextContainer(size: CGSize(width: wraps ? 0 : Self.unwrappedWidth, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        container.held = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        self.container = container
        self.wraps = wraps
    }

    /// Replaces the text from `start` on, keeping the layout of everything before it.
    func replace(from start: Int, with text: NSAttributedString) {
        let changed = NSRange(location: start, length: storage.length - start)
        storage.replaceCharacters(in: changed, with: hidesLinks ? Self.hidingLinks(text) : text)
    }

    var hasLinks: Bool {
        var found = false
        for key in [NSAttributedString.Key.link, Self.hiddenLink] where !found {
            storage.enumerateAttribute(key, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
                if value != nil { found = true; stop.pointee = true }
            }
        }
        return found
    }

    /// Gives links back their name, for a text view.
    func showLinks() {
        guard hidesLinks else { return }
        hidesLinks = false
        Self.rename(Self.hiddenLink, to: .link, in: storage)
    }

    private static func hidingLinks(_ text: NSAttributedString) -> NSAttributedString {
        let output = NSMutableAttributedString(attributedString: text)
        rename(.link, to: hiddenLink, in: output)
        return output
    }

    private static func rename(_ key: NSAttributedString.Key, to name: NSAttributedString.Key, in text: NSMutableAttributedString) {
        text.beginEditing()
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let value else { return }
            text.removeAttribute(key, range: range)
            text.addAttribute(name, value: value, range: range)
        }
        text.endEditing()
    }

    /// Size of the text laid out at `width` (ignored when it never wraps).
    /// The layout stays, so drawing the view at that width does not repeat it.
    func size(width: CGFloat = 0) -> CGSize {
        resize(to: wraps ? width : Self.unwrappedWidth)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        // Right-to-left lines sit at the far edge of the unbounded width; bring that edge in to the text.
        if !wraps, used.minX > 0 { resize(to: ceil(used.width)) }
        return CGSize(width: ceil(used.width), height: ceil(used.height))
    }

    /// How far right and down the text reaches, laid out at `width`.
    func extent(width: CGFloat) -> CGSize {
        resize(to: width)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: used.maxX, height: used.maxY)
    }

    private func resize(to width: CGFloat) { (container as? SteadyTextContainer)?.resize(to: width) }
}

extension NSAttributedString {
    /// The text with formulas as their source, to copy or read out.
    func source(in range: NSRange? = nil) -> String {
        var text = ""
        enumerateAttribute(.markitRaw, in: range ?? NSRange(location: 0, length: length)) { value, range, _ in
            text += (value as? String) ?? (string as NSString).substring(with: range)
        }
        return text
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
#endif
