#if canImport(UIKit)
import UIKit

extension FrameBuilder {
    private var border: CGFloat { theme.borderWidth > 0 ? max(1 / look.scale, look.up(theme.borderWidth)) : 0 }
    private var bar: CGFloat { look.up(max(theme.codeHeaderHeight, ceil(caption.lineHeight) + 14)) }

    // MARK: Code

    func code(_ old: LaidBlock.Panel?, _ document: MarkitDocument, _ plan: InlineBlockPlan, left: CGFloat, width: CGFloat, _ wishes: Wishes) -> LaidBlock {
        let before = old.flatMap { $0.content.table == nil ? $0 : nil }
        let change = Self.change(before, document, plan)
        let text = document.text as NSString
        var starts = before?.content.lineStarts ?? []
        if let change { InlineCodeBlockView.findLines(&starts, from: change, in: plan.range, text: text) }
        if starts.isEmpty { starts = [0] }
        let folds = look.codeCollapse.map { starts.count > $0.collapseAbove } ?? false
        let open = wishes.expanded.contains(Fold(plan))
        let shown = folds && !open ? min(starts.count, max(1, look.codeCollapse?.visibleLines ?? 1)) : starts.count

        var content = LaidBlock.Panel.Content()
        content.pieces = pieces(before, document, plan, text, starts: starts, shown: shown, change: change)
        content.side = look.up(theme.codeInsets.left)
        content.top = bar + border + look.up(theme.codeInsets.top)
        content.width = look.up((content.pieces.map(\.drawing.width).max() ?? 0) + content.side + theme.codeInsets.right)
        content.lineStarts = starts
        content.folded = folds ? !open : nil
        let sameWidth = before?.width == width
        let name = Self.title(document, plan)
        content.header = sameWidth && before.map { Self.title($0.document, $0.plan) } == name ? before?.content.header : header(name, width: width)
        content.copy = copy
        if folds {
            let same = sameWidth && before?.content.folded == content.folded && before?.content.lineStarts.count == starts.count
            content.footer = same ? before?.content.footer : footer(open ? "Collapse" : "Show all \(starts.count) lines", width: width)
        }
        // The space between lines is not wanted after the last.
        let lines = look.up(CGFloat(shown) * (codeLine + theme.codeLineSpacing) - theme.codeLineSpacing)
        let bottom = content.top + max(0, lines) + look.up(theme.codeInsets.bottom)
        let height = bottom + (content.footer?.piece.height ?? 0)
        if let before, change == nil, sameWidth, before.plan == plan, before.height == height, before.content.folded == content.folded { return before }
        return LaidBlock.Panel(document: document, plan: plan, left: left, width: width, height: height, content: content)
    }

    /// Pieces before the change stay, as long as they are whole.
    private func pieces(_ before: LaidBlock.Panel?, _ document: MarkitDocument, _ plan: InlineBlockPlan, _ text: NSString, starts: [Int], shown: Int, change: Int?) -> [Piece] {
        var result: [Piece] = [], line = 0
        for piece in before?.content.pieces ?? [] {
            let whole = line + piece.count <= shown && (piece.count == Self.lines || change == nil && line + piece.count == starts.count)
            if !whole || change.map({ piece.end >= $0 }) ?? false { break }
            result.append(piece); line += piece.count
        }
        guard line < shown else { return result }
        let start = plan.range.location
        let rest = NSRange(location: start + starts[line], length: plan.range.length - starts[line])
        let touching = document.spans.filter { ($0.type == .syntax || $0.type == .diff) && $0.touches(rest) }
        let marks = touching.filter { $0.type == .syntax }, changes = touching.filter { $0.type == .diff }
        let pitch = codeLine + theme.codeLineSpacing
        var y = CGFloat(line) * pitch
        var next = 0
        while line < shown {
            let count = min(Self.lines, shown - line)
            let first = start + starts[line], last = line + count < starts.count ? start + starts[line + count] - 1 : start + plan.range.length
            let range = NSRange(location: first, length: max(0, last - first))
            while next < marks.count, marks[next].end <= first { next += 1 }
            var end = next
            while end < marks.count, marks[end].start < last { end += 1 }
            var sketch = Sketch()
            let top = look.down(y), height = CGFloat(count) * pitch
            for span in changes where span.touches(range) {
                guard let color = styler.diffColor(span) else { continue }
                // Neighbouring lines meet, so a changed run is one band.
                let from = lineIndex(of: max(span.start, first) - start, starts) - line, to = lineIndex(of: min(span.end, last) - start - 1, starts) - line
                let under = line + to + 1 == shown ? theme.codeLineSpacing : 0
                sketch.band(from: y - top + CGFloat(from) * pitch, to: y - top + CGFloat(to + 1) * pitch - under, color)
            }
            _ = draw(styler.code(text, range: range, marks: marks[next..<end], height: codeLine), width: nil, shift: y - top, into: &sketch)
            result.append(Piece(sketch.finish(), top: top, height: look.up(y + height) - top, count: count, start: first - start, end: last - start))
            line += count; y += height
        }
        return result
    }

    private func lineIndex(of offset: Int, _ starts: [Int]) -> Int {
        var low = 0, high = starts.count
        while low < high { let middle = (low + high) / 2; if starts[middle] <= offset { low = middle + 1 } else { high = middle } }
        return max(0, low - 1)
    }

    private static func title(_ document: MarkitDocument, _ plan: InlineBlockPlan) -> String {
        let start = plan.range.location
        var language = ""
        for span in document.spans where span.start == start {
            if span.type == .codeMetadata, let file = span.file, !file.isEmpty { return file }
            if span.type == .codeBlock { language = span.language ?? "" }
        }
        return language.isEmpty ? "text" : language
    }

    private func header(_ title: String, width: CGFloat) -> Piece {
        var sketch = Sketch()
        sketch.band(from: 0, to: bar, theme.codeHeaderBackground)
        if border > 0 { sketch.band(from: bar, to: bar + border, theme.codeBorder) }
        // The start of a long path says less than its end.
        let label = label(title, width: width - theme.codeInsets.left - theme.codeInsets.right - Self.copyWidth, cut: .byTruncatingHead)
        sketch.add(label.drawing, at: CGPoint(x: theme.codeInsets.left, y: look.down((bar - label.size.height) / 2)))
        return Piece(sketch.finish(), top: 0, height: bar + border)
    }

    private func footer(_ title: String, width: CGFloat) -> (Piece, String) {
        var sketch = Sketch()
        if border > 0 { sketch.band(from: 0, to: border, theme.codeBorder) }
        let label = label(title, width: width - theme.codeInsets.left - theme.codeInsets.right, cut: .byTruncatingTail)
        sketch.add(label.drawing, at: CGPoint(x: theme.codeInsets.left, y: border + look.down((bar - label.size.height) / 2)))
        return (Piece(sketch.finish(), top: 0, height: border + bar), title)
    }

    /// Room at the end of a code block's header.
    static let copyWidth: CGFloat = 64

    // MARK: Tables

    func table(_ old: LaidBlock.Panel?, _ document: MarkitDocument, _ plan: InlineBlockPlan, left: CGFloat, width: CGFloat) -> LaidBlock {
        let before = old.flatMap { $0.content.table != nil ? $0 : nil }
        let change = Self.change(before, document, plan)
        if let before, change == nil, before.width == width {
            if before.plan == plan { return before }
            return LaidBlock.Panel(document: document, plan: plan, left: left, width: width, height: before.height, content: before.content)
        }
        let cells = cells(before?.content.table, document, plan, change: change ?? 0)
        let widths = columns(cells, width: width)
        let lefts = widths.reduce(into: [CGFloat(0)]) { $0.append($0[$0.count - 1] + $1) }
        let pad = theme.tableCellInsets, sides = pad.left + pad.right, total = lefts[widths.count]
        var content = LaidBlock.Panel.Content(), spots: [TableText.Spot] = []
        var at = 0, y: CGFloat = 0
        // The last piece has no line under it, so it is drawn again once rows follow.
        if let before, before.content.table?.widths == widths {
            content.pieces = Array(before.content.pieces.dropLast().prefix { $0.end < change ?? .max })
            if let last = content.pieces.last {
                at = cells.firstIndex { $0.place.from >= last.end } ?? cells.count
                y = last.top + last.height
                spots = Array((before.content.table?.spots ?? []).prefix(at))
            }
        }
        while at < cells.count {
            let from = at, top = y
            var sketch = Sketch(), targets: [Piece.Target] = [], rows = 0
            while at < cells.count, rows < Self.rows {
                let first = at, row = cells[at].place.row
                while at < cells.count, cells[at].place.row == row { at += 1 }
                var height: CGFloat = 0
                var texts: [(origin: CGPoint, drawing: Drawing)] = []
                for index in first..<at {
                    let cell = cells[index], column = cell.place.column
                    let room = max(1, min(cell.natural, widths[column] - sides))
                    let laid: (room: CGFloat, drawing: Drawing, height: CGFloat, targets: [Piece.Target])
                    if let kept = cell.laid, kept.room == room { laid = kept } else {
                        var sketch = Sketch()
                        let made = draw(cell.text, width: room, into: &sketch)
                        laid = (room, sketch.finish(), made.size.height, made.targets)
                        cell.laid = laid
                    }
                    let spare = widths[column] - sides - room
                    let shift = cell.place.alignment == .right ? spare : cell.place.alignment == .center ? spare / 2 : 0
                    let origin = CGPoint(x: lefts[column] + pad.left + look.down(shift), y: y - top + pad.top)
                    texts.append((origin, laid.drawing))
                    targets += laid.targets.map { Piece.Target(action: $0.action, places: $0.places.map { $0.offsetBy(dx: origin.x, dy: origin.y) }, name: $0.name) }
                    spots.append(.init(cell: index, frame: CGRect(x: origin.x, y: y + pad.top, width: room, height: laid.height)))
                    height = max(height, laid.height)
                }
                height = look.up(height + pad.top + pad.bottom) + (at < cells.count ? border : 0)
                if cells[first].place.header { sketch.fill(CGRect(x: 0, y: y - top, width: total, height: height), theme.tableHeaderBackground) }
                if at < cells.count, border > 0 { sketch.fill(CGRect(x: 0, y: y - top + height - border, width: total, height: border), theme.tableBorder) }
                for text in texts { sketch.add(text.drawing, at: text.origin) }
                y += height; rows += 1
            }
            content.pieces.append(Piece(sketch.finish(), top: top, height: y - top, count: rows, start: cells[from].place.from, end: cells[at - 1].place.to, targets: targets))
        }
        content.width = total
        content.table = TableText(cells: cells, widths: widths, spots: spots)
        return LaidBlock.Panel(document: document, plan: plan, left: left, width: width, height: y, content: content)
    }

    /// Cells that end before the change keep their text and layout.
    private func cells(_ before: TableText?, _ document: MarkitDocument, _ plan: InlineBlockPlan, change: Int) -> [TableText.Cell] {
        let places = TableLayout.places(in: document, range: plan.range)
        let kept = (before?.cells ?? []).prefix(places.count).prefix { $0.place.to < change }
        let texts = TableLayout.styled(places, from: kept.count, of: document, styler: styler)
        return kept + zip(places[kept.count...], texts).map { place, text in
            let text = theme.tableColumns == .fitted ? TableLayout.breakingCode(text) : text
            return TableText.Cell(place: place, text: text, natural: TableLayout.width(of: text, theme: theme))
        }
    }

    private func columns(_ cells: [TableText.Cell], width: CGFloat) -> [CGFloat] {
        let count = (cells.map(\.place.column).max() ?? 0) + 1, sides = theme.tableCellInsets.left + theme.tableCellInsets.right
        func widest(_ value: (TableText.Cell) -> CGFloat) -> [CGFloat] {
            cells.reduce(into: [CGFloat](repeating: 0, count: count)) { $0[$1.place.column] = max($0[$1.place.column], value($1)) }
        }
        let natural = widest(\.natural)
        guard theme.tableColumns == .fitted else { return natural.map { max(24, $0) + sides } }
        return FittedColumns.columns(natural: natural.map { max(44, $0 + sides) }, available: width, textSize: styler.table.pointSize) {
            widest(\.widest).map { max(44, $0 + sides) }
        }
    }
}
#endif
