import Foundation

/// Source code coloured for a view that draws it by itself.
@objc(MarkitCode) public final class Code: NSObject {
    private static let plain = "#24292f"

    /// Start, end, light and dark colour of every coloured run, over and over, as a JSON list.
    @objc(runsIn:language:error:) public static func runs(in source: String, language: String) throws -> String {
        var runs: [Int] = []
        for span in try Markit.highlight(source, language: language).spans where span.kind == "syntax" {
            guard let light = span.light, light != plain else { continue }
            runs.append(contentsOf: [span.start, span.end, number(light), number(span.dark ?? light)])
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: runs), as: UTF8.self)
    }

    private static func number(_ color: String) -> Int { Int(color.dropFirst(), radix: 16) ?? 0 }
}
