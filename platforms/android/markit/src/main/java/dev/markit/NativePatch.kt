package dev.markit

import android.util.Base64
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Reader for MKNP v2 stream patches and their MKBP v1 documents (docs/binary-transport.md). */
internal object NativePatchReader {
    /** The renderer's eight syntax classes. Runs of one class share its fields. */
    val palette = listOf(
        "#24292f" to "#c9d1d9", "#6e7781" to "#8b949e", "#0a3069" to "#a5d6ff", "#0550ae" to "#79c0ff",
        "#cf222e" to "#ff7b72", "#8250df" to "#d2a8ff", "#953800" to "#ffa657", "#116329" to "#7ee787",
    ).map { (light, dark) -> mapOf<String, Any>("light" to light, "dark" to dark) }

    private fun word(buffer: ByteBuffer, at: Int): Int {
        val value = buffer.getInt(at).toLong() and 0xffffffffL
        require(value <= Int.MAX_VALUE) { "Malformed Markit patch" }
        return value.toInt()
    }

    /** Applies one patch to [documents], the stream's current blocks. */
    fun apply(bytes: ByteArray, documents: MutableList<MarkitDocument>): MarkitPatch {
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        require(bytes.size >= 28 && bytes[0] == 'M'.code.toByte() && bytes[1] == 'K'.code.toByte() &&
            bytes[2] == 'N'.code.toByte() && bytes[3] == 'P'.code.toByte()) { "Malformed Markit patch" }
        require(word(buffer, 4) == 2) { "Unsupported Markit patch version" }
        val replaceFrom = word(buffer, 8)
        val finalized = word(buffer, 12) != 0
        val count = word(buffer, 24)
        require(replaceFrom <= documents.size) { "Malformed Markit patch" }
        var at = 28
        val blocks = ArrayList<MarkitDocument>(count)
        for (index in 0 until count) {
            val kind = word(buffer, at); at += 4
            require(kind == 0 || kind == 1) { "Malformed Markit patch" }
            val header = if (kind == 1) IntArray(4) { word(buffer, at + it * 4) }.also { at += 16 } else null
            val length = word(buffer, at); at += 4
            require(length <= bytes.size - at) { "Malformed Markit patch" }
            val fresh = document(bytes, at, length)
            at += length
            if (header == null) { blocks.add(fresh); continue }
            val old = documents.getOrNull(replaceFrom + index) ?: throw IllegalArgumentException("Malformed Markit patch")
            val (keepText, head, keepFrom, keepTo) = header.toList()
            require(keepText <= old.text.length && head <= fresh.spans.size && keepFrom <= keepTo && keepTo <= old.spans.size) { "Malformed Markit patch" }
            val text = StringBuilder(keepText + fresh.text.length).append(old.text, 0, keepText).append(fresh.text).toString()
            val spans = ArrayList<MarkitSpan>(fresh.spans.size + keepTo - keepFrom)
            spans.addAll(fresh.spans.subList(0, head))
            spans.addAll(old.spans.subList(keepFrom, keepTo))
            spans.addAll(fresh.spans.subList(head, fresh.spans.size))
            blocks.add(MarkitDocument(fresh.version, text, spans, fresh.blocks))
        }
        require(at == bytes.size) { "Malformed Markit patch" }
        while (documents.size > replaceFrom) documents.removeAt(documents.size - 1)
        documents.addAll(blocks)
        return MarkitPatch(replaceFrom, blocks, finalized)
    }

    /** One MKBP v1 document with the JSON export's field values; math PNG bytes are re-encoded as base64. */
    fun document(bytes: ByteArray, offset: Int, length: Int): MarkitDocument {
        val buffer = ByteBuffer.wrap(bytes, offset, length).slice().order(ByteOrder.LITTLE_ENDIAN)
        require(length >= 32 && bytes[offset] == 'M'.code.toByte() && bytes[offset + 1] == 'K'.code.toByte() &&
            bytes[offset + 2] == 'B'.code.toByte() && bytes[offset + 3] == 'P'.code.toByte()) { "Malformed Markit document" }
        require(word(buffer, 4) == 1) { "Unsupported Markit document version" }
        val version = word(buffer, 8); val textLength = word(buffer, 12); val spanCount = word(buffer, 16)
        val blockCount = word(buffer, 20); val entries = word(buffer, 24); val blobLength = word(buffer, 28)
        require(textLength <= length && spanCount <= length / 40 && blockCount <= length / 12 && entries <= length / 8) { "Malformed Markit document" }
        val spansAt = 32 + textLength; val blocksAt = spansAt + spanCount * 40
        val tableAt = blocksAt + blockCount * 12; val blobsAt = tableAt + entries * 8
        require(blobsAt <= length && blobLength == length - blobsAt) { "Malformed Markit document" }
        fun blob(id: Int): Pair<Int, Int> {
            require(id in 0 until entries) { "Malformed Markit document" }
            val start = word(buffer, tableAt + id * 8); val size = word(buffer, tableAt + id * 8 + 4)
            require(start <= blobLength && size <= blobLength - start) { "Malformed Markit document" }
            return offset + blobsAt + start to size
        }
        fun string(id: Int): String = blob(id).let { (start, size) -> String(bytes, start, size, Charsets.UTF_8) }
        val text = String(bytes, offset + 32, textLength, Charsets.UTF_8)
        val spans = ArrayList<MarkitSpan>(spanCount)
        for (i in 0 until spanCount) {
            val at = spansAt + i * 40
            val start = word(buffer, at); val end = word(buffer, at + 4); val tag = word(buffer, at + 8)
            // Extension documents index the full extended text, not just `text`.
            require(start in 0..end) { "Malformed Markit document" }
            fun a(index: Int) = buffer.getInt(at + 12 + index * 4)
            val kind: String
            var fields: Map<String, Any> = emptyMap()
            when (tag) {
                1 -> { kind = "heading"; fields = mapOf("level" to a(0)) }
                2 -> kind = "paragraph"
                3 -> kind = "strong"
                4 -> kind = "emphasis"
                5 -> kind = "strikethrough"
                6 -> kind = "code"
                7 -> { kind = "code_block"; fields = mapOf("language" to string(a(0))) }
                8 -> { kind = "link"; fields = mapOf("url" to string(a(0))) }
                9 -> { kind = "image"; fields = mapOf("url" to string(a(0))) }
                10 -> { kind = "quote"; fields = mapOf("depth" to a(0)) }
                11 -> { kind = "list_item"; fields = mapOf("depth" to a(0)) }
                12 -> kind = "table"
                13 -> kind = "table_header"
                14 -> kind = "rule"
                15 -> { kind = "reference"; fields = mapOf("reference_kind" to string(a(0)), "target" to string(a(1))) }
                16 -> { kind = "code_metadata"; fields = if (a(0) == -1) mapOf("diff" to (a(1) != 0)) else mapOf("file" to string(a(0)), "diff" to (a(1) != 0)) }
                17 -> { kind = "syntax"; fields = palette.getOrNull(a(0)) ?: throw IllegalArgumentException("Malformed Markit document") }
                18 -> { kind = "diff"; fields = mapOf("change" to string(a(0))) }
                19 -> {
                    kind = "math"
                    val (start, size) = blob(a(3))
                    fields = mapOf("tex" to string(a(0)), "raw" to string(a(1)), "display" to (a(2) != 0),
                        "png" to Base64.encodeToString(bytes, start, size, Base64.NO_WRAP), "width" to a(4), "height" to a(5), "drop" to a(6))
                }
                20 -> { kind = "table_cell"; fields = mapOf("row" to a(0), "column" to a(1), "header" to (a(2) != 0), "alignment" to string(a(3))) }
                21 -> { kind = "syntax"; fields = mapOf("light" to "#%06x".format(a(0)), "dark" to "#%06x".format(a(1))) }
                22 -> { kind = "syntax"; fields = mapOf("light" to string(a(0)), "dark" to string(a(1))) }
                23 -> { kind = "alert"; fields = mapOf("alert" to string(a(0))) }
                24 -> { kind = "footnote_reference"; fields = mapOf("label" to string(a(0)), "number" to a(1)) }
                25 -> { kind = "footnote_definition"; fields = mapOf("label" to string(a(0)), "number" to a(1)) }
                26 -> { kind = "task"; fields = mapOf("index" to a(0), "offset" to a(1), "checked" to (a(2) != 0)) }
                27 -> { kind = "diagram"; fields = mapOf("language" to string(a(0)), "source" to string(a(1))) }
                28 -> { kind = "video"; fields = mapOf("url" to string(a(0))) }
                29 -> { kind = "html"; fields = mapOf("tag" to string(a(0))) }
                30 -> { kind = "dark_image"; fields = mapOf("url" to string(a(0))) }
                else -> throw IllegalArgumentException("Malformed Markit document")
            }
            spans.add(MarkitSpan(start, end, kind, fields))
        }
        val blocks = List(blockCount) { i ->
            val at = blocksAt + i * 12
            MarkitBlock(word(buffer, at), word(buffer, at + 4), string(word(buffer, at + 8)))
        }
        return MarkitDocument(version, text, spans, blocks)
    }
}
