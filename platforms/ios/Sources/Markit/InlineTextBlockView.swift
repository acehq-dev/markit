#if canImport(UIKit)
import UIKit

/// Prose: paragraphs, headings, lists and quotes of one text root (or one
/// piece of a long root), with math attachments, links and quote bars.
final class InlineTextBlockView: InlineBlockView, UITextViewDelegate {
    private let text: InlineTextStack
    /// Quote bars; a GitHub alert's bar takes its accent instead of `quoteBar`.
    private var quotes: [(range: NSRange, depth: Int, color: UIColor?)] = []
    private var bars: [UIView] = []
    private var tap: UITapGestureRecognizer?

    /// The text is in place, styled and laid out, and only needs its view.
    private var ready: Bool

    init(host: any InlineBlockHost, document: MarkitDocument, plan: InlineBlockPlan, prepared: TextLayout?) {
        text = InlineTextStack(prepared ?? TextLayout(wraps: true))
        ready = prepared != nil
        super.init(host: host, document: document, plan: plan)
        text.view.delegate = self
        addSubview(text.view)
        contentDidChange(from: 0)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitInlineView") }

    override func contentDidChange(from start: Int) {
        if ready {
            ready = false
        } else {
            let changed = NSRange(location: plan.range.location + start, length: max(0, plan.range.length - start))
            text.replace(from: start, with: styler.attributed(document, range: changed))
        }
        let content = text.storage
        text.applyLinkStyle(theme)
        let selectable = host?.isTextSelectable ?? true
        // Selection also enables UITextView's own link taps; without it, a tap recognizer handles links.
        text.view.allowsSelection = selectable
        if selectable {
            tap.map(text.view.removeGestureRecognizer)
            tap = nil
        } else if tap == nil {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            text.view.addGestureRecognizer(recognizer)
            tap = recognizer
        }
        let alerts = document.spans.filter { $0.type == .alert }
        let palette = theme
        quotes = document.spans.compactMap { span in
            guard span.type == .quote else { return nil }
            let clipped = NSIntersectionRange(span.range, plan.range)
            guard clipped.length > 0 else { return nil }
            let alert = alerts.first { $0.start == span.start && $0.end == span.end }?.alert
            return (range: NSRange(location: clipped.location - plan.range.location, length: clipped.length), depth: span.depth ?? 1,
                    color: alert.flatMap { palette.alertColor(for: $0) })
        }
        text.view.accessibilityValue = spokenText(content)
        super.contentDidChange(from: start)
    }

    override func measure(width: CGFloat) -> CGFloat {
        text.size(width: width).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        text.view.frame = bounds
        layoutQuoteBars()
    }

    private func layoutQuoteBars() {
        if !quotes.isEmpty { text.ensureLayout() }
        var used = 0
        for quote in quotes {
            guard let rect = text.rect(for: quote.range) else { continue }
            if used == bars.count {
                let bar = UIView()
                bar.isAccessibilityElement = false
                insertSubview(bar, belowSubview: text.view)
                bars.append(bar)
            }
            let bar = bars[used]
            bar.backgroundColor = quote.color ?? theme.quoteBar
            bar.isHidden = false
            bar.frame = CGRect(x: CGFloat(quote.depth - 1) * theme.quoteIndent + 2, y: rect.minY,
                               width: theme.quoteBarWidth, height: rect.height)
            used += 1
        }
        for bar in bars[used...] { bar.isHidden = true }
    }

    /// Text with attachments read as their formula source, for VoiceOver.
    private func spokenText(_ content: NSAttributedString) -> String? {
        var hasAttachment = false
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length), options: []) { value, _, stop in
            if value != nil { hasAttachment = true; stop.pointee = true }
        }
        guard hasAttachment else { return nil }
        var spoken = ""
        content.enumerateAttributes(in: NSRange(location: 0, length: content.length), options: []) { attributes, range, _ in
            if attributes[.attachment] != nil {
                spoken += attributes[.markitRaw] as? String ?? ""
            } else {
                spoken += (content.string as NSString).substring(with: range)
            }
        }
        return spoken
    }

    /// Bounds, in this view, of a range of the document this block shows; nil when outside it.
    func rect(forDocumentRange range: NSRange) -> CGRect? {
        let clipped = NSIntersectionRange(range, plan.range)
        guard clipped.length > 0 else { return nil }
        text.ensureLayout()
        return text.rect(for: NSRange(location: clipped.location - plan.range.location, length: clipped.length))
            .map { text.view.convert($0, to: self) }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let link = text.link(at: recognizer.location(in: text.view)) else { return }
        _ = host?.open(link.url, attributes: link.attributes)
    }

    func textView(_ textView: UITextView, shouldInteractWith url: URL, in characterRange: NSRange,
                  interaction: UITextItemInteraction) -> Bool {
        let attributes = textView.attributedText.attributes(at: characterRange.location, effectiveRange: nil)
        // Previews and menus are for real links, not references or task boxes.
        guard interaction == .invokeDefaultAction else { return attributes[.markitReference] == nil && attributes[.markitTaskOffset] == nil }
        return host?.open(url, attributes: attributes) ?? false
    }
}
#endif
