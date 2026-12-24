import Foundation

/// One styled range of a document's text. Every field but the range and kind
/// belongs to some kinds only and is nil on the others.
///
/// A long answer holds tens of thousands of these, nearly all plain or syntax
/// runs, so a span is two words of numbers plus one reference that is nil
/// unless the span carries text (a link, a formula, a file name...).
public struct MarkitSpan: Decodable, Sendable {
    /// Raw values are the MKBP span tags (docs/binary-transport.md).
    enum Tag: UInt8 {
        case unknown = 0
        case heading = 1, paragraph, strong, emphasis, strikethrough, code, codeBlock, link, image, quote, listItem
        case table, tableHeader, rule, reference, codeMetadata, syntax, diff, math, tableCell
        case alert = 23, footnoteReference, footnoteDefinition, task, diagram, video, html, darkImage
    }

    /// Everything a span can say beyond its range and kind.
    struct Fields: Equatable, Sendable {
        var level: Int?, depth: Int?, language: String?, url: String?, file: String?, diff: Bool?
        var light: String?, dark: String?, change: String?, tex: String?, raw: String?, display: Bool?
        var png: Data?, width: Int?, height: Int?, drop: Int?, row: Int?, column: Int?, header: Bool?
        var alignment: String?, target: String?, referenceKind: String?
        var alert: String?, label: String?, number: Int?, index: Int?, offset: Int?, checked: Bool?
        var source: String?, tag: String?
        /// The name of a kind this build does not know.
        var kind: String?
    }

    /// Fields that do not fit in the span itself.
    final class Details: Equatable, Sendable {
        let fields: Fields
        init(_ fields: Fields) { self.fields = fields }
        static func == (a: Details, b: Details) -> Bool { a === b || a.fields == b.fields }
    }

    /// The numbers a kind keeps in the span, for kinds whose details are nil.
    struct Small: Equatable, Sendable { var a: Int32 = 0, b: Int32 = 0 }

    private let first: Int32
    private let last: Int32
    let small: Small
    let type: Tag
    let details: Details?

    public var start: Int { Int(first) }
    public var end: Int { Int(last) }
    public var range: NSRange { NSRange(location: start, length: end - start) }

    init(start: Int, end: Int, type: Tag, small: Small = Small(), details: Details? = nil) {
        first = Int32(clamping: start); last = Int32(clamping: end)
        self.type = type; self.small = small; self.details = details
    }

    init(start: Int, end: Int, type: Tag, fields: Fields) {
        self.init(start: start, end: end, type: type, details: Details(fields))
    }

    /// Whether two spans style their text the same, wherever they are.
    func looksLike(_ other: MarkitSpan) -> Bool { type == other.type && small == other.small && details == other.details }

    // MARK: Small kinds

    /// A palette class, or two packed colours.
    static func syntax(start: Int, end: Int, palette: Int) -> MarkitSpan {
        MarkitSpan(start: start, end: end, type: .syntax, small: Small(a: Int32(palette), b: -1))
    }
    static func syntax(start: Int, end: Int, light: Int, dark: Int) -> MarkitSpan {
        MarkitSpan(start: start, end: end, type: .syntax, small: Small(a: Int32(light & 0xffffff), b: Int32(dark & 0xffffff)))
    }
    /// Palette class of a syntax run that uses the renderer's colours.
    var paletteIndex: Int? { type == .syntax && details == nil && small.b == -1 ? Int(small.a) : nil }

    private static let alignments = ["", "left", "center", "right"]
    static func tableCell(start: Int, end: Int, row: Int, column: Int, header: Bool, alignment: String) -> MarkitSpan {
        guard let align = alignments.firstIndex(of: alignment), row >= 0, row < 1 << 28, column >= 0 else {
            return MarkitSpan(start: start, end: end, type: .tableCell,
                              fields: Fields(row: row, column: column, header: header, alignment: alignment))
        }
        return MarkitSpan(start: start, end: end, type: .tableCell,
                          small: Small(a: Int32(row << 3 | align << 1 | (header ? 1 : 0)), b: Int32(clamping: column)))
    }

    // MARK: Public fields

    public var kind: String { Self.names[Int(type.rawValue)] ?? details?.fields.kind ?? "" }
    public var level: Int? { type == .heading && details == nil ? Int(small.a) : details?.fields.level }
    public var depth: Int? { (type == .quote || type == .listItem) && details == nil ? Int(small.a) : details?.fields.depth }
    public var language: String? { details?.fields.language }
    public var url: String? { details?.fields.url }
    public var file: String? { details?.fields.file }
    public var diff: Bool? { type == .codeMetadata && details == nil ? small.a != 0 : details?.fields.diff }
    public var light: String? { colour { $0.light } packed: { small.a } ?? details?.fields.light }
    public var dark: String? { colour { $0.dark } packed: { small.b } ?? details?.fields.dark }
    public var change: String? { details?.fields.change }
    public var tex: String? { details?.fields.tex }
    public var raw: String? { details?.fields.raw }
    public var display: Bool? { details?.fields.display }
    /// A formula's image as base64. `pngData` is the same image without the encoding.
    public var png: String? { pngData?.base64EncodedString() }
    /// A formula's image.
    public var pngData: Data? { details?.fields.png }
    public var width: Int? { details?.fields.width }
    public var height: Int? { details?.fields.height }
    /// How much of a formula's `height` is below the baseline of the text around it.
    public var drop: Int? { details?.fields.drop }
    public var row: Int? { smallCell ? Int(small.a >> 3) : details?.fields.row }
    public var column: Int? { smallCell ? Int(small.b) : details?.fields.column }
    public var header: Bool? { smallCell ? small.a & 1 != 0 : details?.fields.header }
    public var alignment: String? { smallCell ? Self.alignments[Int(small.a >> 1 & 3)] : details?.fields.alignment }
    public var target: String? { details?.fields.target }
    public var reference_kind: String? { details?.fields.referenceKind }
    /// GitHub flavour: `alert` kind (`note`, `tip`, `important`, `warning`, `caution`).
    public var alert: String? { details?.fields.alert }
    /// GitHub flavour: footnote label and number.
    public var label: String? { details?.fields.label }
    public var number: Int? { details?.fields.number }
    /// GitHub flavour: a `task` box's order and the UTF-16 source offset of
    /// the character inside its `[ ]`, and whether it is ticked.
    public var index: Int? { details?.fields.index }
    public var offset: Int? { details?.fields.offset }
    public var checked: Bool? { details?.fields.checked }
    /// GitHub flavour: a `diagram` span's source (its `language` is set too).
    public var source: String? { details?.fields.source }
    /// GitHub flavour: the element of an `html` span (`kbd`, `sub`, `details`, ...).
    public var tag: String? { details?.fields.tag }

    private var smallCell: Bool { type == .tableCell && details == nil }

    private func colour(_ side: ((light: String, dark: String)) -> String, packed: () -> Int32) -> String? {
        guard type == .syntax, details == nil else { return nil }
        return small.b == -1 ? side(Self.palette[Int(small.a)]) : Self.hex(packed())
    }

    /// The renderer's eight syntax classes, in palette order (text, comment, string,
    /// constant, keyword, function/type, variable/attribute, tag/insertion).
    static let palette: [(light: String, dark: String)] = [
        ("#24292f", "#c9d1d9"), ("#6e7781", "#8b949e"), ("#0a3069", "#a5d6ff"), ("#0550ae", "#79c0ff"),
        ("#cf222e", "#ff7b72"), ("#8250df", "#d2a8ff"), ("#953800", "#ffa657"), ("#116329", "#7ee787"),
    ]

    private static let names: [String?] = {
        var names = [String?](repeating: nil, count: 31)
        for (type, name) in tags { names[Int(type.rawValue)] = name }
        return names
    }()
    private static let tags: [(Tag, String)] = [
        (.heading, "heading"), (.paragraph, "paragraph"), (.strong, "strong"), (.emphasis, "emphasis"),
        (.strikethrough, "strikethrough"), (.code, "code"), (.codeBlock, "code_block"), (.link, "link"), (.image, "image"),
        (.quote, "quote"), (.listItem, "list_item"), (.table, "table"), (.tableHeader, "table_header"), (.rule, "rule"),
        (.reference, "reference"), (.codeMetadata, "code_metadata"), (.syntax, "syntax"), (.diff, "diff"), (.math, "math"),
        (.tableCell, "table_cell"), (.alert, "alert"), (.footnoteReference, "footnote_reference"),
        (.footnoteDefinition, "footnote_definition"), (.task, "task"), (.diagram, "diagram"), (.video, "video"),
        (.html, "html"), (.darkImage, "dark_image"),
    ]
    private static let types = Dictionary(uniqueKeysWithValues: tags.map { ($0.1, $0.0) })

    private static func hex(_ rgb: Int32) -> String {
        let digits = String(UInt32(bitPattern: rgb), radix: 16)
        return "#" + String(repeating: "0", count: 6 - digits.count) + digits
    }
    /// The colour of a lowercase `#rrggbb`; nil for any other spelling, which keeps its text.
    private static func packed(_ hex: String) -> Int? {
        let bytes = Array(hex.utf8)
        guard bytes.count == 7, bytes[0] == 35 else { return nil }
        var rgb = 0
        for byte in bytes.dropFirst() {
            switch byte {
            case 48...57: rgb = rgb << 4 | Int(byte - 48)
            case 97...102: rgb = rgb << 4 | Int(byte - 87)
            default: return nil
            }
        }
        return rgb
    }

    /// Runs of syntax with any colours, packed when they are plain `#rrggbb`.
    static func syntax(start: Int, end: Int, light: String?, dark: String?) -> MarkitSpan {
        if let light, let dark {
            if let index = palette.firstIndex(where: { $0.light == light && $0.dark == dark }) {
                return syntax(start: start, end: end, palette: index)
            }
            if let light = packed(light), let dark = packed(dark) { return syntax(start: start, end: end, light: light, dark: dark) }
        }
        return MarkitSpan(start: start, end: end, type: .syntax, fields: Fields(light: light, dark: dark))
    }

    // MARK: Decoding

    /// A span from the JSON export's names, whatever its kind.
    init(start: Int, end: Int, kind: String, fields: Fields) {
        let type = Self.types[kind] ?? .unknown
        func numbered(_ number: Int?, _ rest: Fields) -> MarkitSpan {
            guard let number, let small = Int32(exactly: number), fields == rest else {
                return MarkitSpan(start: start, end: end, type: type, fields: fields)
            }
            return MarkitSpan(start: start, end: end, type: type, small: Small(a: small))
        }
        switch type {
        case .unknown:
            var named = fields
            named.kind = kind
            self.init(start: start, end: end, type: .unknown, fields: named)
        case .heading: self = numbered(fields.level, Fields(level: fields.level))
        case .quote, .listItem: self = numbered(fields.depth, Fields(depth: fields.depth))
        case .codeMetadata: self = numbered(fields.diff.map { $0 ? 1 : 0 }, Fields(diff: fields.diff))
        case .syntax where fields == Fields(light: fields.light, dark: fields.dark):
            self = .syntax(start: start, end: end, light: fields.light, dark: fields.dark)
        case .tableCell:
            if let row = fields.row, let column = fields.column, let header = fields.header, let alignment = fields.alignment {
                self = .tableCell(start: start, end: end, row: row, column: column, header: header, alignment: alignment)
            } else {
                self.init(start: start, end: end, type: type, fields: fields)
            }
        default:
            if fields == Fields() { self.init(start: start, end: end, type: type) } else { self.init(start: start, end: end, type: type, fields: fields) }
        }
    }

    private enum Key: String, CodingKey {
        case start, end, kind, level, depth, language, url, file, diff, light, dark, change, tex, raw, display, png, width, height
        case row, column, header, alignment, target, reference_kind, alert, label, number, index, offset, checked, source, tag
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        func text(_ key: Key) throws -> String? { try values.decodeIfPresent(String.self, forKey: key) }
        func number(_ key: Key) throws -> Int? { try values.decodeIfPresent(Int.self, forKey: key) }
        func flag(_ key: Key) throws -> Bool? { try values.decodeIfPresent(Bool.self, forKey: key) }
        var fields = Fields()
        fields.level = try number(.level); fields.depth = try number(.depth); fields.language = try text(.language)
        fields.url = try text(.url); fields.file = try text(.file); fields.diff = try flag(.diff)
        fields.light = try text(.light); fields.dark = try text(.dark); fields.change = try text(.change)
        fields.tex = try text(.tex); fields.raw = try text(.raw); fields.display = try flag(.display)
        fields.png = try text(.png).flatMap { Data(base64Encoded: $0) }
        fields.width = try number(.width); fields.height = try number(.height)
        fields.row = try number(.row); fields.column = try number(.column); fields.header = try flag(.header)
        fields.alignment = try text(.alignment); fields.target = try text(.target); fields.referenceKind = try text(.reference_kind)
        fields.alert = try text(.alert); fields.label = try text(.label); fields.number = try number(.number)
        fields.index = try number(.index); fields.offset = try number(.offset); fields.checked = try flag(.checked)
        fields.source = try text(.source); fields.tag = try text(.tag)
        self.init(start: try values.decode(Int.self, forKey: .start), end: try values.decode(Int.self, forKey: .end),
                  kind: try values.decode(String.self, forKey: .kind), fields: fields)
    }
}
