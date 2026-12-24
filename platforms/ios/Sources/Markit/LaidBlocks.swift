#if canImport(UIKit)
import UIKit

/// What one view draws: some lines of a text, or some rows of a table. It
/// never changes. `top` counts from the top of the block's text.
final class Piece: @unchecked Sendable {
    let drawing: Drawing
    let top: CGFloat
    let height: CGFloat
    /// How many lines or rows.
    let count: Int
    /// The UTF-16 range it shows, from the start of the block.
    let start: Int
    let end: Int
    let targets: [Target]

    init(_ drawing: Drawing, top: CGFloat, height: CGFloat, count: Int = 0, start: Int = 0, end: Int = 0, targets: [Target] = []) {
        self.drawing = drawing; self.top = top; self.height = height; self.count = count
        self.start = start; self.end = end; self.targets = targets
    }

    /// Something to tap. Its places count from the top left of the piece.
    struct Target {
        enum Action: Equatable { case link(URL), reference(MarkitReference), task(MarkitTask) }
        let action: Action
        let places: [CGRect]
        let name: String
    }
}

/// One block, styled and laid out. Nothing a view reads changes once made. An
/// update hands back the very same block when it looks the same, and the same
/// pieces inside a block that grew, so views tell what to redraw by identity.
class LaidBlock: @unchecked Sendable {
    let document: MarkitDocument
    let plan: InlineBlockPlan
    let left: CGFloat
    let height: CGFloat

    init(document: MarkitDocument, plan: InlineBlockPlan, left: CGFloat, height: CGFloat) {
        self.document = document; self.plan = plan; self.left = left; self.height = height
    }

    final class Text: LaidBlock, @unchecked Sendable {
        let slices: [Piece]
        /// Right edge of the widest line.
        let right: CGFloat
        /// The layout behind the slices, kept while more text may come. Only
        /// whoever builds the next frame touches it, and it moves on to that frame.
        var live: TextLayout?

        init(document: MarkitDocument, plan: InlineBlockPlan, height: CGFloat, slices: [Piece], right: CGFloat, live: TextLayout?) {
            self.slices = slices; self.right = right; self.live = live
            super.init(document: document, plan: plan, left: 0, height: height)
        }
    }

    final class Rule: LaidBlock, @unchecked Sendable {
        let line: Piece
        init(document: MarkitDocument, plan: InlineBlockPlan, line: Piece) {
            self.line = line
            super.init(document: document, plan: plan, left: 0, height: line.height)
        }
    }

    /// Room for something the host draws.
    final class Slot: LaidBlock, @unchecked Sendable {}

    /// A code block or table: pieces stacked in a frame, under an optional header.
    final class Panel: LaidBlock, @unchecked Sendable {
        struct Content {
            var pieces: [Piece] = []
            /// Where the pieces are in the panel.
            var top: CGFloat = 0, side: CGFloat = 0
            var width: CGFloat = 0
            var header: Piece?
            var copy: (before: Label, after: Label)?
            /// Folds or unfolds a long block.
            var footer: (piece: Piece, name: String)?
            var lineStarts: [Int] = []
            var folded: Bool?
            var table: TableText?
        }
        let content: Content
        let width: CGFloat
        /// As wide as its frame is drawn: a narrow table does not fill the row.
        var shownWidth: CGFloat { content.table == nil ? width : min(width, content.width) }

        init(document: MarkitDocument, plan: InlineBlockPlan, left: CGFloat, width: CGFloat, height: CGFloat, content: Content) {
            self.content = content; self.width = width
            super.init(document: document, plan: plan, left: left, height: height)
        }
    }
}

/// A table's cells, kept from one update to the next so only new ones are styled and measured.
final class TableText: @unchecked Sendable {
    final class Cell {
        let place: TableLayout.Place
        let text: NSAttributedString
        /// Width of the text when nothing makes it wrap.
        let natural: CGFloat
        lazy var widest = TableLayout.widestPiece(of: text)
        /// The text as last laid out. A cell belongs to one answer, whose updates happen one at a time.
        var laid: (room: CGFloat, drawing: Drawing, height: CGFloat, targets: [Piece.Target])?
        init(place: TableLayout.Place, text: NSAttributedString, natural: CGFloat) { self.place = place; self.text = text; self.natural = natural }
    }
    /// A cell's text on the page, from the top left of the table.
    struct Spot { let cell: Int; let frame: CGRect }
    let cells: [Cell]
    let widths: [CGFloat]
    let spots: [Spot]
    init(cells: [Cell], widths: [CGFloat], spots: [Spot]) { self.cells = cells; self.widths = widths; self.spots = spots }
}

/// Room for an image (`name` is its URL and `source` its alt text) or a closed diagram fence (`name` is its language).
public struct MarkitSlot: Sendable, Equatable {
    public let key: String
    public let kind: String
    public let name: String
    public let source: String
    /// Points from the top left of the answer. One with no height has no room yet.
    public let frame: CGRect
}

/// An answer laid out for one look. It never changes, so any thread may hold it.
public final class MarkitFrame: @unchecked Sendable {
    /// Something with a place of its own on the page: a slice of text, or a whole block of another kind.
    struct Item { let block: LaidBlock; let piece: Piece?; let top: CGFloat; let height: CGFloat }

    public let look: MarkitLook
    let documents: [MarkitDocument]
    let blocks: [LaidBlock]
    let tops: [CGFloat]
    let items: [Item]
    public let height: CGFloat
    /// How much of the width the text needs, for a view that hugs it. Code, tables and rules take all of it.
    public let contentWidth: CGFloat
    /// Images and diagrams the host may draw.
    public let slots: [MarkitSlot]

    init(look: MarkitLook, documents: [MarkitDocument], blocks: [LaidBlock]) {
        self.look = look; self.documents = documents; self.blocks = blocks
        var tops: [CGFloat] = [], items: [Item] = [], slots: [MarkitSlot] = []
        tops.reserveCapacity(blocks.count); items.reserveCapacity(blocks.count + 8)
        var y: CGFloat = 0, placed = false, widest: CGFloat = 0
        let gap = look.up(look.theme.blockSpacing), small = look.up(look.theme.paragraphSpacing)
        for block in blocks {
            if block.height > 0, placed { y += block.plan.continuation ? small : gap }
            tops.append(y)
            switch block {
            case let text as LaidBlock.Text:
                for slice in text.slices { items.append(Item(block: text, piece: slice, top: y + slice.top, height: slice.height)) }
                widest = max(widest, text.right)
            case let rule as LaidBlock.Rule:
                items.append(Item(block: rule, piece: rule.line, top: y, height: rule.height))
                widest = look.width
            case is LaidBlock.Panel:
                items.append(Item(block: block, piece: nil, top: y, height: block.height))
                widest = look.width
            default:
                widest = look.width
            }
            if let slot = Self.slot(of: block, top: y, width: look.width) { slots.append(slot) }
            if block.height > 0 { y += block.height; placed = true }
        }
        self.tops = tops; self.items = items; self.slots = slots
        height = y
        contentWidth = min(look.width, look.up(widest))
    }

    private static func slot(of block: LaidBlock, top: CGFloat, width: CGFloat) -> MarkitSlot? {
        let plan = block.plan
        guard let key = slotKey(plan) else { return nil }
        let frame = CGRect(x: block.left, y: top, width: width - block.left, height: block is LaidBlock.Slot ? block.height : 0)
        switch plan.kind {
        case .image(let url): return MarkitSlot(key: key, kind: "image", name: url, source: block.document.source(in: plan.range), frame: frame)
        case .diagram(let language, let source): return MarkitSlot(key: key, kind: "diagram", name: language, source: source, frame: frame)
        default: return nil
        }
    }

    static func slotKey(_ plan: InlineBlockPlan) -> String? {
        switch plan.kind {
        case .image(let url): return "\(plan.document):\(plan.range.location):\(url)"
        case .diagram(let language, let source): return "\(plan.document):\(plan.range.location):\(language):\(source.utf8.count):\(source.hashValue)"
        default: return nil
        }
    }
}
#endif
