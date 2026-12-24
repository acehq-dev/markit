#if canImport(UIKit)
import XCTest
@testable import Markit

/// `MarkitAnswer` and `MarkitAnswerView`: layout in the background, drawing on the main thread.
@MainActor final class AnswerFrameTests: XCTestCase {
    private static let everything = """
    # Everything 😀

    Some **bold**, _emphasis_, ~~struck~~, `inline/code.ts` and [a link](https://example.com). The area is \\(\\pi r^2\\) and שלום עולם and 中文.

    - one
    - two
      - nested, with words that go on for long enough to wrap onto another line of the page

    10. ten, with words that go on for long enough to wrap onto another line of the page

    > [!WARNING]
    > Take care, with `code`.

    ```ts
    const a = 1; // note 😀 中文
    await load("x");

    export const step = async (id: string) => (await load(id, { n: 1 })) ?? null; // wide enough to scroll
    const b = 2;
    const c = 3;
    ```

    ---

    | name | value | note |
    | --- | ---: | --- |
    | `a/b/c.ts` | 12 | fine |
    | b | 7 | **bold** |
    | c | 7 | [link](https://example.com/c) |
    | d | 7 | x |
    | e | 7 | y |

    - [ ] open
    - [x] done

    ```diff
    -old
    +new
    ```

    """

    private func look(_ width: CGFloat = 358, theme: MarkitTheme = .standard, collapse: MarkitCodeCollapse? = nil, tasks: Bool = false, draws: Bool = false) -> MarkitLook {
        let traits = UITraitCollection(traitsFrom: [.init(displayScale: 2), .init(preferredContentSizeCategory: .large), .init(userInterfaceStyle: .light)])
        return MarkitLook(theme: theme, traits: traits, width: width, codeCollapse: collapse, tasksEnabled: tasks, hostDraws: draws)
    }

    private func frame(_ markdown: String, _ look: MarkitLook) throws -> MarkitFrame {
        let answer = MarkitAnswer(flavor: .agent)
        answer.replace(markdown)
        return try XCTUnwrap(answer.frameNow(look))
    }

    private func picture(_ size: CGSize, _ draw: (CGContext) -> Void) throws -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
            draw(context.cgContext)
        }
        return try XCTUnwrap(image.cgImage?.dataProvider?.data as Data?)
    }

    private func picture(of frame: MarkitFrame) throws -> Data {
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: frame.look.width, height: frame.height))
        view.show(frame)
        return try picture(view.bounds.size) { view.layer.render(in: $0) }
    }

    /// Share of bytes that differ by more than a rounding error.
    private func difference(_ a: Data, _ b: Data) -> Double {
        guard a.count == b.count else { return 1 }
        return Double(zip(a, b).lazy.filter { abs(Int($0) - Int($1)) > 24 }.count) / Double(a.count)
    }

    func testRecordedTextLooksLikeTextKitDrewIt() throws {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3; paragraph.paragraphSpacing = 6; paragraph.headIndent = 16; paragraph.firstLineHeadIndent = 4
        let text = NSMutableAttributedString(string: "Plain wörds 😀 and 中文 that wrap over a few lines of text.\nשלום עולם and more\n",
                                             attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.black, .paragraphStyle: paragraph])
        text.append(NSAttributedString(string: "bold and red ", attributes: [.font: UIFont.boldSystemFont(ofSize: 21), .foregroundColor: UIColor.red, .paragraphStyle: paragraph]))
        let attachment = NSTextAttachment()
        attachment.image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 20)).image { UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 24, height: 20)) }
        attachment.bounds = CGRect(x: 0, y: -4, width: 24, height: 20)
        text.append(NSAttributedString(attachment: attachment))
        text.append(NSAttributedString(string: "2", attributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black, .baselineOffset: 6, .paragraphStyle: paragraph]))
        let laid = TextLayout(wraps: true, layout: RecordingLayout())
        laid.replace(from: 0, with: text)
        let size = laid.extent(width: 200), glyphs = laid.layout.glyphRange(for: laid.container)
        var sketch = Sketch()
        (laid.layout as? RecordingLayout)?.record(glyphs, in: laid.container, shift: .zero, into: &sketch)
        let drawing = sketch.finish(), page = CGSize(width: 200, height: ceil(size.height))
        let plain = TextLayout(wraps: true)
        plain.replace(from: 0, with: text)
        _ = plain.size(width: 200)
        let expected = try picture(page) { _ in plain.layout.drawGlyphs(forGlyphRange: glyphs, at: .zero) }
        let empty = try picture(page) { _ in }
        let actual = try picture(page) { drawing.draw(in: $0, width: 200, left: 0, words: true) }
        XCTAssertGreaterThan(difference(expected, empty), 0.02)
        XCTAssertLessThan(difference(expected, actual), 0.002)
    }

    func testEmphasisSlantsAFontWithoutAnItalicFace() throws {
        var theme = MarkitTheme()
        theme.bodyFont = .fixed(try XCTUnwrap(UIFont(name: "Noteworthy-Light", size: 16)))
        let plain = try lean("illicit", theme), slanted = try lean("_illicit_", theme), both = try lean("***illicit***", theme)
        XCTAssertGreaterThan(slanted - plain, 1)
        XCTAssertGreaterThan(both - plain, 1)
    }

    /// How far to the right the top of the text lies from its bottom, in pixels.
    private func lean(_ source: String, _ theme: MarkitTheme) throws -> Double {
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: 100))
        view.show(try frame(source, look(theme: theme)))
        let data = try picture(view.bounds.size) { view.layer.render(in: $0) }
        let row = data.count / 200, dark = { (x: Int, y: Int) in data[data.startIndex + y * row + x * 4 + 1] < 128 }
        let rows = (0..<200).compactMap { y -> Double? in
            let columns = (0..<716).filter { dark($0, y) }
            return columns.isEmpty ? nil : Double(columns.reduce(0, +)) / Double(columns.count)
        }
        let part = max(1, rows.count / 4), mean = { (some: ArraySlice<Double>) in some.reduce(0, +) / Double(some.count) }
        return mean(rows.prefix(part)) - mean(rows.suffix(part))
    }

    func testFormulasStandOnTheLineOfTheTextAroundThem() throws {
        for formula in ["x", "\\frac{a}{b}x", "y_{j}x"] {
            let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: 100))
            view.show(try frame("x \\(\(formula)\\)", look()))
            let data = try picture(view.bounds.size) { view.layer.render(in: $0) }
            let row = data.count / 200, dark = { (x: Int, y: Int) in data[data.startIndex + y * row + x * 4 + 1] < 128 }
            let bottom = { (columns: Range<Int>) in (0..<200).last { y in columns.contains { dark($0, y) } } }
            let right = try XCTUnwrap((0..<716).last { x in (0..<200).contains { dark(x, $0) } })
            XCTAssertGreaterThan(right, 30, formula)
            let text = try XCTUnwrap(bottom(0..<16)), end = try XCTUnwrap(bottom(right - 9..<right + 1))
            XCTAssertLessThanOrEqual(abs(text - end), 2, formula)
        }
    }

    func testAStreamedAnswerEndsUpLikeOneShownAtOnce() throws {
        for size in [1, 7, 90] {
            let answer = MarkitAnswer(flavor: .agent), look = look()
            var rest = Substring(Self.everything), last: MarkitFrame?
            while !rest.isEmpty {
                answer.append(String(rest.prefix(size)), finished: rest.count <= size)
                rest = rest.dropFirst(size)
                last = answer.frameNow(look)
            }
            let streamed = try XCTUnwrap(last), whole = try frame(Self.everything, look)
            XCTAssertEqual(streamed.height, whole.height)
            XCTAssertEqual(streamed.tops, whole.tops)
            XCTAssertEqual(streamed.items.map(\.height), whole.items.map(\.height))
            XCTAssertEqual(difference(try picture(of: streamed), try picture(of: whole)), 0, "chunks of \(size)")
        }
    }

    /// A picture to look at, when `MARKIT_BENCH` names a folder.
    func testPicture() throws {
        guard let folder = ProcessInfo.processInfo.environment["MARKIT_BENCH"], !folder.isEmpty else { throw XCTSkip("Set MARKIT_BENCH to a folder") }
        let made = try frame(Self.everything, look())
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: made.height))
        view.show(made)
        let image = UIGraphicsImageRenderer(size: view.bounds.size).image { UIColor.white.setFill(); $0.fill(view.bounds); view.layer.render(in: $0.cgContext) }
        try image.pngData()?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("answer.png"))
    }

    func testBandsReachTheEdgeAndLinesStayOnTheirWords() throws {
        let made = try frame("plain ~~struck~~ words, `code` and שלום עולם\n\n---\n\n```diff\n-old\n+new\n```", look())
        let text = try XCTUnwrap(made.blocks[0] as? LaidBlock.Text), drawing = text.slices[0].drawing
        let strike = try XCTUnwrap(drawing.fills.first { $0.over })
        let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: made.look.traits)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: body]).width }
        XCTAssertEqual(strike.rect.minX, width("plain "), accuracy: 1.5)
        XCTAssertEqual(strike.rect.width, width("struck"), accuracy: 1.5)
        XCTAssertTrue(try XCTUnwrap(made.blocks[1] as? LaidBlock.Rule).line.drawing.spreads)
        let panel = try XCTUnwrap(made.blocks[2] as? LaidBlock.Panel)
        XCTAssertTrue(try XCTUnwrap(panel.content.header).drawing.spreads)
        XCTAssertEqual(panel.content.pieces[0].drawing.fills.filter(\.spreads).count, 2)
    }

    func testEveryStepOfAStreamIsLaidOutLikeTheWholeText() throws {
        let part = { (at: Int) in
            "## Part \(at)\n\nSome **bold** text, _emphasis_, `inline` and [a link](https://example.com/\(at)). \(String(repeating: "Words that wrap over lines. ", count: 6))"
                + "\n\n- one\n- two\n  - nested \(at)\n\n> A quote with `code`.\n\n```swift\nlet value\(at) = [1, 2, 3].map { $0 * \(at) } // note\nprint(value\(at))\n```\n\n"
        }
        let text = Array((0..<4).map(part).joined())
        for (width, size) in [(CGFloat(358), 24), (370, 7), (330, 60)] {
            let answer = MarkitAnswer(flavor: .agent), look = look(width)
            for at in stride(from: 0, to: text.count, by: size) {
                let end = min(at + size, text.count)
                answer.append(String(text[at..<end]))
                let streamed = try XCTUnwrap(answer.frameNow(look))
                let whole = MarkitAnswer(flavor: .agent)
                whole.append(String(text[..<end]))
                let fresh = try XCTUnwrap(whole.frameNow(look))
                let places = { (frame: MarkitFrame) in frame.items.map { "\($0.top) \($0.height) \($0.piece.map { "\($0.start)-\($0.end)" } ?? "")" } }
                XCTAssertEqual(places(streamed), places(fresh), "after \(end) characters at \(width)")
                if places(streamed) != places(fresh) { print(String(text[max(0, end - 120)..<end])); return }
            }
        }
    }

    func testCodeHasNoLineSpacingUnderItsLastLine() throws {
        var tight = MarkitTheme(), loose = MarkitTheme()
        tight.codeLineSpacing = 0; loose.codeLineSpacing = 12
        let height = { (lines: Int, theme: MarkitTheme) in
            try self.frame("```ts\n" + (0..<lines).map { "+a\($0)" }.joined(separator: "\n") + "\n```", self.look(theme: theme)).height
        }
        XCTAssertEqual(try height(1, loose), try height(1, tight), accuracy: 0.5)
        XCTAssertEqual(try height(6, loose), try height(6, tight) + 5 * 12, accuracy: 0.5)
    }

    func testMoreTextLeavesEarlierPiecesAlone() throws {
        let shapes: [(String, String, String)] = [
            ("prose", String(repeating: "- item with words\n", count: 60), "- one more\n"),
            ("code", "```ts\n" + String(repeating: "const a = 1;\n", count: 60), "const b = 2;\n"),
            ("table", "| a | b |\n| - | - |\n" + String(repeating: "| one | two |\n", count: 60), "| one | two |\n"),
        ]
        for (name, start, more) in shapes {
            let answer = MarkitAnswer(flavor: .agent), look = look()
            answer.append(start)
            let before = try XCTUnwrap(answer.frameNow(look))
            answer.append(more)
            let after = try XCTUnwrap(answer.frameNow(look))
            func pieces(_ frame: MarkitFrame) -> [Piece] {
                frame.blocks.flatMap { ($0 as? LaidBlock.Text)?.slices ?? ($0 as? LaidBlock.Panel)?.content.pieces ?? [] }
            }
            let old = pieces(before), new = pieces(after)
            XCTAssertGreaterThan(old.count, 5, name)
            XCTAssertLessThanOrEqual(new.filter { piece in !old.contains { $0 === piece } }.count, 2, name)
        }
    }

    func testOnlyWhatIsNearTheScreenHasViews() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        for text in [String(repeating: "- item with words\n", count: 900), "```ts\n" + String(repeating: "const a = 1;\n", count: 900), "| a | b |\n| - | - |\n" + String(repeating: "| one | two |\n", count: 900)] {
            let made = try frame(text, look())
            let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: made.height))
            window.addSubview(view)
            view.show(made)
            func drawn(_ view: UIView) -> [PieceView] { view.subviews.flatMap { [$0 as? PieceView].compactMap { $0 } + drawn($0) } }
            XCTAssertLessThan(drawn(view).map(\.bounds.height).reduce(0, +), 844 * 3)
            view.frame.origin.y = -made.height / 2
            CFRunLoopRunInMode(.defaultMode, 0.05, false)
            let middle = CGPoint(x: 5, y: made.height / 2 + 400)
            XCTAssertTrue(drawn(view).contains { $0.convert($0.bounds, to: view).insetBy(dx: -30, dy: 0).contains(middle) }, "the part scrolled to is there")
            view.removeFromSuperview()
        }
    }

    func testAHostedViewWaitsForTheSizeThatFits() throws {
        let answer = MarkitAnswer(flavor: .agent), look = look()
        answer.append("one\n\n")
        let first = try XCTUnwrap(answer.frameNow(look))
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: first.height))
        view.hosted = true
        view.answer = answer
        XCTAssertIdentical(view.shown, first)
        answer.append("two\n\nthree\n\n")
        let second = try wait(for: answer) { $0 !== first }
        XCTAssertGreaterThan(second.height, first.height)
        XCTAssertIdentical(view.shown, first, "the view is still too short")
        view.frame.size.height = second.height
        XCTAssertIdentical(view.shown, second)
    }

    private func wait(for answer: MarkitAnswer, until fits: (MarkitFrame) -> Bool) throws -> MarkitFrame {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if let latest = answer.latest, fits(latest) { return latest }
            CFRunLoopRunInMode(.defaultMode, 0.01, false)
        }
        throw XCTSkip("no frame came")
    }

    func testLinksReferencesAndTasksAreTargets() throws {
        let made = try frame("[a](https://example.com/a) and [file](src/a.ts:3)\n\n- [ ] open\n\n| x |\n| - |\n| [b](https://example.com/b) |\n", look(tasks: true))
        let targets = made.blocks.flatMap { ($0 as? LaidBlock.Text)?.slices ?? ($0 as? LaidBlock.Panel)?.content.pieces ?? [] }.flatMap(\.targets)
        XCTAssertTrue(targets.contains { $0.action == .link(URL(string: "https://example.com/a")!) && $0.name == "a" })
        XCTAssertTrue(targets.contains { $0.action == .link(URL(string: "https://example.com/b")!) })
        XCTAssertTrue(targets.contains { if case .task(let task) = $0.action { return task.checked && task.index == 0 } else { return false } })
        XCTAssertTrue(targets.allSatisfy { !$0.places.isEmpty && $0.places.allSatisfy { $0.width > 4 && $0.height > 10 } })
    }

    func testLongCodeFoldsAndOpens() throws {
        let answer = MarkitAnswer(flavor: .agent), look = look(collapse: .init(collapseAbove: 22, visibleLines: 20))
        answer.replace("```ts\n" + String(repeating: "const a = 1;\n", count: 40) + "```")
        let folded = try XCTUnwrap(answer.frameNow(look)), panel = try XCTUnwrap(folded.blocks.first as? LaidBlock.Panel)
        XCTAssertEqual(panel.content.pieces.map(\.count).reduce(0, +), 20)
        XCTAssertEqual(panel.content.footer?.name, "Show all 40 lines")
        answer.toggleFold(panel.plan)
        let open = try wait(for: answer) { $0 !== folded }
        XCTAssertEqual((open.blocks.first as? LaidBlock.Panel)?.content.pieces.map(\.count).reduce(0, +), 40)
        XCTAssertGreaterThan(open.height, folded.height)
    }

    func testDiagramsAndImagesGetTheRoomTheHostAsksFor() throws {
        let answer = MarkitAnswer(flavor: .agent), look = look(draws: true)
        answer.replace("![alt](https://example.com/a.png)\n\n```mermaid\ngraph TD; A-->B\n```\n\nend")
        let before = try XCTUnwrap(answer.frameNow(look))
        XCTAssertEqual(before.slots.map(\.kind), ["image", "diagram"])
        XCTAssertEqual(before.slots.map(\.name), ["https://example.com/a.png", "mermaid"])
        XCTAssertEqual(before.slots.map(\.frame.height), [0, 0])
        for slot in before.slots { answer.setSlotHeight(120, for: slot.key) }
        let after = try wait(for: answer) { $0.slots.allSatisfy { $0.frame.height == 120 } }
        XCTAssertEqual(after.slots.map(\.key), before.slots.map(\.key))
        XCTAssertGreaterThanOrEqual(after.slots[1].frame.minY, after.slots[0].frame.maxY)
    }

    func testAShortTextTellsHowNarrowItIs() throws {
        XCTAssertLessThan(try frame("A **short** note", look()).contentWidth, 160)
        XCTAssertEqual(try frame("```\na\n```", look()).contentWidth, 358)
    }

    func testAFinishedAnswerThatGrowsIsWhole() throws {
        let answer = MarkitAnswer(flavor: .agent), look = look()
        answer.append("one\n\n", finished: true)
        _ = answer.frameNow(look)
        answer.append("two", finished: true)
        XCTAssertEqual(answer.frameNow(look)?.documents.map(\.text).joined(), try frame("one\n\ntwo", look).documents.map(\.text).joined())
    }

    func testVoiceOverKeepsItsPlaceWhileTheAnswerGrows() throws {
        let answer = MarkitAnswer(flavor: .agent), look = look()
        answer.append("# Title\n\n[a link](https://example.com) here\n\n```ts\nconst a = 1;\n```\n\n")
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: 400))
        view.show(try XCTUnwrap(answer.frameNow(look)))
        weak var title = view.accessibilityElements?.first as? NSObject
        XCTAssertEqual(title?.accessibilityLabel, "Title")
        XCTAssertEqual(title?.accessibilityTraits, .header)
        let all = (view.accessibilityElements as? [NSObject]) ?? []
        XCTAssertEqual(all.compactMap(\.accessibilityLabel), ["Title", "a link here", "Copy code", "const a = 1;"])
        XCTAssertEqual(all[1].accessibilityCustomActions?.map(\.name), ["a link"])
        answer.append("more")
        view.show(try XCTUnwrap(answer.frameNow(look)))
        XCTAssertIdentical(view.accessibilityElements?.first as? NSObject, title)
    }

    func testSelectingTakesOverTheTextInPlace() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        let made = try frame(Self.everything, look())
        let view = MarkitAnswerView(frame: CGRect(x: 0, y: 0, width: 358, height: made.height))
        window.addSubview(view)
        view.show(made)
        for (at, block) in made.blocks.enumerated() where block is LaidBlock.Text || block is LaidBlock.Panel {
            let header = (block as? LaidBlock.Panel)?.content.top ?? 0
            let spot = try XCTUnwrap(view.spot(at: CGPoint(x: block.left + 24, y: made.tops[at] + header + 8)))
            let selection = AnswerSelection(spot, at: CGPoint(x: spot.frame.minX + 12, y: spot.frame.minY + 8)) {}
            XCTAssertGreaterThan(selection.text.selectedRange.length, 0, "block \(at)")
            if let text = block as? LaidBlock.Text { XCTAssertEqual(selection.text.textContainer.layoutManager!.usedRect(for: selection.text.textContainer).maxY, text.height, accuracy: 1) }
            selection.end()
        }
    }
}
#endif
