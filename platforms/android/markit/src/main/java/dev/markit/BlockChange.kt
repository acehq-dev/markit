package dev.markit

/** Where a block's look starts to differ between two renders, so views update from there instead of from the top. */
internal object BlockChange {
    /**
     * Offset from the start of the block of the first line that changed: near its old end when text
     * was only added, and null when nothing changed at all.
     */
    fun start(old: MarkitDocument, oldStart: Int, oldEnd: Int, new: MarkitDocument, newStart: Int, newEnd: Int): Int? {
        val change = first(old, oldStart, oldEnd, new, newStart, newEnd) ?: return null
        if (change == 0) return 0
        val newline = new.text.lastIndexOf('\n', newStart + minOf(change, newEnd - newStart) - 1)
        return if (newline < newStart) 0 else newline + 1 - newStart
    }

    /** Offset from the start of the block of the first character that looks different. */
    fun first(old: MarkitDocument, oldStart: Int, oldEnd: Int, new: MarkitDocument, newStart: Int, newEnd: Int): Int? {
        val oldLength = oldEnd - oldStart; val newLength = newEnd - newStart
        val oldText = old.text; val newText = new.text; val shared = minOf(oldLength, newLength)
        var change = 0
        while (change < shared && oldText[oldStart + change] == newText[newStart + change]) change++
        change = minOf(change, styleChange(old, oldStart, oldEnd, new, newStart, newEnd))
        return if (change >= oldLength && change >= newLength) null else change
    }

    /** First offset whose spans differ. Spans that only grew with the block change nothing before the growth. */
    private fun styleChange(old: MarkitDocument, oldStart: Int, oldEnd: Int, new: MarkitDocument, newStart: Int, newEnd: Int): Int {
        var change = Int.MAX_VALUE
        var i = 0; var j = 0
        while (true) {
            while (i < old.spans.size && !old.spans[i].touches(oldStart, oldEnd)) i++
            while (j < new.spans.size && !new.spans[j].touches(newStart, newEnd)) j++
            if (i == old.spans.size && j == new.spans.size) return change
            val a = old.spans.getOrNull(i); val b = new.spans.getOrNull(j)
            if (a != null && b != null && a.start - oldStart == b.start - newStart && a.kind == b.kind && (a.fields === b.fields || a.fields == b.fields)) {
                val aEnd = minOf(a.end, oldEnd) - oldStart; val bEnd = minOf(b.end, newEnd) - newStart
                if (aEnd != bEnd) change = minOf(change, aEnd, bEnd)
                i++; j++
                continue
            }
            // The lists no longer line up; the earliest of what is left is where they part.
            for (at in i until old.spans.size) old.spans[at].let { if (it.touches(oldStart, oldEnd)) change = minOf(change, maxOf(0, it.start - oldStart)) }
            for (at in j until new.spans.size) new.spans[at].let { if (it.touches(newStart, newEnd)) change = minOf(change, maxOf(0, it.start - newStart)) }
            return change
        }
    }
}

internal fun MarkitSpan.touches(from: Int, to: Int): Boolean = minOf(end, to) > maxOf(start, from)

/** Finds the spans over one line without looking through every span of a long document. */
internal class SpanIndex(private val spans: List<MarkitSpan>) {
    /** Spans long enough to cover many lines (the block itself, quotes, lists); there are few of them. */
    private val wide: IntArray
    private val narrow: IntArray
    /** For each narrow span, the furthest end of it and every one before it. */
    private val reach: IntArray

    init {
        val long = IntArray(spans.size); val short = IntArray(spans.size)
        var longs = 0; var shorts = 0; var sorted = true
        for (at in spans.indices) {
            val span = spans[at]
            if (span.end - span.start > WIDE) { long[longs++] = at; continue }
            if (shorts > 0 && spans[short[shorts - 1]].start > span.start) sorted = false
            short[shorts++] = at
        }
        wide = long.copyOf(longs)
        narrow = short.copyOf(shorts).let { if (sorted) it else it.sortedBy { at -> spans[at].start }.toIntArray() }
        reach = IntArray(narrow.size)
        var furthest = 0
        for (at in narrow.indices) { furthest = maxOf(furthest, spans[narrow[at]].end); reach[at] = furthest }
    }

    /** The spans that touch the range, in document order. */
    fun touching(from: Int, to: Int): List<MarkitSpan> {
        var low = 0; var high = narrow.size
        while (low < high) { val middle = (low + high) ushr 1; if (reach[middle] <= from) low = middle + 1 else high = middle }
        val found = ArrayList<Int>()
        for (index in wide) if (spans[index].touches(from, to)) found.add(index)
        while (low < narrow.size && spans[narrow[low]].start < to) { if (spans[narrow[low]].touches(from, to)) found.add(narrow[low]); low++ }
        found.sort()
        return found.map { spans[it] }
    }

    private companion object { const val WIDE = 512 }
}
