package dev.markit

/** One block of an inline (non-scrolling) rendering. Offsets are UTF-16, in the text of [document]. */
internal data class BlockPlan(
    val document: Int, val start: Int, val end: Int, val kind: Kind,
    /** List or quote nesting around a code block or table. */
    val depth: Int,
    /** A later piece of the same text root: spaced like a paragraph, not a block. */
    val continuation: Boolean,
    /** The URL of an image, or the language of a diagram. */
    val name: String = "", val source: String = "",
) {
    enum class Kind { TEXT, CODE, TABLE, RULE, IMAGE, DIAGRAM }
}

/** Maps a stream's documents to blocks. The same rules as the Swift package's `InlinePlanner`. */
internal object InlinePlanner {
    /** Longer text roots are split at line ends, so new text lays out only the last piece again. */
    const val PIECE = 3000
    private const val LEAST = 1500

    fun plan(document: MarkitDocument, index: Int): List<BlockPlan> {
        val text = document.text
        val result = ArrayList<BlockPlan>(document.blocks.size)
        for (block in document.blocks) {
            val start = block.start.coerceIn(0, text.length)
            val end = withoutNewlines(text, start, block.end.coerceIn(start, text.length))
            fun add(kind: BlockPlan.Kind, depth: Int = 0, name: String = "", source: String = "") {
                result.add(BlockPlan(index, start, end, kind, depth, false, name, source))
            }
            when (block.kind) {
                "code" -> {
                    val diagram = document.spans.firstOrNull { it.kind == "diagram" && it.start <= start && it.end >= end }
                    if (diagram == null) add(BlockPlan.Kind.CODE, depth(document, start, end))
                    else add(BlockPlan.Kind.DIAGRAM, depth(document, start, end), diagram.string("language"), diagram.string("source"))
                }
                "table" -> if (end > start) add(BlockPlan.Kind.TABLE, depth(document, start, end))
                "rule" -> add(BlockPlan.Kind.RULE)
                // "text", and kinds this build does not know.
                else -> pieces(text, start, end) { from, to, continuation ->
                    result.add(BlockPlan(index, from, to, BlockPlan.Kind.TEXT, 0, continuation))
                    for (span in document.index.touching(from, to)) if (span.kind == "image" && span.start >= from)
                        result.add(BlockPlan(index, span.start, span.end, BlockPlan.Kind.IMAGE, 0, true, span.string("url")))
                }
            }
        }
        return result
    }

    private inline fun pieces(text: String, from: Int, end: Int, visit: (Int, Int, Boolean) -> Unit) {
        var start = from
        while (start < end) {
            var stop = end
            if (end - start > PIECE) {
                stop = text.lastIndexOf('\n', start + PIECE - 1)
                if (stop < start + LEAST) stop = text.indexOf('\n', start + PIECE)
                if (stop < 0 || stop > end) stop = end
            }
            val last = withoutNewlines(text, start, stop)
            if (last > start) visit(start, last, start > from)
            start = if (stop == end) end else stop + 1
        }
    }

    private fun withoutNewlines(text: String, start: Int, end: Int): Int {
        var last = end
        while (last > start && text[last - 1] == '\n') last--
        return last
    }

    private fun depth(document: MarkitDocument, start: Int, end: Int): Int =
        document.index.touching(start, maxOf(end, start + 1)).filter { (it.kind == "list_item" || it.kind == "quote") && it.start <= start && it.end >= end }
            .maxOfOrNull { maxOf(1, it.number("depth")) } ?: 0
}
