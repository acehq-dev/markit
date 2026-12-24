import CMarkit
import Foundation

/// Reads MKNP v2 stream patches (docs/binary-transport.md) into the public
/// `MarkitDocument` model without JSON. An open code fence arrives as an
/// extension of the block the stream already holds, so a long live fence
/// costs Rust time and bridge bytes proportional to each append.
enum NativePatchReader {
    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        func word(_ at: Int) throws -> Int {
            guard at >= 0, at <= bytes.count - 4 else { throw MarkitBinaryError.malformed }
            return known(at)
        }
        /// A word inside a part whose size was already checked.
        @inline(__always) func known(_ at: Int) -> Int {
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
    }

    /// Applies one patch to `documents` (the stream's current blocks) and
    /// returns the public patch with the replaced blocks.
    static func apply(_ buffer: MarkitBuffer, to documents: inout [MarkitDocument]) throws -> MarkitPatch {
        defer { markit_buffer_free(buffer) }
        guard buffer.status == 0, let pointer = buffer.data else { throw MarkitError.renderFailed(status: buffer.status) }
        let r = Reader(bytes: UnsafeRawBufferPointer(start: pointer, count: buffer.len))
        guard buffer.len >= 28, Array(r.bytes[0..<4]) == [77, 75, 78, 80] else { throw MarkitBinaryError.malformed }
        guard try r.word(4) == 2 else { throw MarkitBinaryError.unsupportedVersion }
        let replaceFrom = try r.word(8), finalized = try r.word(12) != 0
        let sourceBytes = try r.word(16), parsedBytes = try r.word(20), count = try r.word(24)
        guard replaceFrom <= documents.count else { throw MarkitBinaryError.malformed }
        var at = 28
        var blocks: [MarkitDocument] = []
        blocks.reserveCapacity(count)
        for index in 0..<count {
            let kind = try r.word(at); at += 4
            var header = [Int]()
            if kind == 1 {
                header = try (0..<4).map { try r.word(at + $0 * 4) }; at += 16
            } else if kind != 0 { throw MarkitBinaryError.malformed }
            let length = try r.word(at); at += 4
            guard length <= buffer.len - at else { throw MarkitBinaryError.malformed }
            let part = UnsafeRawBufferPointer(rebasing: r.bytes[at..<(at + length)])
            at += length
            let fresh = try document(part)
            if kind == 0 { blocks.append(fresh); continue }
            let target = replaceFrom + index
            guard target < documents.count else { throw MarkitBinaryError.malformed }
            let old = documents[target]
            let (keepText, head, keepFrom, keepTo) = (header[0], header[1], header[2], header[3])
            let oldUnits = old.text.utf16
            guard keepText <= oldUnits.count, head <= fresh.spans.count,
                  keepFrom <= keepTo, keepTo <= old.spans.count,
                  let kept = String(oldUnits.prefix(keepText)) else { throw MarkitBinaryError.malformed }
            var spans = Array(fresh.spans[..<head])
            spans.reserveCapacity(fresh.spans.count + keepTo - keepFrom)
            spans.append(contentsOf: old.spans[keepFrom..<keepTo])
            spans.append(contentsOf: fresh.spans[head...])
            blocks.append(MarkitDocument(version: fresh.version, text: kept + fresh.text, spans: spans, blocks: fresh.blocks))
        }
        guard at == buffer.len else { throw MarkitBinaryError.malformed }
        documents.removeSubrange(replaceFrom..<documents.count)
        documents.append(contentsOf: blocks)
        return MarkitPatch(replace_from: replaceFrom, blocks: blocks.map { MarkitPatch.Block(document: $0) },
                           finalized: finalized, source_bytes: sourceBytes, parsed_bytes: parsedBytes)
    }

    /// One MKBP v1 document. Same field values as the JSON export, with math
    /// images as bytes.
    static func document(_ bytes: UnsafeRawBufferPointer) throws -> MarkitDocument {
        let r = Reader(bytes: bytes)
        guard bytes.count >= 32, Array(bytes[0..<4]) == [77, 75, 66, 80] else { throw MarkitBinaryError.malformed }
        guard try r.word(4) == 1 else { throw MarkitBinaryError.unsupportedVersion }
        let version = try r.word(8), textLength = try r.word(12), spanCount = try r.word(16)
        let blockCount = try r.word(20), entries = try r.word(24), blobLength = try r.word(28)
        let spansAt = 32 + textLength, blocksAt = spansAt + spanCount * 40
        let tableAt = blocksAt + blockCount * 12, blobsAt = tableAt + entries * 8
        guard textLength <= bytes.count, spanCount <= bytes.count / 40, blockCount <= bytes.count / 12,
              entries <= bytes.count / 8, blobsAt <= bytes.count, blobLength == bytes.count - blobsAt else {
            throw MarkitBinaryError.malformed
        }
        func blob(_ id: Int) throws -> UnsafeRawBufferPointer {
            guard id < entries else { throw MarkitBinaryError.malformed }
            let offset = try r.word(tableAt + id * 8), length = try r.word(tableAt + id * 8 + 4)
            guard offset <= blobLength, length <= blobLength - offset else { throw MarkitBinaryError.malformed }
            return UnsafeRawBufferPointer(rebasing: bytes[(blobsAt + offset)..<(blobsAt + offset + length)])
        }
        func string(_ id: Int) throws -> String { String(decoding: try blob(id), as: UTF8.self) }
        let text = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[32..<spansAt]), as: UTF8.self)
        var spans: [MarkitSpan] = []
        spans.reserveCapacity(spanCount)
        for i in 0..<spanCount {
            let at = spansAt + i * 40
            let start = r.known(at), end = r.known(at + 4)
            func a(_ index: Int) -> Int { r.known(at + 12 + index * 4) }
            func add(_ type: MarkitSpan.Tag, _ set: (inout MarkitSpan.Fields) throws -> Void) rethrows {
                var fields = MarkitSpan.Fields()
                try set(&fields)
                spans.append(MarkitSpan(start: start, end: end, type: type, fields: fields))
            }
            func number(_ type: MarkitSpan.Tag, _ value: Int) {
                spans.append(MarkitSpan(start: start, end: end, type: type, small: .init(a: Int32(clamping: value))))
            }
            switch r.known(at + 8) {
            case 1: number(.heading, a(0))
            case 2: number(.paragraph, 0)
            case 3: number(.strong, 0)
            case 4: number(.emphasis, 0)
            case 5: number(.strikethrough, 0)
            case 6: number(.code, 0)
            case 7: try add(.codeBlock) { $0.language = try string(a(0)) }
            case 8: try add(.link) { $0.url = try string(a(0)) }
            case 9: try add(.image) { $0.url = try string(a(0)) }
            case 10: number(.quote, a(0))
            case 11: number(.listItem, a(0))
            case 12: number(.table, 0)
            case 13: number(.tableHeader, 0)
            case 14: number(.rule, 0)
            case 15: try add(.reference) { $0.referenceKind = try string(a(0)); $0.target = try string(a(1)) }
            case 16:
                if a(0) == Int(UInt32.max) { number(.codeMetadata, a(1) != 0 ? 1 : 0) } else {
                    try add(.codeMetadata) { $0.file = try string(a(0)); $0.diff = a(1) != 0 }
                }
            case 17:
                guard a(0) < MarkitSpan.palette.count else { throw MarkitBinaryError.malformed }
                spans.append(.syntax(start: start, end: end, palette: a(0)))
            case 18: try add(.diff) { $0.change = try string(a(0)) }
            case 19:
                try add(.math) {
                    $0.tex = try string(a(0)); $0.raw = try string(a(1)); $0.display = a(2) != 0
                    $0.png = Data(try blob(a(3))); $0.width = a(4); $0.height = a(5); $0.drop = a(6)
                }
            case 20: spans.append(.tableCell(start: start, end: end, row: a(0), column: a(1), header: a(2) != 0, alignment: try string(a(3))))
            case 21: spans.append(.syntax(start: start, end: end, light: a(0), dark: a(1)))
            case 22: spans.append(.syntax(start: start, end: end, light: try string(a(0)), dark: try string(a(1))))
            case 23: try add(.alert) { $0.alert = try string(a(0)) }
            case 24: try add(.footnoteReference) { $0.label = try string(a(0)); $0.number = a(1) }
            case 25: try add(.footnoteDefinition) { $0.label = try string(a(0)); $0.number = a(1) }
            case 26: try add(.task) { $0.index = a(0); $0.offset = a(1); $0.checked = a(2) != 0 }
            case 27: try add(.diagram) { $0.language = try string(a(0)); $0.source = try string(a(1)) }
            case 28: try add(.video) { $0.url = try string(a(0)) }
            case 29: try add(.html) { $0.tag = try string(a(0)) }
            case 30: try add(.darkImage) { $0.url = try string(a(0)) }
            default: throw MarkitBinaryError.malformed
            }
        }
        var blocks: [MarkitBlock] = []
        blocks.reserveCapacity(blockCount)
        for i in 0..<blockCount {
            let at = blocksAt + i * 12
            blocks.append(MarkitBlock(start: try r.word(at), end: try r.word(at + 4), kind: try string(try r.word(at + 8))))
        }
        return MarkitDocument(version: version, text: text, spans: spans, blocks: blocks)
    }
}
