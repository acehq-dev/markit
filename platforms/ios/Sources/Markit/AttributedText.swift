#if canImport(UIKit)
import UIKit

extension NSAttributedString.Key {
    /// Original source (for example TeX with delimiters) of an attachment run.
    public static var markitRaw: NSAttributedString.Key { NSAttributedString.Key("dev.markit.raw") }
    /// Target of an app reference run (file, thread, PR...).
    public static var markitReference: NSAttributedString.Key { NSAttributedString.Key("dev.markit.reference") }
    /// Kind of an app reference run.
    public static var markitReferenceKind: NSAttributedString.Key { NSAttributedString.Key("dev.markit.reference.kind") }
    /// GitHub flavour: the alert kind (`note`, `warning`, ...) over an alert.
    public static var markitAlert: NSAttributedString.Key { NSAttributedString.Key("dev.markit.alert") }
    /// GitHub flavour, on a task box glyph that the host can tick: its
    /// source offset (NSNumber); `markitTaskIndex` and `markitTaskChecked` go with it.
    static var markitTaskOffset: NSAttributedString.Key { NSAttributedString.Key("dev.markit.task.offset") }
    static var markitTaskIndex: NSAttributedString.Key { NSAttributedString.Key("dev.markit.task.index") }
    static var markitTaskChecked: NSAttributedString.Key { NSAttributedString.Key("dev.markit.task.checked") }
}

extension MarkitTask {
    /// The tapped task that `attributes` (a task glyph's) asks for, ticking or clearing it.
    init?(toggling attributes: [NSAttributedString.Key: Any]) {
        guard let offset = attributes[.markitTaskOffset] as? NSNumber else { return nil }
        let index = (attributes[.markitTaskIndex] as? NSNumber)?.intValue ?? 0
        let checked = (attributes[.markitTaskChecked] as? NSNumber)?.boolValue ?? false
        self.init(index: index, offset: offset.intValue, checked: !checked)
    }
}
extension UIColor {
    convenience init(markitHex value: String) {
        let rgb = UInt32(value.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

/// Turns document ranges into attributed text with one theme and trait
/// collection. Unknown span kinds keep their text with body styling, so new
/// renderer features never fail to display.
struct MarkitStyler {
    let theme: MarkitTheme
    /// Nil resolves fonts for the current content size and uses dynamic colours.
    let traits: UITraitCollection?
    /// Diff lines tint the glyph background. Views that draw full-width bands turn this off.
    var diffBackgrounds = true
    /// GitHub task glyphs become tappable links (the host set `onTask`).
    var tasksEnabled = false
    /// Later lines of a list item start under its first word, however wide its marker is.
    var hangsLists = false
    let body: UIFont
    let monospace: UIFont
    let table: UIFont
    private let palette: [UIColor]

    init(theme: MarkitTheme, traits: UITraitCollection?) {
        self.theme = theme
        self.traits = traits
        body = theme.bodyFont.font(compatibleWith: traits)
        monospace = theme.monospaceFont.font(compatibleWith: traits)
        table = theme.tableFont.font(compatibleWith: traits)
        palette = theme.syntaxPalette.map { $0.color(for: traits?.userInterfaceStyle) }
    }

    func attributed(_ document: MarkitDocument, range: NSRange) -> NSAttributedString {
        let safeRange = NSIntersectionRange(range, NSRange(location: 0, length: (document.text as NSString).length))
        return attributed(document, range: safeRange, spans: document.spans.filter { $0.touches(safeRange) })
    }

    /// `range` styled by `spans`, which are the document's spans that touch it, in order.
    func attributed(_ document: MarkitDocument, range safeRange: NSRange, spans: [MarkitSpan]) -> NSAttributedString {
        let source = document.text as NSString
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = theme.lineSpacing
        paragraph.paragraphSpacing = theme.paragraphSpacing
        let output = NSMutableAttributedString(string: source.substring(with: safeRange),
                                               attributes: [.font: body, .foregroundColor: theme.textColor, .paragraphStyle: paragraph])
        func local(_ span: MarkitSpan) -> NSRange {
            let clipped = NSIntersectionRange(span.range, safeRange)
            return NSRange(location: clipped.location - safeRange.location, length: clipped.length)
        }
        output.beginEditing()
        defer { output.endEditing() }
        var later: [MarkitSpan] = []
        for span in spans {
            apply(span, to: output, at: local(span), startsHere: span.start >= safeRange.location)
            switch span.type {
            case .alert, .footnoteReference, .html, .strong, .emphasis, .tableHeader: later.append(span)
            default: break
            }
        }
        guard !later.isEmpty else { return output }
        // An alert's title line takes its accent over the quote's colour; only where the alert starts.
        for span in later where span.type == .alert && span.start >= safeRange.location {
            alertTitle(span, in: output, at: local(span))
        }
        // Superscripts shrink whatever font their run ended up with.
        for span in later where span.type == .footnoteReference || (span.type == .html && (span.tag == "sup" || span.tag == "sub")) {
            shift(local(span), in: output, up: span.tag != "sub")
        }
        // Font traits compose after base fonts, regardless of equal span boundaries.
        // Bold first: it may name another face, which would lose a slant.
        let strong = later.filter { $0.type == .strong || $0.type == .tableHeader }
        for span in strong + later.filter({ $0.type == .emphasis }) {
            let trait: UIFontDescriptor.SymbolicTraits = span.type == .emphasis ? .traitItalic : .traitBold
            let fallback = body
            output.enumerateAttribute(.font, in: local(span)) { value, subrange, _ in
                let font = value as? UIFont ?? fallback
                let bold = trait == .traitBold ? theme.boldFaces[font.fontName].flatMap { UIFont(name: $0, size: font.pointSize) } : nil
                output.addAttribute(.font, value: bold ?? Self.fonts.font(font, adding: trait), range: subrange)
            }
        }
        return output
    }

    /// Fonts with traits added. Making one asks CoreText to match a font, which costs more than styling a paragraph.
    private static let fonts = TraitFonts()

    private func apply(_ span: MarkitSpan, to output: NSMutableAttributedString, at local: NSRange, startsHere: Bool) {
        switch span.type {
        case .heading:
            let level = span.level ?? 1
            output.addAttribute(.font, value: theme.headingFont(level: level).font(compatibleWith: traits), range: local)
            output.addAttribute(.accessibilityTextHeadingLevel, value: NSNumber(value: level), range: local)
        case .code, .codeBlock:
            output.addAttribute(.font, value: monospace, range: local)
            if span.type == .code { output.addAttribute(.backgroundColor, value: theme.inlineCodeBackground, range: local) }
        case .table:
            output.addAttribute(.font, value: table, range: local)
        case .syntax:
            output.addAttribute(.foregroundColor, value: syntaxColor(span), range: local)
        case .strikethrough:
            output.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: local)
        case .link:
            if let url = span.url.flatMap(URL.init(string:)) {
                output.addAttribute(.link, value: url, range: local)
                if let color = theme.linkColor { output.addAttribute(.foregroundColor, value: color, range: local) }
            }
        case .reference:
            let reference = MarkitReference(kind: span.reference_kind ?? "file", target: span.target ?? "")
            output.addAttributes([.link: reference.url, .markitReference: reference.target, .markitReferenceKind: reference.kind], range: local)
            if let color = theme.linkColor { output.addAttribute(.foregroundColor, value: color, range: local) }
        case .quote, .listItem:
            indent(span, in: output, at: local)
            if hangsLists, span.type == .listItem, startsHere { hang(in: output, at: local) }
        case .diff:
            guard diffBackgrounds, let color = diffColor(span) else { return }
            output.addAttribute(.backgroundColor, value: color, range: local)
        case .math:
            attachMath(span, to: output, at: local)
        case .alert:
            if let kind = span.alert { output.addAttribute(.markitAlert, value: kind, range: local) }
        case .footnoteReference:
            // A reference of kind `footnote`: hosts get it through `onReference`.
            let reference = MarkitReference(kind: "footnote", target: span.label ?? String(span.number ?? 0))
            output.addAttributes([.link: reference.url, .markitReference: reference.target, .markitReferenceKind: reference.kind], range: local)
            if let color = theme.linkColor { output.addAttribute(.foregroundColor, value: color, range: local) }
        case .footnoteDefinition:
            output.addAttributes([.font: theme.footnoteFont.font(compatibleWith: traits), .foregroundColor: theme.secondaryTextColor], range: local)
        case .task:
            if startsHere { task(span, in: output, at: local) }
        case .html:
            if span.tag == "u" || span.tag == "ins" { output.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: local) }
        default:
            // Unknown and structural kinds (paragraph, rule, table_cell, image...) keep body text.
            break
        }
    }

    /// The title line (the alert's first line) takes the alert's accent.
    private func alertTitle(_ span: MarkitSpan, in output: NSMutableAttributedString, at local: NSRange) {
        guard let color = span.alert.flatMap({ theme.alertColor(for: $0) }) else { return }
        let text = output.string as NSString
        let newline = text.range(of: "\n", options: .literal, range: local)
        let title = newline.location == NSNotFound ? local : NSRange(location: local.location, length: newline.location - local.location)
        output.addAttribute(.foregroundColor, value: color, range: title)
    }

    /// The box glyph (the span's first character). Tappable only when the host ticks boxes.
    private func task(_ span: MarkitSpan, in output: NSMutableAttributedString, at local: NSRange) {
        guard local.length > 0 else { return }
        let glyph = (output.string as NSString).rangeOfComposedCharacterSequence(at: local.location)
        guard tasksEnabled, let offset = span.offset,
              let url = URL(string: "markit-task://toggle/\(span.index ?? 0)") else {
            output.addAttribute(.foregroundColor, value: theme.secondaryTextColor, range: glyph)
            return
        }
        output.addAttributes([
            .link: url,
            .markitTaskOffset: NSNumber(value: offset),
            .markitTaskIndex: NSNumber(value: span.index ?? 0),
            .markitTaskChecked: NSNumber(value: span.checked ?? false),
        ], range: glyph)
    }

    /// Raises (or lowers) a run as a smaller superscript (or subscript).
    private func shift(_ local: NSRange, in output: NSMutableAttributedString, up: Bool) {
        let fallback = body
        output.enumerateAttribute(.font, in: local) { value, subrange, _ in
            let font = value as? UIFont ?? fallback
            output.addAttributes([
                .font: font.withSize(font.pointSize * 0.75),
                .baselineOffset: font.pointSize * (up ? 0.35 : -0.15),
            ], range: subrange)
        }
    }

    private func indent(_ span: MarkitSpan, in output: NSMutableAttributedString, at local: NSRange) {
        let quote = span.type == .quote
        let indent = CGFloat(span.depth ?? 1) * (quote ? theme.quoteIndent : theme.listIndent)
        let firstLine = quote ? indent : indent - theme.listMarkerWidth
        output.enumerateAttribute(.paragraphStyle, in: local) { value, subrange, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.headIndent = max(style.headIndent, indent)
            style.firstLineHeadIndent = max(style.firstLineHeadIndent, firstLine)
            output.addAttribute(.paragraphStyle, value: style, range: subrange)
        }
        if quote { output.addAttribute(.foregroundColor, value: theme.secondaryTextColor, range: local) }
    }

    private func hang(in output: NSMutableAttributedString, at local: NSRange) {
        guard local.length > 0 else { return }
        let text = output.string as NSString
        let line = NSIntersectionRange(text.lineRange(for: NSRange(location: local.location, length: 0)), local)
        let space = CharacterSet(charactersIn: " ")
        let word = text.rangeOfCharacter(from: space.inverted, range: line)
        guard word.location != NSNotFound else { return }
        let gap = text.rangeOfCharacter(from: space, range: NSRange(location: word.location, length: NSMaxRange(line) - word.location))
        guard gap.location != NSNotFound,
              let style = (output.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        let marker = text.substring(with: NSRange(location: line.location, length: NSMaxRange(gap) - line.location)) as NSString
        style.headIndent = max(style.headIndent, style.firstLineHeadIndent + ceil(marker.size(withAttributes: [.font: body]).width))
        output.addAttribute(.paragraphStyle, value: style, range: line)
    }

    /// Lines of code, coloured by `marks`: the syntax spans that touch them, in order.
    /// Every line is `height` tall, whichever fonts its characters need.
    func code(_ text: NSString, range: NSRange, marks: ArraySlice<MarkitSpan>, height: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        paragraph.lineSpacing = theme.codeLineSpacing
        paragraph.alignment = .left
        paragraph.baseWritingDirection = .leftToRight
        let output = NSMutableAttributedString(string: text.substring(with: range),
                                               attributes: [.font: monospace, .foregroundColor: theme.textColor, .paragraphStyle: paragraph])
        for span in marks {
            let shown = NSIntersectionRange(span.range, range)
            guard shown.length > 0 else { continue }
            output.addAttribute(.foregroundColor, value: syntaxColor(span), range: NSRange(location: shown.location - range.location, length: shown.length))
        }
        return output
    }

    func diffColor(_ span: MarkitSpan) -> UIColor? {
        switch span.change {
        case "addition": return theme.diffAddition
        case "deletion": return theme.diffDeletion
        default: return nil
        }
    }

    private func syntaxColor(_ span: MarkitSpan) -> UIColor {
        if let index = span.paletteIndex ?? span.light.flatMap({ light in
            MarkitSpan.palette.firstIndex { $0.light == light && (span.dark == nil || span.dark == $0.dark) }
        }), index < palette.count { return palette[index] }
        let light = span.light.map { UIColor(markitHex: $0) } ?? theme.syntaxFallback.light
        let dark = span.dark.map { UIColor(markitHex: $0) } ?? theme.syntaxFallback.dark
        return MarkitColorPair(light: light, dark: dark).color(for: traits?.userInterfaceStyle)
    }

    private func attachMath(_ span: MarkitSpan, to output: NSMutableAttributedString, at local: NSRange) {
        // The source travels with the run even when no image is drawn, for copy and plain-text hosts.
        output.addAttribute(.markitRaw, value: span.raw ?? span.tex ?? "", range: local)
        guard local.length == 1, let data = span.pngData else { return }
        let ink = traits.flatMap { $0.userInterfaceStyle == .unspecified ? nil : theme.textColor.resolvedColor(with: $0) } ?? theme.textColor
        guard let image = MathImages.shared.image(data, ink: ink) else { return }
        let attachment = NSTextAttachment()
        attachment.image = image
        let scale = body.pointSize / 16
        let width = CGFloat(span.width ?? 0) / 2 * scale, height = CGFloat(span.height ?? 0) / 2 * scale
        let fit = min(1, theme.maxAttachmentWidth / max(1, width))
        attachment.bounds = CGRect(x: 0, y: -CGFloat(span.drop ?? 8) / 2 * scale * fit, width: width * fit, height: height * fit)
        output.addAttribute(.attachment, value: attachment, range: local)
    }
}

/// Decoded formula images, so an update to a paragraph does not decode its formulas again.
private final class MathImages: @unchecked Sendable {
    static let shared = MathImages()
    private final class Key: NSObject {
        let data: Data, ink: UIColor
        init(_ data: Data, _ ink: UIColor) { self.data = data; self.ink = ink }
        override var hash: Int { data.hashValue ^ ink.hash }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key).map { $0.data == data && $0.ink == ink } ?? false }
    }
    // NSCache is safe to use from any thread.
    private let images = NSCache<Key, UIImage>()
    private init() { images.totalCostLimit = 4 * 1024 * 1024 }

    func image(_ data: Data, ink: UIColor) -> UIImage? {
        let key = Key(data, ink)
        if let kept = images.object(forKey: key) { return kept }
        guard let image = UIImage(data: data)?.withTintColor(ink, renderingMode: .alwaysOriginal) else { return nil }
        images.setObject(image, forKey: key, cost: data.count + Int(image.size.width * image.size.height) * 4)
        return image
    }
}

/// Fonts made by adding a trait to another font.
private final class TraitFonts: @unchecked Sendable {
    private final class Key: NSObject {
        let font: UIFont, trait: UInt32
        init(_ font: UIFont, _ trait: UInt32) { self.font = font; self.trait = trait }
        override var hash: Int { font.hash ^ Int(trait) }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key).map { $0.trait == trait && $0.font == font } ?? false }
    }
    private let fonts = NSCache<Key, UIFont>()
    private static let slant = CGAffineTransform(a: 1, b: 0, c: tan(12 * .pi / 180), d: 1, tx: 0, ty: 0)

    /// `font` itself when it has no bold face; slanted when it has no italic one.
    func font(_ font: UIFont, adding trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        let key = Key(font, trait.rawValue)
        if let kept = fonts.object(forKey: key) { return kept }
        var made = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait))
            .map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
        if trait == .traitItalic, !made.fontDescriptor.symbolicTraits.contains(.traitItalic) {
            made = UIFont(descriptor: font.fontDescriptor.withMatrix(Self.slant), size: font.pointSize)
        }
        fonts.setObject(made, forKey: key)
        return made
    }
}
#endif
