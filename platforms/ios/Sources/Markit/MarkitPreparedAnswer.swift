#if canImport(UIKit)
import UIKit

/// How a `MarkitInlineView` styles its text: what an answer is prepared for.
/// Fonts, colours and trait collections do not change once made.
public struct MarkitLook: @unchecked Sendable, Equatable {
    let theme: MarkitTheme
    let traits: UITraitCollection
    let codeCollapse: MarkitCodeCollapse?
    let tasksEnabled: Bool
    public let width: CGFloat

    public static func == (a: Self, b: Self) -> Bool {
        a.width == b.width && a.traits.preferredContentSizeCategory == b.traits.preferredContentSizeCategory
            && a.traits.userInterfaceStyle == b.traits.userInterfaceStyle && a.tasksEnabled == b.tasksEnabled
            && a.codeCollapse == b.codeCollapse && a.theme == b.theme
    }

    var styler: MarkitStyler {
        var styler = MarkitStyler(theme: theme, traits: traits)
        styler.tasksEnabled = tasksEnabled
        return styler
    }
}

/// A parsed answer with its text styled and laid out. Making one is most of
/// the work of opening an answer and can happen on any thread; showing it with
/// `MarkitInlineView.setDocument(_:)` creates the views. The laid-out text goes
/// to the first view that shows it; another view lays the document out itself.
public final class MarkitPreparedAnswer: @unchecked Sendable {
    enum Content {
        case text(TextLayout), table(TableLayout)
        var text: TextLayout? { if case .text(let text) = self { return text } else { return nil } }
        var table: TableLayout? { if case .table(let table) = self { return table } else { return nil } }
    }
    struct Blocks { let plans: [InlineBlockPlan]; let contents: [Content?] }

    public let document: MarkitDocument
    public let look: MarkitLook
    private let lock = NSLock()
    private var blocks: Blocks?

    /// Checks for cancellation between blocks, and is nil when cancelled.
    public init?(_ document: MarkitDocument, look: MarkitLook, isCancelled: () -> Bool = { false }) {
        let plans = InlinePlanner.plan([document], from: 0), styler = look.styler
        var contents: [Content?] = []
        for plan in plans {
            if isCancelled() { return nil }
            contents.append(autoreleasepool { Self.content(of: document, plan: plan, styler: styler, look: look) })
        }
        self.document = document
        self.look = look
        blocks = Blocks(plans: plans, contents: contents)
    }

    private static func content(of document: MarkitDocument, plan: InlineBlockPlan, styler: MarkitStyler, look: MarkitLook) -> Content? {
        let width = max(1, look.width - CGFloat(plan.depth) * look.theme.listIndent)
        switch plan.kind {
        case .text:
            let text = TextLayout(wraps: true)
            text.replace(from: 0, with: styler.attributed(document, range: plan.range))
            _ = text.size(width: width)
            return .text(text)
        case .code:
            return .text(InlineCodeBlockView.prepare(document, plan: plan, styler: styler, collapse: look.codeCollapse))
        case .table:
            return .table(InlineTableBlockView.prepare(document, plan: plan, styler: styler, width: width))
        case .rule, .image, .diagram:
            return nil
        }
    }

    /// The laid-out blocks, once, and only for the look they were made for.
    func take(for look: MarkitLook) -> Blocks? {
        lock.lock()
        defer { lock.unlock() }
        guard look == self.look else { return nil }
        defer { blocks = nil }
        return blocks
    }
}
#endif
