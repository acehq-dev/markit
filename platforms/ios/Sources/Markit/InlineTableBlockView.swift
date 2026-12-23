#if canImport(UIKit)
import UIKit

/// A table as a grid of texts that scrolls sideways when wider than the row.
final class InlineTableBlockView: InlineBlockView {
    private let scroller = UIScrollView()
    private let grid = UIView()
    private var table: TableLayout
    /// The text is in place, styled and laid out, and only needs its views.
    private var ready: Bool
    private var texts: [InlineTextStack] = []
    private var rules: [UIView] = []
    private var headerBackgrounds: [UIView] = []
    private let links = TextLinks()

    init(host: any InlineBlockHost, document: MarkitDocument, plan: InlineBlockPlan, prepared: TableLayout?) {
        table = prepared ?? TableLayout()
        ready = prepared != nil
        super.init(host: host, document: document, plan: plan)
        links.host = host
        scroller.showsVerticalScrollIndicator = false
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.scrollsToTop = false
        grid.layer.borderWidth = 1
        grid.layer.cornerCurve = .continuous
        grid.clipsToBounds = true
        scroller.addSubview(grid)
        addSubview(scroller)
        accessibilityIdentifier = "markit-table"
        contentDidChange(from: 0)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitInlineView") }

    /// The table as a new view first shows it at `width`. Runs on any thread.
    nonisolated static func prepare(_ document: MarkitDocument, plan: InlineBlockPlan, styler: MarkitStyler, width: CGFloat) -> TableLayout {
        var table = TableLayout()
        _ = table.read(document, range: plan.range, from: 0, styler: styler)
        table.fit(width: width, theme: styler.theme, traits: styler.traits)
        return table
    }

    override func contentDidChange(from start: Int) {
        let theme = self.theme
        let kept = ready ? 0 : table.read(document, range: plan.range, from: start, styler: styler)
        ready = false
        for text in texts[min(kept, texts.count)...] { text.view.removeFromSuperview() }
        texts.removeSubrange(min(kept, texts.count)...)
        for cell in table.cells[kept...] {
            let text = InlineTextStack(cell.text)
            grid.addSubview(text.view)
            texts.append(text)
        }
        let selectable = host?.isTextSelectable ?? true
        for (index, text) in texts.enumerated() where index >= kept || start == 0 {
            links.serve(text, selectable: selectable, theme: theme)
            text.view.speak(as: table.cells[index].place.header ? [.header, .staticText] : .staticText)
        }
        // A scrolling table that fits its columns to the row may pass its edges.
        scroller.clipsToBounds = theme.tableColumns == .natural
        grid.backgroundColor = theme.codeBlockBackground
        grid.layer.cornerRadius = theme.codeCornerRadius
        grid.layer.borderColor = theme.tableBorder.resolvedColor(with: traitCollection).cgColor
        super.contentDidChange(from: start)
    }

    override func measure(width: CGFloat) -> CGFloat {
        table.fit(width: width, theme: theme, traits: styler.traits)
        return table.size.height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        table.fit(width: bounds.width, theme: theme, traits: styler.traits)
        let size = table.size
        scroller.frame = bounds
        scroller.contentSize = CGSize(width: max(bounds.width, size.width), height: size.height)
        scroller.alwaysBounceHorizontal = size.width > bounds.width
        grid.frame = CGRect(origin: .zero, size: size)
        let pad = theme.tableCellInsets
        let tops = Self.offsets(table.rowHeights), lefts = Self.offsets(table.columnWidths)
        for (index, cell) in table.cells.enumerated() {
            let column = cell.place.column
            let spare = table.columnWidths[column] - pad.left - pad.right - cell.laid.width
            let shift = cell.place.alignment == .right ? spare : cell.place.alignment == .center ? (spare / 2).rounded(.down) : 0
            texts[index].view.frame = CGRect(origin: CGPoint(x: lefts[column] + pad.left + max(0, shift), y: tops[table.rows[index]] + pad.top),
                                             size: cell.laid)
        }
        layoutDecorations(rowTops: tops)
    }

    private static func offsets(_ sizes: [CGFloat]) -> [CGFloat] {
        var at: CGFloat = 0
        return sizes.map { size in defer { at += size }; return at }
    }

    private func layoutDecorations(rowTops: [CGFloat]) {
        let theme = self.theme, width = table.size.width
        let headers = Set(zip(table.cells, table.rows).filter { $0.0.place.header }.map(\.1)).sorted()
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
            view.frame = CGRect(x: 0, y: rowTops[row], width: width, height: table.rowHeights[row])
        }
        let lines = max(0, rowTops.count - 1)
        while rules.count < lines {
            let view = UIView()
            grid.addSubview(view)
            rules.append(view)
        }
        for (index, view) in rules.enumerated() {
            view.isHidden = index >= lines
            guard index < lines else { continue }
            view.backgroundColor = theme.tableBorder
            view.frame = CGRect(x: 0, y: rowTops[index + 1] - 1, width: width, height: 1)
        }
    }
}
#endif
