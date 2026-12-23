#if canImport(UIKit)
import XCTest
@testable import Markit

/// Timings and pictures of whole answers, for comparing two builds of this package.
/// Runs only when `MARKIT_BENCH` names a folder for its output:
///
///   TEST_RUNNER_MARKIT_BENCH=/tmp/new xcodebuild test -scheme Markit -configuration Release \
///     ENABLE_TESTABILITY=YES -only-testing:MarkitTests/RenderBench -destination ...
final class RenderBench: XCTestCase {
    private static let output = ProcessInfo.processInfo.environment["MARKIT_BENCH"]
    private static let math = String(repeating: "The area is \\(\\pi r^2\\) and the sum \\(\\sum_{i=0}^{n} x_i\\) grows.\n\n", count: 6)
    private static let code = (0..<1200).map { "export const step\($0) = async (id: string) => (await load(id, { n: \($0) })) ?? null; // \($0)" }
    private static let items = (0..<250).map { "- item \($0) with `code\($0)` and **bold** words that run on a little" }
    private static let rows = ["| name | value | note |", "| --- | ---: | --- |"] + (0..<120).map { "| row \($0) | \($0 * 7) | `note\($0)` text |" }
    private static let mixed = (0..<8).map { part in
        "## Part \(part)\n\nSome **bold** text, _emphasis_, `inline` and [a link](https://example.com/\(part)). \(String(repeating: "Words that wrap over lines. ", count: 6))\n\n"
            + "- one\n- two\n  - nested \(part)\n\n> A quote with `code`.\n\n```swift\nlet value\(part) = [1, 2, 3].map { $0 * \(part) } // note\nprint(value\(part))\n```\n\n"
    }.joined() + math

    override func setUpWithError() throws {
        try XCTSkipIf(Self.output == nil, "Set MARKIT_BENCH to a folder")
    }

    private func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }

    private func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1_048_576
    }

    @MainActor private func stream(_ deltas: [String], collapse: MarkitCodeCollapse?, pictures: String) throws -> (parse: Double, draw: Double, late: Double) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let view = MarkitInlineView(flavor: .agent)
        view.codeCollapse = collapse
        window.addSubview(view)
        let stream = MarkitStream(flavor: .agent)
        var documents: [MarkitDocument] = [], parse = 0.0, draws: [Double] = []
        for (index, delta) in deltas.enumerated() {
            let start = cpu()
            let patch = try stream.append(delta, finalized: index == deltas.count - 1)
            documents.removeSubrange(patch.replace_from..<documents.count)
            documents.append(contentsOf: patch.blocks.map(\.document))
            let parsed = cpu()
            autoreleasepool {
                view.apply(documents, changedFrom: patch.replace_from)
                view.frame = CGRect(x: 0, y: 0, width: 390, height: view.height(for: 390))
                view.layoutIfNeeded()
            }
            draws.append(cpu() - parsed)
            parse += parsed - start
            if index == deltas.count / 3 || index == deltas.count - 1 { try picture(view, "\(pictures)-\(index)") }
        }
        let tail = draws.suffix(max(1, draws.count / 10))
        return (parse, draws.reduce(0, +), tail.reduce(0, +) / Double(tail.count))
    }

    @MainActor private func picture(_ view: MarkitInlineView, _ name: String) throws {
        let size = CGSize(width: view.bounds.width, height: min(view.bounds.height, 5000))
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
            view.layer.render(in: context.cgContext)
        }
        let folder = URL(fileURLWithPath: Self.output!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.pngData()?.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private func chunks(_ text: String, _ size: Int) -> [String] {
        var parts: [String] = [], rest = Substring(text)
        while !rest.isEmpty { parts.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
        return parts
    }

    private func lines(_ lines: [String], by count: Int) -> [String] {
        stride(from: 0, to: lines.count, by: count).map { lines[$0..<min($0 + count, lines.count)].joined(separator: "\n") + "\n" }
    }

    @MainActor func testStreamingAndOpening() throws {
        var report: [String] = []
        let fold = MarkitCodeCollapse(collapseAbove: 22, visibleLines: 20)
        let shapes: [(String, [String], MarkitCodeCollapse?)] = [
            ("code open", ["```ts\n"] + lines(Self.code, by: 6), nil),
            ("code folded", ["```ts\n"] + lines(Self.code, by: 6), fold),
            ("list", lines(Self.items, by: 1), nil),
            ("table", lines(Self.rows, by: 1), nil),
            ("mixed", chunks(Self.mixed, 40), fold),
            ("math", chunks(Self.math, 20), nil),
        ]
        for (name, deltas, collapse) in shapes {
            let time = try stream(deltas, collapse: collapse, pictures: name.replacingOccurrences(of: " ", with: "-"))
            report.append(String(format: "%@: decode %.0f ms, draw %.0f ms, late frame %.2f ms", name, time.parse, time.draw, time.late))
        }
        let before = footprint()
        let start = cpu()
        var kept: [MarkitInlineView] = []
        for index in 0..<60 {
            autoreleasepool {
                let view = MarkitInlineView(flavor: .agent)
                view.codeCollapse = fold
                view.render("# Answer \(index)\n\n" + Self.mixed, finalized: true)
                view.frame = CGRect(x: 0, y: 0, width: 390, height: view.height(for: 390))
                view.layoutIfNeeded()
                kept.append(view)
            }
        }
        report.append(String(format: "open 60: %.0f ms, %.1f MB kept", cpu() - start, footprint() - before))
        for (name, shape) in [("mixed", Self.mixed), ("list", Self.items.joined(separator: "\n")), ("table", Self.rows.joined(separator: "\n")),
                              ("code", "```ts\n" + Self.code.prefix(200).joined(separator: "\n") + "\n```")] {
            for ahead in [false, true] {
                var main = 0.0, views: [MarkitInlineView] = []
                for index in 0..<20 {
                    let document = try Markit.parse("# Answer \(index)\n\n" + shape, flavor: .agent)
                    let probe = MarkitInlineView(flavor: .agent)
                    let prepared = ahead ? MarkitPreparedAnswer(document, look: probe.look(width: 390)) : nil
                    autoreleasepool {
                        let start = cpu()
                        let view = MarkitInlineView(flavor: .agent)
                        if let prepared { view.setDocument(prepared) } else { view.setDocument(document) }
                        view.frame = CGRect(x: 0, y: 0, width: 390, height: view.height(for: 390))
                        view.layoutIfNeeded()
                        main += cpu() - start
                        views.append(view)
                    }
                }
                report.append(String(format: "show %@ %@: %.1f ms each", name, ahead ? "prepared" : "parsed", main / 20))
                withExtendedLifetime(views) {}
            }
        }
        try report.joined(separator: "\n").appending("\n").write(to: URL(fileURLWithPath: Self.output!).appendingPathComponent("times-\(ProcessInfo.processInfo.processIdentifier).txt"), atomically: true, encoding: .utf8)
        withExtendedLifetime(kept) {}
    }
}
#endif
