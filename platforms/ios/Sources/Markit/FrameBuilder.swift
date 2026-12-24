#if canImport(UIKit)
import UIKit

/// Lays documents out, reusing every block and piece of the last frame that looks the same.
final class FrameBuilder {
    /// Which code block or diagram a reader folded or unfolded.
    struct Fold: Hashable { let document: Int; let start: Int; init(_ plan: InlineBlockPlan) { document = plan.document; start = plan.range.location } }
    /// What the reader and the host asked for.
    struct Wishes { var expanded: Set<Fold> = []; var slots: [String: CGFloat] = [:] }

    /// Lines or rows one view draws: enough to need few views, few enough to redraw in a moment.
    static let slice = 8, lines = 4, rows = 4

    let look: MarkitLook
    let theme: MarkitTheme
    let styler: MarkitStyler
    let caption: UIFont
    let codeLine: CGFloat
    /// Lays out what is only drawn once: code, cells and captions.
    private let scratch = TextLayout(wraps: true, layout: RecordingLayout())

    /// The words at the end of a code block's header, before and just after they are tapped.
    private(set) lazy var copy = (label("Copy", width: Self.copyWidth, cut: .byTruncatingTail), label("Copied", width: Self.copyWidth, cut: .byTruncatingTail))

    init(look: MarkitLook) {
        self.look = look
        styler = Self.styler(look)
        theme = styler.theme
        caption = theme.captionFont.font(compatibleWith: look.traits)
        codeLine = look.up(styler.monospace.lineHeight)
    }

    static func styler(_ look: MarkitLook) -> MarkitStyler {
        var theme = look.theme
        theme.linkColor = theme.linkColor ?? .link
        var styler = MarkitStyler(theme: theme, traits: look.traits)
        styler.tasksEnabled = look.tasksEnabled
        styler.hangsLists = true
        styler.diffBackgrounds = false
        return styler
    }

    /// `growing` says that more text may come.
    func build(after before: MarkitFrame?, _ documents: [MarkitDocument], changedFrom: Int, growing: Bool, wishes: Wishes) -> MarkitFrame {
        let old = before?.blocks ?? []
        let first = before == nil ? 0 : changedFrom
        var blocks = Array(old.prefix { $0.plan.document < first })
        let plans = InlinePlanner.plan(documents, from: first)
        blocks.reserveCapacity(blocks.count + plans.count)
        for (index, plan) in plans.enumerated() {
            let was = blocks.count < old.count ? old[blocks.count] : nil
            autoreleasepool {
                blocks.append(block(was, documents[plan.document], plan, grows: growing && index == plans.count - 1, wishes))
            }
        }
        return MarkitFrame(look: look, documents: documents, blocks: blocks)
    }

    private func block(_ old: LaidBlock?, _ document: MarkitDocument, _ plan: InlineBlockPlan, grows: Bool, _ wishes: Wishes) -> LaidBlock {
        let left = min(CGFloat(plan.depth) * theme.listIndent, look.width - 1), width = max(1, look.width - left)
        switch plan.kind {
        case .text:
            return text(old as? LaidBlock.Text, document, plan, grows: grows)
        case .rule:
            var sketch = Sketch()
            let border = max(1 / look.scale, look.up(theme.borderWidth))
            sketch.band(from: look.down(4), to: look.down(4) + border, theme.ruleColor)
            return LaidBlock.Rule(document: document, plan: plan, line: Piece(sketch.finish(), top: 0, height: look.up(8) + border))
        case .image:
            return LaidBlock.Slot(document: document, plan: plan, left: 0, height: room(plan, wishes))
        case .diagram:
            let height = look.hostDraws ? room(plan, wishes) : 0
            if height > 0 { return LaidBlock.Slot(document: document, plan: plan, left: left, height: height) }
            return code(old as? LaidBlock.Panel, document, plan, left: left, width: width, wishes)
        case .code:
            return code(old as? LaidBlock.Panel, document, plan, left: left, width: width, wishes)
        case .table:
            return table(old as? LaidBlock.Panel, document, plan, left: left, width: width)
        }
    }

    private func room(_ plan: InlineBlockPlan, _ wishes: Wishes) -> CGFloat {
        MarkitFrame.slotKey(plan).flatMap { wishes.slots[$0] }.map(look.up) ?? 0
    }

    static func change(_ old: LaidBlock?, _ document: MarkitDocument, _ plan: InlineBlockPlan) -> Int? {
        guard let old else { return 0 }
        return BlockChange.start(from: old.document, old.plan.range, to: document, plan.range)
    }

    // MARK: Text

    private func text(_ old: LaidBlock.Text?, _ document: MarkitDocument, _ plan: InlineBlockPlan, grows: Bool) -> LaidBlock {
        let change = Self.change(old, document, plan)
        let live = old?.live
        old?.live = nil
        if let old, change == nil {
            if old.plan == plan { old.live = grows ? live : nil; return old }
            return LaidBlock.Text(document: document, plan: plan, height: old.height, slices: old.slices, right: old.right, live: grows ? live : nil)
        }
        let from = live == nil ? 0 : change ?? 0
        let layout = live ?? TextLayout(wraps: true, layout: RecordingLayout())
        let rest = NSRange(location: plan.range.location + from, length: plan.range.length - from)
        layout.replace(from: from, with: styler.attributed(document, range: rest))
        let size = layout.extent(width: look.width)
        return LaidBlock.Text(document: document, plan: plan, height: look.up(size.height), slices: slices(old, layout, document, plan, change: change ?? 0),
                              right: size.width, live: grows ? layout : nil)
    }

    /// Slices that end before `change` are the old ones, except the last: what follows it may move its end.
    private func slices(_ old: LaidBlock.Text?, _ text: TextLayout, _ document: MarkitDocument, _ plan: InlineBlockPlan, change: Int) -> [Piece] {
        var result = Array((old?.slices.dropLast() ?? []).prefix { $0.end < change })
        guard let layout = text.layout as? RecordingLayout, text.storage.length > 0 else { return result }
        let from = result.last?.end ?? 0
        let bars = quoteBars(document, plan, layout, text.container, from: from)
        let glyphs = layout.glyphRange(for: text.container)
        var at = from == 0 ? 0 : layout.glyphIndexForCharacter(at: from)
        while at < NSMaxRange(glyphs) {
            let first = at
            var count = 0, line = NSRange(), top: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0
            while count < Self.slice, at < NSMaxRange(glyphs) {
                let rect = layout.lineFragmentRect(forGlyphAt: at, effectiveRange: &line)
                if count == 0 { top = look.down(rect.minY) }
                bottom = rect.maxY; right = max(right, layout.lineFragmentUsedRect(forGlyphAt: at, effectiveRange: nil).maxX)
                count += 1; at = max(at + 1, NSMaxRange(line))
            }
            let shown = NSRange(location: first, length: at - first)
            let characters = layout.characterRange(forGlyphRange: shown, actualGlyphRange: nil)
            var sketch = Sketch()
            sketch.reach(right)
            for bar in bars where bar.rect.maxY > top && bar.rect.minY < bottom {
                let upper = max(top, bar.rect.minY), lower = min(bottom, bar.rect.maxY)
                sketch.fill(CGRect(x: bar.rect.minX, y: upper - top, width: bar.rect.width, height: lower - upper), bar.color)
            }
            let targets = finish(text, characters, shown, shift: -top, into: &sketch)
            result.append(Piece(sketch.finish(), top: top, height: look.up(bottom) - top, count: count,
                                start: characters.location, end: NSMaxRange(characters), targets: targets))
        }
        return result
    }

    /// Records text, with the wells behind inline code, and finds what can be tapped.
    private func finish(_ text: TextLayout, _ characters: NSRange, _ glyphs: NSRange, shift: CGFloat, into sketch: inout Sketch) -> [Piece.Target] {
        guard let layout = text.layout as? RecordingLayout else { return [] }
        let container = text.container, mono = styler.monospace
        var targets: [Piece.Target] = []
        text.storage.enumerateAttribute(.backgroundColor, in: characters) { value, range, _ in
            guard let color = value as? UIColor else { return }
            for part in layout.parts(of: range, in: container) {
                sketch.fill(CGRect(x: part.left, y: part.baseline - mono.ascender + shift, width: part.right - part.left, height: mono.ascender - mono.descender),
                            color, radius: theme.inlineCodeRadius)
            }
        }
        text.storage.enumerateAttribute(TextLayout.hiddenLink, in: characters) { value, range, _ in
            guard let url = value as? URL else { return }
            let attributes = text.storage.attributes(at: range.location, effectiveRange: nil)
            targets.append(Piece.Target(action: Self.action(url, attributes),
                                        places: layout.parts(of: range, in: container).map { CGRect(x: $0.left, y: $0.line.minY + shift, width: $0.right - $0.left, height: $0.line.height) },
                                        name: text.storage.source(in: range)))
        }
        layout.record(glyphs, in: container, shift: CGPoint(x: 0, y: shift), into: &sketch)
        return targets
    }

    private static func action(_ url: URL, _ attributes: [NSAttributedString.Key: Any]) -> Piece.Target.Action {
        if let task = MarkitTask(toggling: attributes) { return .task(task) }
        guard let target = attributes[.markitReference] as? String else { return .link(url) }
        return .reference(MarkitReference(kind: attributes[.markitReferenceKind] as? String ?? "file", target: target))
    }

    private func quoteBars(_ document: MarkitDocument, _ plan: InlineBlockPlan, _ layout: RecordingLayout, _ container: NSTextContainer, from: Int) -> [(rect: CGRect, color: UIColor)] {
        let quotes = document.spans.filter { $0.type == .quote && $0.touches(plan.range) && $0.end - plan.range.location > from }
        guard !quotes.isEmpty else { return [] }
        let alerts = document.spans.filter { $0.type == .alert }
        return quotes.map { span in
            let clipped = NSIntersectionRange(span.range, plan.range)
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: clipped.location - plan.range.location, length: clipped.length), actualCharacterRange: nil)
            let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let alert = alerts.first { $0.start == span.start && $0.end == span.end }?.alert.flatMap { theme.alertColor(for: $0) }
            return (CGRect(x: CGFloat((span.depth ?? 1) - 1) * theme.quoteIndent + 2, y: bounds.minY, width: theme.quoteBarWidth, height: bounds.height), alert ?? theme.quoteBar)
        }
    }

    // MARK: Shared by code and tables

    /// Text laid out once, at `width` or without wrapping, and drawn from `shift` down.
    func draw(_ text: NSAttributedString, width: CGFloat?, shift: CGFloat = 0, into sketch: inout Sketch) -> (size: CGSize, targets: [Piece.Target]) {
        scratch.replace(from: 0, with: text)
        let size = scratch.extent(width: width ?? TextLayout.unwrappedWidth)
        sketch.reach(size.width)
        let targets = finish(scratch, NSRange(location: 0, length: text.length), scratch.layout.glyphRange(for: scratch.container), shift: shift, into: &sketch)
        return (size, targets)
    }

    /// One line in the caption font, cut short to fit `width`.
    func label(_ text: String, width: CGFloat, cut: NSLineBreakMode) -> Label {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = cut
        var sketch = Sketch()
        let laid = draw(NSAttributedString(string: text, attributes: [.font: caption, .foregroundColor: theme.secondaryTextColor, .paragraphStyle: paragraph]), width: max(1, width), into: &sketch)
        return Label(text: text, drawing: sketch.finish(), size: laid.size)
    }
}

/// A short text that is read or tapped, such as Copy.
struct Label { let text: String; let drawing: Drawing; let size: CGSize }
#endif
