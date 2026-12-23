import Foundation

/// Where a block's look starts to differ between two renders. While an answer
/// streams, nearly every update only adds to the end of its last block, so a
/// view restyles and lays out again from this point instead of from the top.
enum BlockChange {
    /// UTF-16 offset, from the start of the block, of the first paragraph that
    /// changed: the block's old length when text was only added after it, and
    /// nil when nothing changed at all.
    static func start(from old: MarkitDocument, _ oldRange: NSRange, to new: MarkitDocument, _ newRange: NSRange) -> Int? {
        let same = commonLength(old.text, oldRange, new.text, newRange)
        var change = same
        if let styled = styleChange(old.spans, oldRange, new.spans, newRange) { change = min(change, styled) }
        if change >= oldRange.length, change >= newRange.length { return nil }
        // Paragraph styles belong to whole paragraphs, so back up to where this one starts.
        guard change > 0 else { return 0 }
        let text = new.text as NSString
        let newline = text.range(of: "\n", options: [.backwards, .literal], range: NSRange(location: newRange.location, length: min(change, newRange.length)))
        return newline.location == NSNotFound ? 0 : NSMaxRange(newline) - newRange.location
    }

    /// First offset whose spans differ, or nil. Spans that only grew with the
    /// block (a list item, the code block itself) change nothing before the growth.
    private static func styleChange(_ old: [MarkitSpan], _ oldRange: NSRange, _ new: [MarkitSpan], _ newRange: NSRange) -> Int? {
        var change = Int.max
        old.withUnsafeBufferPointer { old in
            new.withUnsafeBufferPointer { new in
                var i = 0, j = 0
                while true {
                    while i < old.count, !old[i].touches(oldRange) { i += 1 }
                    while j < new.count, !new[j].touches(newRange) { j += 1 }
                    if i == old.count, j == new.count { return }
                    if i < old.count, j < new.count, old[i].start - oldRange.location == new[j].start - newRange.location,
                       old[i].looksLike(new[j]) {
                        let oldEnd = min(old[i].end - oldRange.location, oldRange.length)
                        let newEnd = min(new[j].end - newRange.location, newRange.length)
                        if oldEnd != newEnd { change = min(change, oldEnd, newEnd) }
                        i += 1; j += 1
                        continue
                    }
                    // The lists no longer line up; the earliest of what is left is where they part.
                    for span in old[i...] where span.touches(oldRange) { change = min(change, max(0, span.start - oldRange.location)) }
                    for span in new[j...] where span.touches(newRange) { change = min(change, max(0, span.start - newRange.location)) }
                    return
                }
            }
        }
        return change == .max ? nil : change
    }

    /// UTF-16 length both ranges share from their starts.
    static func commonLength(_ old: String, _ oldRange: NSRange, _ new: String, _ newRange: NSRange) -> Int {
        guard oldRange.length > 0, newRange.length > 0 else { return 0 }
        let a = old.utf8[bounds(oldRange, in: old)], b = new.utf8[bounds(newRange, in: new)]
        let units = a.withContiguousStorageIfAvailable { a in b.withContiguousStorageIfAvailable { b in shared(a, b) } } ?? nil
        if let units { return units }
        return zip(old.utf16[bounds(oldRange, in: old)], new.utf16[bounds(newRange, in: new)]).prefix { $0 == $1 }.count
    }

    private static func bounds(_ range: NSRange, in text: String) -> Range<String.Index> {
        let start = text.utf16.index(text.startIndex, offsetBy: range.location)
        return start..<text.utf16.index(start, offsetBy: range.length)
    }

    private static func shared(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
        let count = min(a.count, b.count)
        guard count > 0, let left = UnsafeRawPointer(a.baseAddress), let right = UnsafeRawPointer(b.baseAddress) else { return 0 }
        var at = 0
        while at + 8 <= count, left.loadUnaligned(fromByteOffset: at, as: UInt64.self) == right.loadUnaligned(fromByteOffset: at, as: UInt64.self) { at += 8 }
        while at < count, a[at] == b[at] { at += 1 }
        // Not inside a character.
        while at > 0, at < count, a[at] & 0xc0 == 0x80 { at -= 1 }
        var units = 0
        for byte in a[..<at] where byte & 0xc0 != 0x80 { units += byte >= 0xf0 ? 2 : 1 }
        return units
    }
}

extension MarkitSpan {
    /// Whether any of the span's text is in `range`.
    @inline(__always) func touches(_ range: NSRange) -> Bool {
        min(end, range.location + range.length) > max(start, range.location)
    }
}
