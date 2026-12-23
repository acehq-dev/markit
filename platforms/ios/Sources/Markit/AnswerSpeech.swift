#if canImport(UIKit)
import UIKit

/// What VoiceOver reads of an answer: one element per text, code block and table, made when asked for.
@MainActor enum AnswerSpeech {
    final class Element: UIAccessibilityElement {
        var place = CGRect.zero
        weak var view: UIView?
        override var accessibilityFrame: CGRect {
            get { view.map { UIAccessibility.convertToScreenCoordinates(place, in: $0) } ?? .zero }
            set {}
        }
    }

    static func elements(of frame: MarkitFrame, in view: MarkitAnswerView) -> [Any] {
        frame.blocks.indices.flatMap { at -> [Any] in
            let block = frame.blocks[at]
            let place = CGRect(x: block.left, y: frame.tops[at], width: frame.look.width - block.left, height: block.height)
            switch block {
            case let text as LaidBlock.Text:
                let element = element(block.document.source(in: block.plan.range), place, in: view)
                let heading = block.document.spans.contains { $0.type == .heading && $0.start <= block.plan.range.location && $0.end >= NSMaxRange(block.plan.range) }
                element.accessibilityTraits = heading ? .header : .staticText
                element.accessibilityCustomActions = actions(text.slices.flatMap(\.targets), in: view)
                return [element]
            case let panel as LaidBlock.Panel:
                if let table = panel.content.table {
                    let rows = Dictionary(grouping: table.cells, by: \.place.row).sorted { $0.key < $1.key }
                    let element = element(rows.map { $0.value.map { $0.text.source() }.joined(separator: ", ") }.joined(separator: "\n"), place, in: view)
                    element.accessibilityCustomActions = actions(panel.content.pieces.flatMap(\.targets), in: view)
                    return [element]
                }
                return [element(block.document.source(in: block.plan.range), place, in: view)] + view.buttons(of: panel)
            default: return []
            }
        }
    }

    private static func element(_ label: String, _ place: CGRect, in view: UIView) -> Element {
        let element = Element(accessibilityContainer: view)
        element.accessibilityLabel = label
        element.accessibilityTraits = .staticText
        element.place = place; element.view = view
        return element
    }

    private static func actions(_ targets: [Piece.Target], in view: MarkitAnswerView) -> [UIAccessibilityCustomAction]? {
        guard !targets.isEmpty else { return nil }
        return targets.map { target in
            UIAccessibilityCustomAction(name: target.name) { [weak view] _ in view?.perform(target); return view != nil }
        }
    }
}
#endif
