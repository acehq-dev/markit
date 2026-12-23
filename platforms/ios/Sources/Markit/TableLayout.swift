#if canImport(UIKit)
import CoreText
import UIKit

/// A table's cells with their text styled, measured and laid out, without
/// views. Any thread may use it, one at a time.
struct TableLayout: @unchecked Sendable {
    struct Place { let range: NSRange; let row: Int; let column: Int; let header: Bool; let alignment: NSTextAlignment; let from: Int; let to: Int }
    struct Cell {
        let place: Place
        let text: TextLayout
        /// Width of the text when nothing makes it wrap.
        let natural: CGFloat
        /// Widest piece that cannot wrap. Measured when first needed.
        var widestPiece: CGFloat?
        /// Size of the text as it is laid out now.
        var laid = CGSize.zero
        var laidFor: CGFloat = -1
    }
    private(set) var cells: [Cell] = []
    /// Index of each cell's row, counting only rows that have cells.
    private(set) var rows: [Int] = []
    private(set) var columnWidths: [CGFloat] = []
    private(set) var rowHeights: [CGFloat] = []
    private var fittedFor: CGFloat = -1
    var size: CGSize { CGSize(width: columnWidths.reduce(0, +), height: rowHeights.reduce(0, +)) }

    /// Reads the table at `range`. Cells that end before `start` (UTF-16, from
    /// the start of the table) keep their text and layout; returns how many.
    mutating func read(_ document: MarkitDocument, range: NSRange, from start: Int, styler: MarkitStyler) -> Int {
        let places = Self.places(in: document, range: range)
        let kept = start == 0 ? 0 : min(places.count, cells.prefix { $0.place.to < start }.count)
        let texts = Self.styled(places, from: kept, of: document, styler: styler)
        let theme = styler.theme
        cells.removeSubrange(kept...)
        for (place, text) in zip(places[kept...], texts) {
            let text = theme.tableColumns == .fitted ? Self.breakingCode(text) : text
            let layout = TextLayout(wraps: true)
            layout.replace(from: 0, with: text)
            cells.append(Cell(place: place, text: layout, natural: Self.width(of: text, theme: theme)))
        }
        let index = Dictionary(uniqueKeysWithValues: Set(places.map(\.row)).sorted().enumerated().map { ($0.element, $0.offset) })
        rows = places.map { index[$0.row] ?? 0 }
        rowHeights = [CGFloat](repeating: 0, count: index.count)
        fittedFor = -1
        return kept
    }

    /// Lays the cells out for a row of `width`.
    mutating func fit(width: CGFloat, theme: MarkitTheme, traits: UITraitCollection?) {
        guard fittedFor != width else { return }
        fittedFor = width
        let pad = theme.tableCellInsets
        let sides = pad.left + pad.right
        var natural = [CGFloat](repeating: 0, count: (cells.map(\.place.column).max() ?? 0) + 1)
        for cell in cells { natural[cell.place.column] = max(natural[cell.place.column], cell.natural) }
        switch theme.tableColumns {
        case .natural:
            columnWidths = natural.map { max(24, $0) + sides }
        case .fitted:
            columnWidths = FittedColumns.columns(natural: natural.map { max(44, $0 + sides) }, available: width,
                                                 textSize: theme.tableFont.font(compatibleWith: traits).pointSize) {
                widestPieces(columns: natural.count).map { max(44, $0 + sides) }
            }
        }
        rowHeights = rowHeights.map { _ in 0 }
        for index in cells.indices {
            // Text narrower than its column stays as it is when the column changes.
            let room = max(1, min(cells[index].natural, columnWidths[cells[index].place.column] - sides))
            if cells[index].laidFor != room {
                cells[index].laid = CGSize(width: room, height: cells[index].text.size(width: room).height)
                cells[index].laidFor = room
            }
            rowHeights[rows[index]] = max(rowHeights[rows[index]], cells[index].laid.height + pad.top + pad.bottom)
        }
    }

    private mutating func widestPieces(columns: Int) -> [CGFloat] {
        var widest = [CGFloat](repeating: 0, count: columns)
        for index in cells.indices {
            let piece = cells[index].widestPiece ?? Self.widestPiece(of: cells[index].text.storage)
            cells[index].widestPiece = piece
            widest[cells[index].place.column] = max(widest[cells[index].place.column], piece)
        }
        return widest
    }

    // MARK: Reading

    private static func places(in document: MarkitDocument, range: NSRange) -> [Place] {
        let places: [Place] = document.spans.compactMap { span in
            guard span.type == .tableCell, span.start >= range.location, span.end <= NSMaxRange(range), span.end >= span.start else { return nil }
            return Place(range: span.range, row: span.row ?? 0, column: max(0, span.column ?? 0), header: span.header ?? false,
                         alignment: span.alignment == "right" ? .right : span.alignment == "center" ? .center : .natural,
                         from: span.start - range.location, to: span.end - range.location)
        }
        guard places.isEmpty else { return places }
        // Rows not yet parsed (or a table this build cannot read): show the text.
        return [Place(range: range, row: 0, column: 0, header: false, alignment: .natural, from: 0, to: range.length)]
    }

    /// Text of the cells from `first` on. Spans and cells are both in document
    /// order, so each span goes straight to its cells instead of every cell
    /// looking through every span.
    private static func styled(_ all: [Place], from first: Int, of document: MarkitDocument, styler: MarkitStyler) -> [NSAttributedString] {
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

    private static func aligned(_ text: NSAttributedString, _ alignment: NSTextAlignment) -> NSAttributedString {
        guard alignment != .natural else { return text }
        let output = NSMutableAttributedString(attributedString: text)
        output.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: output.length), options: []) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.alignment = alignment
            output.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return output
    }

    // MARK: Measuring

    private static func width(of text: NSAttributedString, theme: MarkitTheme) -> CGFloat {
        let limit = theme.tableColumns == .natural ? theme.tableMaxColumnWidth : CGFloat.greatestFiniteMagnitude
        return min(limit, ceil(text.boundingRect(with: CGSize(width: limit, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).width))
    }

    private static let codeBreaks = Set("/.-_:".utf16)
    private static let breakMark = "\u{200B}"

    /// Lets paths and names in inline code wrap after their separators. The
    /// marks that allow it are left out when the text is copied.
    static func breakingCode(_ text: NSAttributedString) -> NSAttributedString {
        let string = text.string as NSString
        var breaks: [Int] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil, range.length > 1 else { return }
            for index in range.location..<(NSMaxRange(range) - 1) where codeBreaks.contains(string.character(at: index)) {
                breaks.append(index)
            }
        }
        guard !breaks.isEmpty else { return text }
        let output = NSMutableAttributedString(attributedString: text)
        for index in breaks.reversed() {
            var attributes = text.attributes(at: index, effectiveRange: nil)
            attributes[.markitRaw] = ""
            output.insert(NSAttributedString(string: breakMark, attributes: attributes), at: index + 1)
        }
        return output
    }

    /// Width of the widest word, reading the text as one line.
    static func widestPiece(of text: NSAttributedString) -> CGFloat {
        let string = text.string as NSString
        let line = CTLineCreateWithAttributedString(text)
        var widest: CGFloat = 0, start = 0
        func close(_ end: Int) {
            guard end > start else { return }
            let piece = NSRange(location: start, length: end - start)
            var width = abs(CTLineGetOffsetForStringIndex(line, end, nil) - CTLineGetOffsetForStringIndex(line, start, nil))
            // Core Text knows no attachments (formulas).
            text.enumerateAttribute(.attachment, in: piece) { value, _, _ in
                if let attachment = value as? NSTextAttachment { width += attachment.bounds.width }
            }
            widest = max(widest, width)
        }
        for index in 0..<string.length {
            let unit = string.character(at: index)
            guard unit == 0x200B || Unicode.Scalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) == true else { continue }
            close(index)
            start = index + 1
        }
        close(string.length)
        return ceil(widest)
    }
}
#endif
