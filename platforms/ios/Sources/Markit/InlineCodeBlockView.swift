#if canImport(UIKit)
import UIKit

/// A fenced code block: a header with its file or language and Copy, then
/// unwrapped code that scrolls sideways, diff lines tinted across the block,
/// and an optional "Show all" control for long blocks.
final class InlineCodeBlockView: InlineBlockView {
    private let header = UIView()
    private let title = UILabel()
    private let copyButton = UIButton(type: .system)
    private let divider = UIView()
    private let scroller = UIScrollView()
    private let code: InlineTextStack
    private let footerDivider = UIView()
    /// Made when the block first grows long enough to fold.
    private var toggle: UIButton?
    private var bands: [UIView] = []
    private var diffLines: [(range: NSRange, color: UIColor)] = []
    private var textSize = CGSize.zero
    /// Where each line starts, from the start of the block.
    private var lineStarts: [Int] = []
    private var lineCount: Int { lineStarts.count }
    /// How much of the block the text view holds.
    private var shownLength = 0
    private var collapsible = false
    private var expanded = false
    private var copiedReset: Task<Void, Never>?

    /// The code is in place, styled and laid out, and only needs its view.
    private var ready: Bool

    init(host: any InlineBlockHost, document: MarkitDocument, plan: InlineBlockPlan, prepared: TextLayout?) {
        code = InlineTextStack(prepared ?? TextLayout(wraps: false))
        ready = prepared != nil
        super.init(host: host, document: document, plan: plan)
        clipsToBounds = true
        layer.borderWidth = 1
        title.lineBreakMode = .byTruncatingHead
        title.adjustsFontForContentSizeCategory = false
        copyButton.setTitle("Copy", for: .normal)
        copyButton.accessibilityLabel = "Copy code"
        copyButton.addTarget(self, action: #selector(copyCode), for: .touchUpInside)
        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.scrollsToTop = false
        scroller.addSubview(code.view)
        header.addSubview(title)
        header.addSubview(copyButton)
        for view in [header, divider, scroller, footerDivider] { addSubview(view) }
        contentDidChange(from: 0)
    }
    required init?(coder: NSCoder) { fatalError("Created by MarkitInlineView") }

    override func discard() { copiedReset?.cancel() }

    /// A fence shows its language before it has any code to compare.
    override func update(document: MarkitDocument, plan: InlineBlockPlan) {
        super.update(document: document, plan: plan)
        styleTitle()
    }

    override func contentDidChange(from start: Int) {
        let text = document.text as NSString
        let range = NSIntersectionRange(plan.range, NSRange(location: 0, length: text.length))
        Self.findLines(&lineStarts, from: start, in: range, text: text)
        let rule = host?.codeCollapse
        collapsible = Self.folds(lineStarts, by: rule)
        showCode(from: start, in: Self.shown(range, lines: lineStarts, by: expanded ? nil : rule))

        code.view.allowsSelection = host?.isTextSelectable ?? true
        if start == 0 { styleFrame() }
        styleToggle()
        super.contentDidChange(from: start)
    }

    private nonisolated static func folds(_ lines: [Int], by rule: MarkitCodeCollapse?) -> Bool {
        rule.map { lines.count > $0.collapseAbove } ?? false
    }

    /// The part of `range` that a block folded by `rule` shows.
    private nonisolated static func shown(_ range: NSRange, lines: [Int], by rule: MarkitCodeCollapse?) -> NSRange {
        guard let rule, folds(lines, by: rule), rule.visibleLines < lines.count else { return range }
        return NSRange(location: range.location, length: lines[rule.visibleLines] - 1)
    }

    /// The code of `plan` as a new view first shows it. Runs on any thread.
    nonisolated static func prepare(_ document: MarkitDocument, plan: InlineBlockPlan, styler: MarkitStyler,
                                    collapse: MarkitCodeCollapse?) -> TextLayout {
        let text = document.text as NSString
        let range = NSIntersectionRange(plan.range, NSRange(location: 0, length: text.length))
        var lines: [Int] = []
        findLines(&lines, from: 0, in: range, text: text)
        let code = TextLayout(wraps: false)
        code.replace(from: 0, with: plain(styler).attributed(document, range: shown(range, lines: lines, by: collapse)))
        _ = code.size()
        return code
    }

    /// Diff lines are tinted across the block, not behind their text.
    private nonisolated static func plain(_ styler: MarkitStyler) -> MarkitStyler {
        var styler = styler
        styler.diffBackgrounds = false
        return styler
    }

    /// Lines before `start` are where they were.
    private nonisolated static func findLines(_ lineStarts: inout [Int], from start: Int, in range: NSRange, text: NSString) {
        guard range.length > 0 else { lineStarts = []; return }
        if start == 0 { lineStarts = [0] } else { while let last = lineStarts.last, last > start { lineStarts.removeLast() } }
        var at = range.location + (lineStarts.last ?? 0)
        let end = NSMaxRange(range)
        while at < end {
            let found = text.range(of: "\n", options: .literal, range: NSRange(location: at, length: end - at))
            guard found.location != NSNotFound else { break }
            at = NSMaxRange(found)
            lineStarts.append(at - range.location)
        }
    }

    /// Styles and lays out only from the first line that changed, which for a
    /// folded block that keeps growing is nothing at all.
    private func showCode(from start: Int, in shown: NSRange) {
        guard start < shown.length || shown.length != shownLength || start == 0 else { return }
        let changed = min(start, shown.length, shownLength)
        let from = changed == 0 ? 0 : lineStarts.last { $0 <= changed } ?? 0
        shownLength = shown.length
        let styler = Self.plain(self.styler)
        if ready {
            ready = false
        } else {
            let rest = NSRange(location: shown.location + from, length: shown.length - from)
            code.replace(from: from, with: styler.attributed(document, range: rest))
        }
        textSize = code.size()
        diffLines = document.spans.compactMap { span in
            guard span.type == .diff, span.touches(shown), let color = styler.diffColor(span) else { return nil }
            let clipped = NSIntersectionRange(span.range, shown)
            return (range: NSRange(location: clipped.location - shown.location, length: clipped.length), color: color)
        }
    }

    private func styleFrame() {
        let theme = self.theme
        let caption = theme.captionFont.font(compatibleWith: traitCollection)
        styleTitle()
        title.font = caption
        title.textColor = theme.secondaryTextColor
        copyButton.titleLabel?.font = caption
        copyButton.tintColor = theme.secondaryTextColor
        header.backgroundColor = theme.codeHeaderBackground
        backgroundColor = theme.codeBlockBackground
        divider.backgroundColor = theme.codeBorder
        footerDivider.backgroundColor = theme.codeBorder
        layer.cornerRadius = theme.codeCornerRadius
        layer.borderColor = theme.codeBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func styleTitle() {
        let text = titleText
        guard title.text != text else { return }
        title.text = text
        code.view.accessibilityLabel = text
    }

    private func styleToggle() {
        footerDivider.isHidden = !collapsible
        guard collapsible else { toggle?.isHidden = true; return }
        let toggle = self.toggle ?? UIButton(type: .system)
        if self.toggle == nil {
            toggle.contentHorizontalAlignment = .leading
            toggle.addTarget(self, action: #selector(toggleExpanded), for: .touchUpInside)
            addSubview(toggle)
            self.toggle = toggle
        }
        toggle.isHidden = false
        toggle.titleLabel?.font = theme.captionFont.font(compatibleWith: traitCollection)
        toggle.tintColor = theme.secondaryTextColor
        toggle.setTitle(expanded ? "Collapse" : "Show all \(lineCount) lines", for: .normal)
        toggle.accessibilityValue = expanded ? "Expanded" : "Collapsed"
    }

    private var titleText: String {
        let start = plan.range.location
        if let file = document.spans.first(where: { $0.type == .codeMetadata && $0.start == start })?.file, !file.isEmpty { return file }
        if let language = document.spans.first(where: { $0.type == .codeBlock && $0.start == start })?.language, !language.isEmpty { return language }
        return "text"
    }

    private var headerHeight: CGFloat { max(32, ceil(theme.captionFont.font(compatibleWith: traitCollection).lineHeight) + 14) }
    private var codeHeight: CGFloat { textSize.height + theme.codeInsets.top + theme.codeInsets.bottom }

    override func measure(width: CGFloat) -> CGFloat {
        headerHeight + 1 + codeHeight + (collapsible ? 1 + headerHeight : 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width, insets = theme.codeInsets
        let headerHeight = self.headerHeight
        header.frame = CGRect(x: 0, y: 0, width: width, height: headerHeight)
        let button = copyButton.sizeThatFits(CGSize(width: width, height: headerHeight))
        copyButton.frame = CGRect(x: width - button.width - insets.right, y: 0, width: button.width, height: headerHeight)
        title.frame = CGRect(x: insets.left, y: 0, width: max(0, copyButton.frame.minX - insets.left - 8), height: headerHeight)
        divider.frame = CGRect(x: 0, y: headerHeight, width: width, height: 1)
        scroller.frame = CGRect(x: 0, y: headerHeight + 1, width: width, height: codeHeight)
        let contentWidth = max(width, textSize.width + insets.left + insets.right)
        scroller.contentSize = CGSize(width: contentWidth, height: codeHeight)
        scroller.alwaysBounceHorizontal = contentWidth > width
        code.view.frame = CGRect(x: insets.left, y: insets.top, width: textSize.width, height: textSize.height)
        layoutBands(width: contentWidth)
        footerDivider.frame = CGRect(x: 0, y: scroller.frame.maxY, width: width, height: 1)
        toggle?.frame = CGRect(x: insets.left, y: scroller.frame.maxY + 1, width: width - insets.left - insets.right, height: headerHeight)
    }

    private func layoutBands(width: CGFloat) {
        var used = 0
        for line in diffLines {
            guard let rect = code.rect(for: line.range) else { continue }
            if used == bands.count {
                let band = UIView()
                band.isAccessibilityElement = false
                scroller.insertSubview(band, belowSubview: code.view)
                bands.append(band)
            }
            bands[used].backgroundColor = line.color
            bands[used].isHidden = false
            bands[used].frame = CGRect(x: 0, y: theme.codeInsets.top + rect.minY, width: width, height: rect.height)
            used += 1
        }
        for band in bands[used...] { band.isHidden = true }
    }

    @objc private func copyCode() {
        UIPasteboard.general.string = document.source(in: plan.range)
        copyButton.setTitle("Copied", for: .normal)
        copyButton.accessibilityLabel = "Copied"
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.copyButton.setTitle("Copy", for: .normal)
            self.copyButton.accessibilityLabel = "Copy code"
        }
    }

    @objc private func toggleExpanded() {
        expanded.toggle()
        contentDidChange(from: plan.range.length)
        heightDidChange()
    }
}
#endif
