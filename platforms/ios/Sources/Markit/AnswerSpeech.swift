#if canImport(UIKit)
import UIKit

/// What VoiceOver reads of an answer: one element per text, code block and
/// table. Made when first asked for, and kept, so an answer that grows does not
/// take the reader's place away.
@MainActor final class AnswerSpeech {
    private final class Element: UIAccessibilityElement {
        var place = CGRect.zero
        weak var view: UIView?
        var block: LaidBlock?
        override var accessibilityFrame: CGRect {
            get { view.map { UIAccessibility.convertToScreenCoordinates(place, in: $0) } ?? .zero }
            set {}
        }
    }
    private var kept: [Element] = []

    func elements(of frame: MarkitFrame, in view: MarkitAnswerView) -> [Any] {
        var used = 0, result: [Any] = []
        for (at, block) in frame.blocks.enumerated() where block is LaidBlock.Text || block is LaidBlock.Panel {
            if used == kept.count { kept.append(Element(accessibilityContainer: view)) }
            let element = kept[used]
            used += 1
            element.view = view
            element.place = place(of: block, top: frame.tops[at], width: frame.look.width)
            if element.block !== block { element.block = block; describe(block, by: element, in: view) }
            if let panel = block as? LaidBlock.Panel { result += view.buttons(of: panel) as [Any] }
            result.append(element)
        }
        kept.removeSubrange(used...)
        return result
    }

    private func place(of block: LaidBlock, top: CGFloat, width: CGFloat) -> CGRect {
        guard let panel = block as? LaidBlock.Panel else {
            return CGRect(x: block.left, y: top, width: min(width, (block as? LaidBlock.Text)?.right ?? width), height: block.height)
        }
        // Without the bars that hold buttons.
        let header = panel.content.header?.height ?? 0, footer = panel.content.footer?.piece.height ?? 0
        return CGRect(x: block.left, y: top + header, width: panel.shownWidth, height: block.height - header - footer)
    }

    private func describe(_ block: LaidBlock, by element: Element, in view: MarkitAnswerView) {
        let range = block.plan.range
        element.accessibilityTraits = .staticText
        var targets: [Piece.Target] = []
        switch block {
        case let text as LaidBlock.Text:
            element.accessibilityLabel = block.document.source(in: range)
            if block.document.spans.contains(where: { $0.type == .heading && $0.start <= range.location && $0.end >= NSMaxRange(range) }) { element.accessibilityTraits = .header }
            targets = text.slices.flatMap(\.targets)
        case let panel as LaidBlock.Panel:
            if let table = panel.content.table {
                let rows = Dictionary(grouping: table.cells, by: \.place.row).sorted { $0.key < $1.key }
                element.accessibilityLabel = rows.map { $0.value.map { $0.text.source() }.joined(separator: ", ") }.joined(separator: "\n")
                targets = panel.content.pieces.flatMap(\.targets)
            } else { element.accessibilityLabel = block.document.source(in: range) }
        default: break
        }
        element.accessibilityCustomActions = targets.isEmpty ? nil : targets.map { target in
            UIAccessibilityCustomAction(name: target.name) { [weak view] _ in view?.perform(target); return view != nil }
        }
    }
}
#endif
