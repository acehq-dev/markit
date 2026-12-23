#if canImport(UIKit)
import UIKit

/// A table as a grid of labels that scrolls sideways when wider than the row.
/// Columns size to their content up to the theme's maximum, then wrap.
final class InlineTableBlockView: InlineBlockView {
    struct Cell { let range: NSRange; let row: Int; let column: Int; let header: Bool; let alignment: NSTextAlignment; let from: Int; let to: Int }
    private let scroller = UIScrollView()
    private let grid = UIView()
    private var labels: [UILabel] = []
    private var cells: [Cell] = []
    /// Size of each cell's text at its natural width. No column is ever narrower
    /// than its widest cell, so this is also its size in the grid.
    private var sizes: [CGSize] = []
    private var rules: [UIView] = []
    private var headerBackgrounds: [UIView] = []
    private var columnWidths: [CGFloat] = []
    private var rowHeights: [CGFloat] = []
    private var gridSize = CGSize.zero

    /// A table's cells with their text styled and measured, for one look.
    struct Prepared: @unchecked Sendable { let cells: [Cell]; let texts: [NSAttributedString]; let sizes: [CGSize] }
    private var prepared: Prepared?

    init(host: any InlineBlockHost, document: MarkitDocument, plan: InlineBlockPlan, prepared: Prepared?) {
        self.prepared = prepared
        super.init(host: host, document: document, plan: plan)
        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.scrollsToTop = false
        grid.layer.borderWidth = 1
        grid.clipsToBounds = true
        scroller.addSubview(grid)
        addSubview(scroller)
        accessibilityIdentifier = "markit-table"
        contentDidChange(from: 0)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitInlineView") }

    override func contentDidChange(from start: Int) {
        let range = plan.range
        // Cells that end before the change keep their text and size.
        let theme = self.theme
        let kept = start == 0 ? 0 : cells.prefix { $0.to < start }.count
        let texts: [NSAttributedString]
        if let prepared {
            self.prepared = nil
            (cells, texts, sizes) = (prepared.cells, prepared.texts, prepared.sizes)
        } else {
            cells = Self.cells(of: document, in: range)
            texts = Self.styledCells(cells, from: min(kept, cells.count), of: document, styler: styler)
            sizes.removeSubrange(min(kept, cells.count, sizes.count)...)
            sizes += texts.map { Self.size(of: $0, theme: theme) }
        }
        let rowIndex = Dictionary(uniqueKeysWithValues: Set(cells.map(\.row)).sorted().enumerated().map { ($0.element, $0.offset) })
        let columnCount = (cells.map(\.column).max() ?? 0) + 1
        let pad = theme.tableCellInsets
        var widths = [CGFloat](repeating: 0, count: columnCount)
        for (cell, size) in zip(cells, sizes) { widths[cell.column] = max(widths[cell.column], size.width) }
        columnWidths = widths.map { max(24, $0) + pad.left + pad.right }
        var heights = [CGFloat](repeating: 0, count: rowIndex.count)
        for (cell, size) in zip(cells, sizes) {
            let row = rowIndex[cell.row] ?? 0
            heights[row] = max(heights[row], size.height + pad.top + pad.bottom)
        }
        rowHeights = heights
        gridSize = CGSize(width: columnWidths.reduce(0, +), height: rowHeights.reduce(0, +))

        while labels.count < cells.count {
            let label = UILabel()
            label.numberOfLines = 0
            grid.addSubview(label)
            labels.append(label)
        }
        let first = cells.count - texts.count
        for (index, label) in labels.enumerated() where index >= first {
            label.isHidden = index >= cells.count
            guard index < cells.count else { continue }
            label.attributedText = texts[index - first]
            label.accessibilityTraits = cells[index].header ? .header : .staticText
        }
        cellRows = cells.map { rowIndex[$0.row] ?? 0 }
        headerRows = Set(cells.filter(\.header).map { rowIndex[$0.row] ?? 0 })
        grid.backgroundColor = theme.codeBlockBackground
        grid.layer.cornerRadius = theme.codeCornerRadius
        grid.layer.borderColor = theme.tableBorder.resolvedColor(with: traitCollection).cgColor
        super.contentDidChange(from: start)
    }

    /// The cells of `plan` as a new view first shows them. Runs on any thread.
    nonisolated static func prepare(_ document: MarkitDocument, plan: InlineBlockPlan, styler: MarkitStyler) -> Prepared {
        let cells = cells(of: document, in: plan.range)
        let texts = styledCells(cells, from: 0, of: document, styler: styler)
        return Prepared(cells: cells, texts: texts, sizes: texts.map { size(of: $0, theme: styler.theme) })
    }

    private nonisolated static func cells(of document: MarkitDocument, in range: NSRange) -> [Cell] {
        let cells: [Cell] = document.spans.compactMap { span in
            guard span.type == .tableCell, span.start >= range.location, span.end <= NSMaxRange(range), span.end >= span.start else { return nil }
            return Cell(range: span.range, row: span.row ?? 0, column: max(0, span.column ?? 0), header: span.header ?? false,
                        alignment: span.alignment == "right" ? .right : span.alignment == "center" ? .center : .natural,
                        from: span.start - range.location, to: span.end - range.location)
        }
        guard cells.isEmpty else { return cells }
        // Rows not yet parsed (or a table this build cannot read): show the text.
        return [Cell(range: range, row: 0, column: 0, header: false, alignment: .natural, from: 0, to: range.length)]
    }

    private nonisolated static func size(of text: NSAttributedString, theme: MarkitTheme) -> CGSize {
        let natural = text.boundingRect(with: CGSize(width: theme.tableMaxColumnWidth, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        return CGSize(width: min(theme.tableMaxColumnWidth, ceil(natural.width)), height: ceil(natural.height))
    }

    /// Text of the cells from `first` on. Spans and cells are both in document
    /// order, so each span goes straight to its cells instead of every cell
    /// looking through every span.
    private nonisolated static func styledCells(_ all: [Cell], from first: Int, of document: MarkitDocument,
                                                styler: MarkitStyler) -> [NSAttributedString] {
        let cells = all[first...]
        guard let head = cells.first, let tail = cells.last else { return [] }
        var spans = [[MarkitSpan]](repeating: [], count: cells.count)
        let changed = NSRange(location: head.range.location, length: max(0, NSMaxRange(tail.range) - head.range.location))
        for span in document.spans where span.touches(changed) {
            var low = cells.startIndex, high = cells.endIndex
            while low < high {
                let middle = (low + high) / 2
                if NSMaxRange(cells[middle].range) <= span.start { low = middle + 1 } else { high = middle }
            }
            while low < cells.endIndex, cells[low].range.location < span.end {
                if span.touches(cells[low].range) { spans[low - first].append(span) }
                low += 1
            }
        }
        return zip(cells, spans).map { cell, spans in
            aligned(styler.attributed(document, range: cell.range, spans: spans), cell.alignment)
        }
    }

    private var cellRows: [Int] = []
    private var headerRows: Set<Int> = []

    override func measure(width: CGFloat) -> CGFloat { gridSize.height }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroller.frame = bounds
        scroller.contentSize = CGSize(width: max(bounds.width, gridSize.width), height: gridSize.height)
        scroller.alwaysBounceHorizontal = gridSize.width > bounds.width
        grid.frame = CGRect(origin: .zero, size: gridSize)
        let pad = theme.tableCellInsets
        var rowTops: [CGFloat] = [], y: CGFloat = 0
        for height in rowHeights { rowTops.append(y); y += height }
        var columnLefts: [CGFloat] = [], x: CGFloat = 0
        for width in columnWidths { columnLefts.append(x); x += width }
        for (index, cell) in cells.enumerated() where index < labels.count {
            let row = cellRows[index]
            labels[index].frame = CGRect(x: columnLefts[cell.column] + pad.left, y: rowTops[row] + pad.top,
                                         width: columnWidths[cell.column] - pad.left - pad.right,
                                         height: rowHeights[row] - pad.top - pad.bottom)
        }
        layoutDecorations(rowTops: rowTops)
    }

    private func layoutDecorations(rowTops: [CGFloat]) {
        let theme = self.theme
        let headers = headerRows.sorted()
        while headerBackgrounds.count < headers.count {
            let view = UIView()
            grid.insertSubview(view, at: 0)
            headerBackgrounds.append(view)
        }
        for (index, view) in headerBackgrounds.enumerated() {
            view.isHidden = index >= headers.count
            guard index < headers.count else { continue }
            let row = headers[index]
            view.backgroundColor = theme.tableHeaderBackground
            view.frame = CGRect(x: 0, y: rowTops[row], width: gridSize.width, height: rowHeights[row])
        }
        let lines = max(0, rowHeights.count - 1)
        while rules.count < lines {
            let view = UIView()
            grid.addSubview(view)
            rules.append(view)
        }
        for (index, view) in rules.enumerated() {
            view.isHidden = index >= lines
            guard index < lines else { continue }
            view.backgroundColor = theme.tableBorder
            view.frame = CGRect(x: 0, y: rowTops[index + 1], width: gridSize.width, height: 1)
        }
    }

    private nonisolated static func aligned(_ text: NSAttributedString, _ alignment: NSTextAlignment) -> NSAttributedString {
        guard alignment != .natural else { return text }
        let output = NSMutableAttributedString(attributedString: text)
        output.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: output.length), options: []) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.alignment = alignment
            output.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return output
    }
}
#endif
