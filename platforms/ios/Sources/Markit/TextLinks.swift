#if canImport(UIKit)
import UIKit

/// Opens the links of a block's text: through the text view, or with a tap of
/// its own while the text cannot be selected and text views ignore links.
@MainActor final class TextLinks: NSObject, UITextViewDelegate {
    weak var host: (any InlineBlockHost)?

    private final class LinkTap: UITapGestureRecognizer {
        weak var text: InlineTextStack?
    }

    /// Call again when the text, the theme or whether it is selectable changed.
    func serve(_ text: InlineTextStack, selectable: Bool, theme: MarkitTheme) {
        text.applyLinkStyle(theme)
        text.view.delegate = self
        text.view.allowsSelection = selectable
        let tap = text.view.gestureRecognizers?.lazy.compactMap { $0 as? LinkTap }.first
        let needed = !selectable && text.text.hasLinks
        if !needed, let tap {
            text.view.removeGestureRecognizer(tap)
        } else if needed, tap == nil {
            let tap = LinkTap(target: self, action: #selector(tapped(_:)))
            tap.text = text
            text.view.addGestureRecognizer(tap)
        }
    }

    @objc private func tapped(_ tap: LinkTap) {
        guard let text = tap.text, let link = text.link(at: tap.location(in: text.view)) else { return }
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
