#if canImport(UIKit)
import XCTest
@testable import Markit

final class TableTests: XCTestCase {
    private func columns(_ natural: [CGFloat], _ minimum: [CGFloat], in room: CGFloat) -> [CGFloat] {
        FittedColumns.columns(natural: natural, available: room, textSize: 17) { minimum }
    }

    func testColumnsThatFitKeepTheirNaturalWidths() {
        XCTAssertEqual(columns([80, 200.4], [40, 60], in: 400), [80, 201])
    }

    func testProseShrinksToTheRoomLeftWhileShortLabelsKeepTheirWidth() {
        XCTAssertEqual(columns([70, 900], [50, 90], in: 400), [70, 330])
    }

    func testTwoProseColumnsShareTheRoomByTheirTextWithinTheCap() {
        XCTAssertEqual(columns([400, 1600], [50, 50], in: 400), [160, 240])
    }

    func testAColumnAtItsNaturalWidthGivesRoomBackToOneHeldAtItsMinimum() {
        XCTAssertEqual(columns([50, 200], [10, 60], in: 100), [40, 60])
    }

    func testMinimumsWiderThanTheRowAreSharedOut() {
        XCTAssertEqual(FittedColumns.widths(natural: [300, 300, 600], minimum: [100, 100, 400], available: 400), [100, 100, 200])
        XCTAssertEqual(FittedColumns.widths(natural: [290, 160, 320], minimum: [290, 70, 85], available: 340), [128, 70, 142])
    }

    func testThreeColumnsThatStayReadableFillTheRow() {
        let widths = columns([300, 3000, 300], [60, 60, 60], in: 620)
        XCTAssertEqual(widths.reduce(0, +), 620)
        XCTAssertTrue(widths.allSatisfy { $0 >= 200 })
    }

    func testCrampedColumnsScrollWideEnoughToReadAndNoWiderThanTheirText() {
        XCTAssertEqual(columns([82, 600, 120, 900], [82, 90, 60, 700], in: 360), [82, 221, 120, 280])
        XCTAssertEqual(columns([600, 600, 600], [90, 90, 90], in: 360), [221, 221, 221])
    }

    @MainActor private func show(_ source: String, selectable: Bool = true, width: CGFloat = 360, theme: (inout MarkitTheme) -> Void = { _ in }) -> MarkitInlineView {
        var look = MarkitTheme()
        look.tableColumns = .fitted
        look.tableFont = .scaled(.systemFont(ofSize: 17))
        look.linkColor = .systemPurple
        theme(&look)
        let view = MarkitInlineView(theme: look, flavor: .agent)
        view.isTextSelectable = selectable
        view.render(source)
        view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(for: width))
        view.layoutIfNeeded()
        for block in view.blocks { block.layoutIfNeeded() }
        return view
    }

    @MainActor private func scroller(_ view: MarkitInlineView) throws -> UIScrollView {
        try XCTUnwrap(view.blocks.first { $0 is InlineTableBlockView }?.subviews.first as? UIScrollView)
    }

    @MainActor private func panes(_ view: MarkitInlineView) throws -> [TextPane] {
        try XCTUnwrap(try scroller(view).subviews.first).subviews.compactMap { $0 as? TextPane }
    }

    @MainActor func testALabelAndProseTableWrapsToTheRow() throws {
        let view = show("""
        | Child | What it's fixing |
        | --- | --- |
        | Tables | Wide tables in answers run past the screen. This one lays them out to fit, wrapping the prose column. |
        | Code | `apps/ios/project.yml:35` and `cloud.example.com` ran off the edge |
        """)
        XCTAssertLessThanOrEqual(try scroller(view).contentSize.width, 360)
        XCTAssertGreaterThan(view.bounds.height, 120)
    }

    @MainActor func testATableOfTwentyColumnsIsNoTallerThanOneOfFive() throws {
        func table(_ count: Int) -> String {
            let head = (1...count).map { "Column \($0)" }, words = head.map { _ in "Several words that need a line or two to read" }
            return [head, head.map { _ in "---" }, words, words].map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
        }
        let five = show(table(5)), twenty = show(table(20))
        XCTAssertEqual(five.bounds.height, twenty.bounds.height)
        XCTAssertGreaterThan(try scroller(twenty).contentSize.width, 360)
    }

    @MainActor func testInlineCodeWrapsAfterSeparatorsAndIsCopiedAndReadWithoutTheMarks() throws {
        let pane = try XCTUnwrap(try panes(show("| a |\n| --- |\n| see `one-two_three-` now. |")).last)
        XCTAssertEqual(pane.accessibilityLabel, "see one-two_three- now.")
        pane.wake()
        let text = try XCTUnwrap(pane.textView)
        XCTAssertEqual(text.text, "see one-\u{200B}two_\u{200B}three- now.")
        XCTAssertEqual(text.attributedText.source(), "see one-two_three- now.")
    }

    @MainActor func testCellsLineUpAsTheTableAsks() throws {
        let panes = try panes(show("| left | middle | right |\n| --- | :-: | --: |\n| a much longer text | a much longer text | a much longer text |", width: 900))
        XCTAssertEqual(panes[0].frame.minX, panes[3].frame.minX)
        XCTAssertEqual(panes[1].frame.midX, panes[4].frame.midX, accuracy: 1)
        XCTAssertEqual(panes[2].frame.maxX, panes[5].frame.maxX)
        XCTAssertLessThan(panes[2].frame.width, panes[5].frame.width)
    }

    @MainActor func testHeadersAndCellsAreReadAsSuch() throws {
        let panes = try panes(show("| head |\n| --- |\n| cell $x^2$ |"))
        XCTAssertTrue(panes[0].isAccessibilityElement)
        XCTAssertTrue(panes[0].accessibilityTraits.contains(.header))
        XCTAssertFalse(panes[1].accessibilityTraits.contains(.header))
        XCTAssertEqual(panes[1].accessibilityLabel, "cell $x^2$")
        XCTAssertTrue(panes.allSatisfy { $0.textView == nil })
    }

    @MainActor func testALinkInACellOpensWhetherOrNotTheTextIsSelectable() throws {
        let source = "| a |\n| --- |\n| [plan](https://example.com/plan) |"
        for selectable in [true, false] {
            let view = show(source, selectable: selectable)
            var opened: [URL] = []
            view.onLink = { opened.append($0) }
            let pane = try XCTUnwrap(try panes(view).last)
            let point = CGPoint(x: 5, y: pane.bounds.midY)
            if selectable {
                let text = try XCTUnwrap(pane.hitTest(point, with: nil) as? UITextView)
                XCTAssertTrue(text.isSelectable)
                _ = text.delegate?.textView?(text, shouldInteractWith: URL(string: "https://example.com/plan")!, in: NSRange(location: 0, length: 4), interaction: .invokeDefaultAction)
            } else {
                XCTAssertIdentical(pane.hitTest(point, with: nil), pane)
                XCTAssertEqual(pane.gestureRecognizers?.count, 1)
                let stack = InlineTextStack(TextLayout(wraps: true))
                stack.replace(from: 0, with: try Markit.parse("[plan](https://example.com/plan)").attributedString())
                _ = stack.size(width: 300)
                if let link = stack.link(at: point) { _ = view.open(link.url, attributes: link.attributes) }
            }
            XCTAssertEqual(opened, [URL(string: "https://example.com/plan")!], "selectable: \(selectable)")
        }
    }

    @MainActor func testAGrowingTableLooksLikeTheFinishedOneAtEveryStep() throws {
        let rows = ["| Name | State | Notes |", "| --- | :-: | --: |"] + (0..<6).map { "| `item/\($0)` | done | \(String(repeating: "word ", count: $0 * 3)) |" }
        let live = show("")
        for count in 2...rows.count {
            let source = rows.prefix(count).joined(separator: "\n") + "\n"
            let landed = expectation(description: "drawn")
            live.render(source, finalized: count == rows.count)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { landed.fulfill() }
            wait(for: [landed], timeout: 5)
            live.frame.size.height = live.height(for: 360)
            live.layoutIfNeeded()
            for block in live.blocks { block.setNeedsLayout(); block.layoutIfNeeded() }
            XCTAssertEqual(try panes(live).map(\.frame), try panes(show(source)).map(\.frame), "after \(count) lines")
        }
    }
}
#endif
