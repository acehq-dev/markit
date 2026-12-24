#if canImport(UIKit)
import CoreText
import UIKit

/// Text ready to be drawn: every glyph with its place, and the shapes behind
/// them. Drawing one asks nothing of a layout, and as it never changes any
/// thread may hold it. Places are in points from the top left.
final class Drawing: @unchecked Sendable {
    struct Run { let font: UIFont; let color: UIColor; let glyphs: Range<Int> }
    /// One that `spreads` goes from edge to edge of whatever shows the drawing; one `over` lies on the text.
    struct Fill { let rect: CGRect; let color: UIColor; var radius: CGFloat = 0; var over = false; var spreads = false }
    struct Picture { let image: UIImage; let rect: CGRect }

    let glyphs: [CGGlyph]
    /// Baseline starts, with y pointing up, as Core Text takes them.
    let places: [CGPoint]
    let runs: [Run]
    let fills: [Fill]
    let pictures: [Picture]
    /// Right edge of the text.
    let width: CGFloat
    /// Something in it reaches the far edge.
    let spreads: Bool

    fileprivate init(_ sketch: Sketch) {
        glyphs = sketch.glyphs; places = sketch.places; runs = sketch.runs
        fills = sketch.fills; pictures = sketch.pictures; width = sketch.width
        spreads = sketch.fills.contains(where: \.spreads)
    }

    /// `left` is the inset of the text; what spreads ignores it. Without `words` only the shapes are drawn.
    func draw(in context: CGContext, width: CGFloat, left: CGFloat, words: Bool) {
        for fill in fills where !fill.over { draw(fill, in: context, width: width, left: left) }
        guard words else { return }
        if left != 0 { context.saveGState(); context.translateBy(x: left, y: 0) }
        context.textMatrix = Self.upright
        glyphs.withUnsafeBufferPointer { glyphs in
            places.withUnsafeBufferPointer { places in
                guard let glyph = glyphs.baseAddress, let place = places.baseAddress else { return }
                var color: UIColor?
                for run in runs {
                    if color != run.color { run.color.setFill(); color = run.color }
                    CTFontDrawGlyphs(run.font as CTFont, glyph + run.glyphs.lowerBound, place + run.glyphs.lowerBound, run.glyphs.count, context)
                }
            }
        }
        for picture in pictures { picture.image.draw(in: picture.rect) }
        if left != 0 { context.restoreGState() }
        for fill in fills where fill.over { draw(fill, in: context, width: width, left: left) }
    }

    private static let upright = CGAffineTransform(scaleX: 1, y: -1)

    private func draw(_ fill: Fill, in context: CGContext, width: CGFloat, left: CGFloat) {
        fill.color.setFill()
        let rect = fill.spreads ? CGRect(x: 0, y: fill.rect.minY, width: width, height: fill.rect.height) : fill.rect.offsetBy(dx: left, dy: 0)
        if fill.radius > 0 { UIBezierPath(roundedRect: rect, cornerRadius: fill.radius).fill() } else { context.fill(rect) }
    }
}

/// A `Drawing` being put together.
struct Sketch {
    fileprivate var glyphs: [CGGlyph] = []
    fileprivate var places: [CGPoint] = []
    fileprivate var runs: [Drawing.Run] = []
    fileprivate var fills: [Drawing.Fill] = []
    fileprivate var pictures: [Drawing.Picture] = []
    fileprivate var width: CGFloat = 0

    mutating func fill(_ rect: CGRect, _ color: UIColor, radius: CGFloat = 0, over: Bool = false) {
        fills.append(.init(rect: rect, color: color, radius: radius, over: over))
        width = max(width, rect.maxX)
    }
    /// A band across whatever shows the drawing.
    mutating func band(from top: CGFloat, to bottom: CGFloat, _ color: UIColor) {
        fills.append(.init(rect: CGRect(x: 0, y: top, width: 0, height: bottom - top), color: color, spreads: true))
    }
    mutating func picture(_ image: UIImage, _ rect: CGRect) {
        pictures.append(.init(image: image, rect: rect))
        width = max(width, rect.maxX)
    }
    mutating func reach(_ right: CGFloat) { width = max(width, right) }

    fileprivate mutating func run(_ glyphs: UnsafeBufferPointer<CGGlyph>, _ places: UnsafeBufferPointer<CGPoint>, font: UIFont, color: UIColor, shift: CGPoint) {
        let first = self.glyphs.count
        self.glyphs.append(contentsOf: glyphs)
        for place in places { self.places.append(CGPoint(x: place.x + shift.x, y: -(place.y + shift.y))) }
        if let last = runs.last, last.font === font, last.color === color {
            runs[runs.count - 1] = .init(font: font, color: color, glyphs: last.glyphs.lowerBound..<self.glyphs.count)
        } else {
            runs.append(.init(font: font, color: color, glyphs: first..<self.glyphs.count))
        }
    }

    mutating func add(_ drawing: Drawing, at origin: CGPoint) {
        let first = glyphs.count
        glyphs.append(contentsOf: drawing.glyphs)
        for place in drawing.places { places.append(CGPoint(x: place.x + origin.x, y: place.y - origin.y)) }
        for run in drawing.runs { runs.append(.init(font: run.font, color: run.color, glyphs: (run.glyphs.lowerBound + first)..<(run.glyphs.upperBound + first))) }
        for fill in drawing.fills { fills.append(.init(rect: fill.rect.offsetBy(dx: origin.x, dy: origin.y), color: fill.color, radius: fill.radius, over: fill.over, spreads: fill.spreads)) }
        for picture in drawing.pictures { pictures.append(.init(image: picture.image, rect: picture.rect.offsetBy(dx: origin.x, dy: origin.y))) }
        width = max(width, drawing.width + origin.x)
    }

    func finish() -> Drawing { Drawing(self) }
}

/// Lays text out with TextKit and hands over what it would have drawn.
final class RecordingLayout: NSLayoutManager {
    private var sketch: Sketch?
    private var shift = CGPoint.zero
    private var fallback = UIColor.label

    /// TextKit wants somewhere to draw; nothing is drawn there.
    private static func nowhere() -> CGContext? {
        CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    private lazy var context = Self.nowhere()

    /// Adds the text of `glyphs`, moved by `shift`, with its lines and pictures but without what is behind it.
    func record(_ glyphs: NSRange, in container: NSTextContainer, shift: CGPoint, into sketch: inout Sketch) {
        guard glyphs.length > 0, let context, let storage = textStorage else { return }
        self.sketch = sketch; self.shift = shift
        UIGraphicsPushContext(context)
        drawGlyphs(forGlyphRange: glyphs, at: .zero)
        UIGraphicsPopContext()
        sketch = self.sketch ?? sketch
        self.sketch = nil
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
            guard let attachment = value as? NSTextAttachment, let image = attachment.image else { return }
            let glyph = glyphIndexForCharacter(at: range.location), size = attachmentSize(forGlyphAt: glyph)
            guard size.width > 0, size.height > 0 else { return }
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), place = location(forGlyphAt: glyph)
            sketch.picture(image, CGRect(x: line.minX + place.x + shift.x, y: line.minY + place.y - size.height + shift.y, width: size.width, height: size.height))
        }
        for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {
            storage.enumerateAttribute(key, in: characters) { value, range, _ in
                guard (value as? NSNumber)?.intValue ?? 0 != 0 else { return }
                rule(key, range, in: container, shift: shift, into: &sketch)
            }
        }
    }

    /// A line under or through the text of `characters`.
    private func rule(_ key: NSAttributedString.Key, _ characters: NSRange, in container: NSTextContainer, shift: CGPoint, into sketch: inout Sketch) {
        guard let storage = textStorage else { return }
        storage.enumerateAttribute(.font, in: characters) { value, range, _ in
            guard let font = value as? UIFont else { return }
            let color = storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? UIColor ?? fallback
            let thickness = max(1, CTFontGetUnderlineThickness(font as CTFont))
            for part in parts(of: range, in: container) {
                let y = key == .underlineStyle ? part.baseline - CTFontGetUnderlinePosition(font as CTFont) : part.baseline - font.xHeight / 2
                sketch.fill(CGRect(x: part.left + shift.x, y: y - thickness / 2 + shift.y, width: part.right - part.left, height: thickness),
                            color, over: key == .strikethroughStyle)
            }
        }
    }

    struct Part { let left: CGFloat; let right: CGFloat; let baseline: CGFloat; let line: CGRect }

    /// Where the text of `characters` is, line by line, without the spaces at the ends of lines.
    func parts(of characters: NSRange, in container: NSTextContainer) -> [Part] {
        let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var parts: [Part] = []
        enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, all, _ in
            let here = NSIntersectionRange(all, glyphs)
            guard here.length > 0 else { return }
            let baseline = line.minY + self.baseline(of: here)
            // The bounding rect would be loose wherever the text also runs right to left.
            self.enumerateEnclosingRects(forGlyphRange: here, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                let left = max(rect.minX, used.minX), right = min(rect.maxX, used.maxX)
                if right > left { parts.append(Part(left: left, right: right, baseline: baseline, line: line)) }
            }
        }
        return parts
    }

    /// The baseline of the first character that sits on it.
    private func baseline(of glyphs: NSRange) -> CGFloat {
        let index = characterIndexForGlyph(at: glyphs.location)
        let raised = textStorage?.attribute(.baselineOffset, at: index, effectiveRange: nil) as? NSNumber
        return location(forGlyphAt: glyphs.location).y + CGFloat(raised?.doubleValue ?? 0)
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count: Int, font: UIFont, textMatrix: CGAffineTransform,
                               attributes: [NSAttributedString.Key: Any] = [:], in context: CGContext) {
        sketch?.run(UnsafeBufferPointer(start: glyphs, count: count), UnsafeBufferPointer(start: positions, count: count), font: font,
                    color: attributes[.foregroundColor] as? UIColor ?? fallback, shift: shift)
    }
}
#endif
