#if canImport(UIKit)
import XCTest
@testable import Markit

/// Main-thread time of `MarkitAnswerView`, step by step. Runs only when
/// `MARKIT_BENCH` names a folder, like `RenderBench`.
@MainActor final class AnswerBench: XCTestCase {
    private static let output = ProcessInfo.processInfo.environment["MARKIT_BENCH"]
    override func setUpWithError() throws { try XCTSkipIf(Self.output == nil, "Set MARKIT_BENCH to a folder") }

    private static func words(_ count: Int, _ seed: Int) -> String {
        let all = ["layout", "the", "thread", "answer", "a", "**bold**", "of", "`code.ts`", "grows", "with", "[link](https://example.com)", "every", "word", "that", "arrives"]
        return (0..<count).map { all[($0 * 7 + seed * 3) % all.count] }.joined(separator: " ")
    }
    private static let prose = (0..<40).flatMap { part in words(60, part).split(separator: " ").map { $0 + " " } + ["\n\n"] }
    private static let code = ["```ts\n"] + (0..<240).map { "export const step\($0) = async (id: string) => (await load(id, { n: \($0) })) ?? null; // \($0)\n" }
    private static let list = (0..<240).map { "- item \($0) with `code\($0)` and **bold** words that run on a little\n" }
    private static let table = ["| name | value | note |\n| --- | ---: | --- |\n"] + (0..<160).map { "| row \($0) | \($0 * 7) | `note\($0)` text |\n" }
    private static let mixed: [String] = {
        let text = (0..<8).map { part in
            "## Part \(part)\n\n\(words(40, part))\n\n- one\n- two\n  - nested \(part)\n\n> A quote with `code`.\n\n```swift\nlet value\(part) = [1, 2, 3].map { $0 * \(part) } // note\nprint(value\(part))\n```\n\n| a | b |\n| - | - |\n| \(part) | two |\n\n"
        }.joined()
        var parts: [String] = [], rest = Substring(text)
        while !rest.isEmpty { parts.append(String(rest.prefix(24))); rest = rest.dropFirst(24) }
        return parts
    }()

    private func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
    private func line(_ name: String, _ values: [Double]) -> String {
        let sorted = values.sorted()
        func at(_ part: Double) -> Double { sorted[Int(Double(sorted.count - 1) * part)] }
        return String(format: "%@ p50 %.2f  p95 %.2f  p99 %.2f  max %.2f ms  (%d)", name.padding(toLength: 28, withPad: " ", startingAt: 0), at(0.5), at(0.95), at(0.99), at(1), values.count)
    }
    private func middle(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    private func look() -> MarkitLook {
        MarkitLook(traits: UITraitCollection(traitsFrom: [.init(displayScale: 3), .init(preferredContentSizeCategory: .large)]), width: 358, codeCollapse: nil)
    }
    private func draw(_ layer: CALayer) { layer.displayIfNeeded(); layer.sublayers?.forEach(draw) }

    private func page() -> (UIWindow, UIView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        let page = UIView(frame: window.bounds)
        window.addSubview(page)
        return (window, page)
    }

    private func updates(_ name: String, _ steps: [String]) -> [String] {
        var main: [[Double]] = [], back: [[Double]] = []
        for _ in 0..<5 {
            let (window, page) = page(), look = look()
            let answer = MarkitAnswer(flavor: .agent)
            let view = MarkitAnswerView(frame: CGRect(x: 16, y: 0, width: 358, height: 0))
            page.addSubview(view)
            var costs: [Double] = [], work: [Double] = []
            for (at, step) in steps.enumerated() {
                let start = cpu()
                answer.append(step, finished: at == steps.count - 1)
                let made = answer.frameNow(look)!
                let laid = cpu()
                autoreleasepool {
                    view.frame = CGRect(x: 16, y: min(0, 700 - made.height), width: 358, height: made.height)
                    view.show(made)
                    view.layoutIfNeeded()
                    draw(view.layer)
                    CATransaction.flush()
                }
                costs.append(cpu() - laid); work.append(laid - start)
            }
            main.append(costs); back.append(work)
            withExtendedLifetime(window) {}
        }
        func steady(_ all: [[Double]]) -> [Double] { steps.indices.map { at in middle(all.map { $0[at] }) } }
        return [line("\(name): main", steady(main)), line("\(name): background", steady(back))]
    }

    private func scrolling() -> [String] {
        let (window, page) = page(), look = look()
        var tops: [CGFloat] = [], frames: [MarkitFrame] = [], y: CGFloat = 0
        let shapes = [Self.prose.prefix(400).joined(), Self.code.prefix(80).joined(), Self.list.prefix(60).joined(), Self.table.prefix(60).joined(), Self.mixed.joined()]
        for at in 0..<40 {
            let answer = MarkitAnswer(flavor: .agent)
            answer.replace("# Answer \(at)\n\n" + shapes[at % shapes.count])
            frames.append(answer.frameNow(look)!)
            tops.append(y); y += frames[at].height + 24
        }
        var rounds: [[Double]] = []
        let step = CGFloat(844) / 5
        for _ in 0..<5 {
            var shown: [Int: MarkitAnswerView] = [:], costs: [Double] = []
            for tick in 0..<240 {
                let offset = CGFloat(tick) * step, start = cpu()
                autoreleasepool {
                    page.bounds.origin.y = offset
                    for at in frames.indices {
                        let near = tops[at] < offset + 2 * 844 && tops[at] + frames[at].height > offset - 844
                        if near, shown[at] == nil {
                            let view = MarkitAnswerView(frame: CGRect(x: 16, y: tops[at], width: 358, height: frames[at].height))
                            page.addSubview(view); view.show(frames[at]); shown[at] = view
                        } else if !near { shown.removeValue(forKey: at)?.removeFromSuperview() }
                    }
                    for view in shown.values { view.follow() }
                    draw(page.layer)
                    CATransaction.flush()
                }
                costs.append(cpu() - start)
            }
            rounds.append(costs)
            shown.values.forEach { $0.removeFromSuperview() }
        }
        withExtendedLifetime(window) {}
        return [line("scroll by a fifth of a page", (0..<240).map { at in middle(rounds.map { $0[at] }) })]
    }

    private func report(_ name: String, _ lines: [String]) throws {
        try lines.joined(separator: "\n").appending("\n").write(to: URL(fileURLWithPath: Self.output!).appendingPathComponent("times-\(name).txt"), atomically: true, encoding: .utf8)
    }
    func testProse() throws { try report("prose", updates("prose", Array(Self.prose.prefix(900)))) }
    func testCode() throws { try report("code", updates("code", Self.code)) }
    func testList() throws { try report("list", updates("list", Self.list)) }
    func testTable() throws { try report("table", updates("table", Self.table)) }
    func testMixed() throws { try report("mixed", updates("mixed", Self.mixed)) }
    func testScrolling() throws { try report("scroll", scrolling()) }
}
#endif
