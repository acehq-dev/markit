#if canImport(UIKit)
import XCTest
@testable import Markit

/// Views change only from where an answer changed. These hold them to the
/// result of drawing the same text from nothing.
final class StreamingUpdateTests: XCTestCase {
    private static let answer = """
        # Plan 🦀 for **today**

        Some *text* with `code`, a [link](https://example.com), \\(x^2\\) and a note[^1].

        > [!WARNING]
        > Mind the *gap*
        >
        > second paragraph

        1. first item
           with a second line
           - [ ] open
           - [x] done with `code`

             more under it
        2. last **item**

        ```ts title="a.ts"
        const a = "héllo 😀"; // שלום
        function b() { return a }

        // four
        ```

        ```diff
        -old line
        +new line
         same
        ```

        | a | b |
        | :-- | --: |
        | one | `two` |
        | a cell long enough that it has to wrap over several lines in its column | 3 |
        | four | **five** |

        ---

        [late]: https://example.com/late
        A [late] reference, H<sub>2</sub>O and x<sup>2</sup>.

        [^1]: The note.

        """

    @MainActor private func look(_ view: MarkitInlineView, width: CGFloat) -> [String] {
        view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(for: width))
        view.layoutIfNeeded()
        return view.blocks.flatMap { block in ["\(type(of: block)) \(block.frame)"] + Self.describe(block) }
    }

    @MainActor private static func describe(_ view: UIView) -> [String] {
        view.subviews.filter { !$0.isHidden }.flatMap { child -> [String] in
            var line: [String] = []
            if child is TextPane, let text = child.touchedTextViews.first { line = ["text \(child.frame)"] + runs(text.attributedText) }
            else if let label = child as? UILabel { line = ["label \(child.frame)"] + runs(label.attributedText ?? NSAttributedString()) }
            else if let button = child as? UIButton { return ["button \(child.frame) \(button.title(for: .normal) ?? "")"] }
            else if type(of: child) == UIView.self { line = ["view \(child.frame) \(String(describing: child.backgroundColor))"] }
            return child is TextPane || child is UILabel ? line : line + describe(child)
        }.sorted()
    }

    private static func runs(_ text: NSAttributedString) -> [String] {
        var runs: [String] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let described = attributes.map { key, value -> String in
                if let attachment = value as? NSTextAttachment { return "\(key.rawValue)=\(attachment.bounds)" }
                return "\(key.rawValue)=\(value)"
            }.sorted()
            runs.append("  \(range) \((text.string as NSString).substring(with: range)) \(described)")
        }
        return runs
    }

    @MainActor private func check(_ steps: [String], collapse: MarkitCodeCollapse? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let grown = MarkitInlineView(flavor: .agent)
        grown.codeCollapse = collapse
        let stream = MarkitStream(flavor: .agent)
        var documents: [MarkitDocument] = [], source = ""
        for (index, step) in steps.enumerated() {
            source += step
            let final = index == steps.count - 1
            let patch = try stream.append(step, finalized: final)
            documents.removeSubrange(patch.replace_from..<documents.count)
            documents.append(contentsOf: patch.blocks.map(\.document))
            grown.apply(documents, changedFrom: patch.replace_from)
            let fresh = MarkitInlineView(flavor: .agent)
            fresh.codeCollapse = collapse
            fresh.apply(documents, changedFrom: 0)
            let width: CGFloat = 320
            let seen = look(grown, width: width), wanted = look(fresh, width: width)
            guard seen != wanted else { continue }
            let first = zip(seen, wanted).first { $0 != $1 }
            XCTFail("step \(index) of \(source.debugDescription.suffix(80)): \(String(describing: first))", file: file, line: line)
            return
        }
    }

    private func steps(_ text: String, _ size: Int) -> [String] {
        var parts: [String] = [], rest = Substring(text)
        while !rest.isEmpty { parts.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
        return parts
    }

    @MainActor func testAnAnswerStreamedInPiecesLooksLikeOneDrawnWhole() throws {
        for size in [1, 7, 31, 200] { try check(steps(Self.answer, size)) }
    }

    @MainActor func testALongFoldedFenceLooksTheSameAsItGrows() throws {
        let code = "```swift\n" + (0..<14).map { "let value\($0) = \"\($0)\" // a line\n" }.joined() + "```\n\nAfter."
        try check(steps(code, 9), collapse: MarkitCodeCollapse(collapseAbove: 6, visibleLines: 4))
        try check(steps(code, 9))
    }

    @MainActor func testALongListSplitIntoPiecesLooksTheSameAsItGrows() throws {
        let list = (0..<110).map { "- item \($0) with **bold** and `code` that runs on for a while\n" }
        try check(stride(from: 0, to: list.count, by: 10).map { list[$0..<min($0 + 10, list.count)].joined() })
    }

    @MainActor func testExpandingAFoldedFenceShowsEveryLineAndFoldingHidesThemAgain() throws {
        let view = MarkitInlineView()
        view.codeCollapse = MarkitCodeCollapse(collapseAbove: 3, visibleLines: 2)
        view.setDocument(try Markit.parse("```\none\ntwo\nthree\nfour\nfive\n```"))
        let folded = look(view, width: 320)
        let block = try XCTUnwrap(view.blocks.first)
        let toggle = try XCTUnwrap(block.subviews.compactMap { $0 as? UIButton }.first)
        func shown() -> String? { block.touchedTextViews.first?.text }
        XCTAssertEqual(shown(), "one\ntwo")
        press(toggle)
        XCTAssertEqual(shown(), "one\ntwo\nthree\nfour\nfive")
        press(toggle)
        XCTAssertEqual(look(view, width: 320), folded)
    }

    @MainActor private func press(_ button: UIButton) {
        for target in button.allTargets {
            for action in button.actions(forTarget: target.base, forControlEvent: .touchUpInside) ?? [] {
                _ = (target.base as AnyObject).perform(Selector(action), with: button)
            }
        }
    }

    @MainActor func testAnAnswerThatGoesOnAfterItFinishedKeepsAllItsText() {
        let view = MarkitInlineView()
        view.render("First part.")
        view.render("First part.\n\nSecond part.")
        let done = expectation(description: "drawn")
        Task { while view.blocks.count < 2 { try? await Task.sleep(nanoseconds: 5_000_000) }; done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(view.blocks.map { $0.touchedTextViews.first?.text }, ["First part.", "Second part."])
    }

    @MainActor func testTextBecomesSelectableWhenTouchedOrReadAloudAndNeverWhenTheHostForbidsIt() throws {
        func open(selectable: Bool) throws -> (view: MarkitInlineView, pane: UIView) {
            let view = MarkitInlineView()
            view.isTextSelectable = selectable
            view.setDocument(try Markit.parse("Some words to select"))
            view.frame = CGRect(x: 0, y: 0, width: 320, height: view.height(for: 320))
            view.layoutIfNeeded()
            return (view, try XCTUnwrap(view.blocks.first?.subviews.first))
        }
        let touched = try open(selectable: true)
        let text = try XCTUnwrap(touched.view.hitTest(CGPoint(x: 5, y: 5), with: nil) as? UITextView, "the touch goes to the text")
        XCTAssertTrue(text.isSelectable)
        XCTAssertFalse(text.isEditable)
        XCTAssertEqual(text.text, "Some words to select")
        let read = try open(selectable: true)
        XCTAssertFalse(read.pane.isAccessibilityElement)
        let spoken = try XCTUnwrap(read.pane.accessibilityElements?.first as? UITextView)
        _ = spoken.isAccessibilityElement
        XCTAssertTrue(spoken.isSelectable)
        XCTAssertEqual(spoken.text, "Some words to select")
        let forbidden = try open(selectable: false)
        XCTAssertNotNil(forbidden.view.hitTest(CGPoint(x: 5, y: 5), with: nil))
        XCTAssertEqual((forbidden.pane.accessibilityElements?.first as? UITextView)?.isSelectable, false)
    }

    @MainActor func testANewThemeRestylesTextThatDidNotChange() throws {
        let view = MarkitInlineView(flavor: .agent)
        view.setDocument(try Markit.parse(Self.answer, flavor: .agent))
        var theme = MarkitTheme.standard
        theme.bodyFont = .fixed(.systemFont(ofSize: 23))
        theme.monospaceFont = .fixed(.monospacedSystemFont(ofSize: 21, weight: .regular))
        theme.codeHeaderBackground = .systemPink
        view.theme = theme
        let fresh = MarkitInlineView(theme: theme, flavor: .agent)
        fresh.setDocument(try Markit.parse(Self.answer, flavor: .agent))
        XCTAssertEqual(look(view, width: 320), look(fresh, width: 320))
    }
}
#endif
