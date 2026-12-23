#if canImport(UIKit)
import XCTest
@testable import Markit

/// An answer prepared in the background shows exactly what the view would
/// have drawn itself.
final class PreparedAnswerTests: XCTestCase {
    private static let answer = """
    # Title with `code`

    Some **bold** text, _emphasis_, [a link](https://example.com) and \\(\\pi r^2\\). \(String(repeating: "Words that wrap. ", count: 20))

    - one
    - two
      - nested

      ```diff
      -old
      +new
      ```

    > [!NOTE]
    > Quoted text.

    | name | value |
    | --- | ---: |
    | `a` | 1 |
    | **b** | a longer value that wraps over more than one line in its cell |

    ```swift
    \((0..<40).map { "let value\($0) = \($0) // note" }.joined(separator: "\n"))
    ```
    """

    @MainActor private func makeView() -> MarkitInlineView {
        let view = MarkitInlineView(flavor: .agent)
        view.codeCollapse = MarkitCodeCollapse(collapseAbove: 22, visibleLines: 20)
        return view
    }

    @MainActor private func picture(_ view: MarkitInlineView, width: CGFloat = 390) -> Data? {
        view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(for: width))
        view.layoutIfNeeded()
        return UIGraphicsImageRenderer(size: view.bounds.size).image { view.layer.render(in: $0.cgContext) }.pngData()
    }

    private nonisolated static func prepare(_ document: MarkitDocument, look: MarkitLook) async -> MarkitPreparedAnswer? {
        await Task.detached { MarkitPreparedAnswer(document, look: look) }.value
    }

    @MainActor func testAPreparedAnswerLooksLikeOneTheViewDrew() async throws {
        let document = try Markit.parse(Self.answer, flavor: .agent)
        let plain = makeView(), view = makeView()
        plain.setDocument(document)
        let prepared = await Self.prepare(document, look: view.look(width: 390))
        view.setDocument(try XCTUnwrap(prepared))
        let drawn = picture(plain)
        XCTAssertNotNil(drawn)
        XCTAssertEqual(picture(view), drawn)
        XCTAssertEqual(picture(view, width: 300), picture(plain, width: 300), "at another width")
    }

    @MainActor func testAnAnswerPreparedForAnotherLookIsStyledAgain() async throws {
        let document = try Markit.parse(Self.answer, flavor: .agent)
        let plain = makeView(), view = makeView()
        let prepared = await Self.prepare(document, look: view.look(width: 390))
        for view in [plain, view] {
            view.theme.bodyFont = .textStyle(.title1)
            view.codeCollapse = nil
        }
        plain.setDocument(document)
        view.setDocument(try XCTUnwrap(prepared))
        XCTAssertEqual(picture(view), picture(plain))
    }

    @MainActor func testTwoViewsCanShowTheSamePreparedAnswer() async throws {
        let document = try Markit.parse(Self.answer, flavor: .agent)
        let first = makeView(), second = makeView()
        let prepared = await Self.prepare(document, look: first.look(width: 390))
        let answer = try XCTUnwrap(prepared)
        first.setDocument(answer)
        let drawn = picture(first)
        second.setDocument(answer)
        XCTAssertEqual(picture(second), drawn)
        XCTAssertEqual(picture(first), drawn)
    }

    @MainActor func testTouchingAnAnswerDoesNotChangeHowItLooks() throws {
        let view = makeView()
        view.theme.linkColor = .systemPurple
        view.setDocument(try Markit.parse(Self.answer, flavor: .agent))
        let still = picture(view)
        XCTAssertFalse(view.touchedTextViews.isEmpty)
        XCTAssertEqual(picture(view), still)
    }

    @MainActor func testPreparingStopsWhenCancelled() throws {
        let document = try Markit.parse(Self.answer, flavor: .agent)
        XCTAssertNil(MarkitPreparedAnswer(document, look: makeView().look(width: 390), isCancelled: { true }))
    }
}
#endif
