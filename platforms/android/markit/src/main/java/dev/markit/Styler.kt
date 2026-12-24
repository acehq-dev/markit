package dev.markit

import android.graphics.Color
import android.graphics.Paint
import android.text.Layout
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.os.Build
import kotlin.math.max

private const val WHOLE = Spannable.SPAN_EXCLUSIVE_EXCLUSIVE

/** A coloured rectangle behind text. [right] below zero reaches the far edge of whatever shows the text. */
internal class Band(val left: Float, val top: Float, val right: Float, val bottom: Float, val ink: Int, val radius: Float = 0f)

/** Text broken into lines. Never changes once made, so it can be made on one thread and drawn on another. */
internal class LaidText(val layout: Layout, val bands: List<Band>, val hasTargets: Boolean) {
    val height get() = layout.height
}

/** Ranges of the styled text that get a [Band] once their lines are known. */
internal class Styled(val text: Spannable, val wells: List<IntArray>, val quotes: List<Quote>, val hasTargets: Boolean) {
    class Quote(val start: Int, val end: Int, val depth: Int, val ink: Int)
}

/** Turns document ranges into styled, laid-out text for one look. Unknown span kinds keep their text with body styling. */
internal class Styler(val look: MarkitLook) {
    enum class Base { BODY, CODE, TABLE }

    val theme = look.theme
    private val body = paint(theme.fonts.face(false, 400, false), look.sp(theme.textSize))
    private val code = paint(theme.fonts.face(true, 400, false), look.sp(theme.codeSize))
    private val table = paint(theme.fonts.face(theme.tableMono, 400, false), look.sp(theme.tableSize))
    private val caption = paint(theme.fonts.face(false, 400, false), look.sp(theme.captionSize)).apply { color = theme.secondaryText }
    val codeSpacing = look.dp(theme.codeLineSpacing)
    val tableTextSize get() = table.textSize

    private fun paint(face: android.graphics.Typeface, size: Float) = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = face; textSize = size; color = theme.text; density = look.metrics.density
    }
    fun paint(base: Base) = when (base) { Base.BODY -> body; Base.CODE -> code; Base.TABLE -> table }

    private class Style(var size: Float, var mono: Boolean) {
        var weight = 400; var italic = false; var ink = 0
        var underline = false; var strike = false; var shift = 0f; var scale = 1f; var well = false
    }
    private class Mark(val start: Int, val end: Int, val apply: (Style) -> Unit)

    // MARK: Styling

    fun prose(document: MarkitDocument, start: Int, end: Int): Styled {
        val output = SpannableStringBuilder(document.text, start, end)
        val spans = document.index.touching(start, end)
        val quotes = ArrayList<Styled.Quote>()
        for (span in spans) if (span.kind == "quote") {
            val alert = spans.firstOrNull { it.kind == "alert" && it.start == span.start && it.end == span.end }?.let { theme.alert(it.string("alert")) }
            quotes.add(Styled.Quote(max(0, span.start - start), minOf(end, span.end) - start, maxOf(1, span.number("depth")), alert ?: theme.quoteBar))
        }
        val wells = ArrayList<IntArray>()
        val targets = runs(output, spans, start, end, Base.BODY, wells)
        margins(output, spans, start, end)
        if (theme.paragraphSpacing > 0) output.setSpan(ParagraphGap(look.dp(theme.paragraphSpacing)), 0, output.length, WHOLE)
        return Styled(output, wells, quotes, targets)
    }

    fun cell(document: MarkitDocument, start: Int, end: Int): Styled {
        val output = SpannableStringBuilder(document.text, start, end)
        val wells = ArrayList<IntArray>()
        val targets = runs(output, document.index.touching(start, end), start, end, Base.TABLE, wells)
        if (theme.tableColumns == MarkitTableColumns.FITTED) breakCode(output, wells)
        return Styled(output, wells, emptyList(), targets)
    }

    /** Code has one face, so its colours never change how it is measured. */
    fun code(document: MarkitDocument, start: Int, end: Int): Styled {
        val output = SpannableStringBuilder(document.text, start, end)
        // Every run is drawn on its own, so words of one colour with only spaces between them are one run.
        var ink = theme.text; var from = 0; var to = 0
        fun close() { if (ink != theme.text && to > from) output.setSpan(ForegroundColorSpan(ink), from, to, WHOLE) }
        for (span in document.index.touching(start, end)) if (span.kind == "syntax") {
            val next = syntax(span); val first = max(0, span.start - start); val last = minOf(end, span.end) - start
            if (next == ink && first >= to && (to until first).all { output[it].isWhitespace() }) { to = last; continue }
            close()
            ink = next; from = first; to = last
        }
        close()
        return Styled(output, emptyList(), emptyList(), false)
    }

    private fun runs(output: Spannable, spans: List<MarkitSpan>, start: Int, end: Int, base: Base, wells: MutableList<IntArray>): Boolean {
        val marks = ArrayList<Mark>(spans.size)
        var targets = false
        for (span in spans) {
            val from = max(start, span.start) - start; val to = minOf(end, span.end) - start
            if (from >= to) continue
            fun mark(first: Int = from, last: Int = to, apply: (Style) -> Unit) { if (first < last) marks.add(Mark(first, last, apply)) }
            fun target(target: TargetSpan.Target, last: Int = to) { output.setSpan(TargetSpan(target), from, last, WHOLE); targets = true }
            when (span.kind) {
                "heading" -> {
                    val level = maxOf(1, span.number("level"))
                    val size = look.sp(theme.headingSizes.getOrNull(level - 1) ?: theme.headingSizes.lastOrNull() ?: theme.textSize)
                    mark { it.size = size; it.weight = max(it.weight, theme.headingWeight) }
                }
                "strong", "table_header" -> mark { it.weight = 700 }
                "emphasis" -> mark { it.italic = true }
                "strikethrough" -> mark { it.strike = true }
                "code" -> { mark { it.mono = true; it.size = code.textSize; it.well = true }; wells.add(intArrayOf(from, to)) }
                "syntax" -> syntax(span).let { ink -> mark { it.ink = ink } }
                "quote" -> mark { it.ink = theme.secondaryText }
                "alert" -> if (span.start >= start) theme.alert(span.string("alert"))?.let { ink ->
                    val newline = output.indexOf('\n', from)
                    mark(last = if (newline in from until to) newline else to) { it.ink = ink }
                }
                "footnote_definition" -> look.sp(theme.footnoteSize).let { size -> mark { it.size = size; it.ink = theme.secondaryText } }
                "footnote_reference" -> {
                    target(TargetSpan.Target.Reference(MarkitReference("footnote", span.string("label").ifEmpty { span.number("number").toString() })))
                    mark { it.ink = theme.link; it.scale = 0.75f; it.shift = 0.35f }
                }
                "html" -> when (span.string("tag")) {
                    "u", "ins" -> mark { it.underline = true }
                    "sup" -> mark { it.scale = 0.75f; it.shift = 0.35f }
                    "sub" -> mark { it.scale = 0.75f; it.shift = -0.15f }
                }
                "link" -> { target(TargetSpan.Target.Link(span.string("url"))); mark { it.ink = theme.link } }
                "reference" -> {
                    target(TargetSpan.Target.Reference(MarkitReference(span.string("reference_kind").ifEmpty { "file" }, span.string("target"))))
                    mark { it.ink = theme.link }
                }
                "task" -> if (span.start >= start) {
                    val glyph = minOf(to, from + Character.charCount(Character.codePointAt(output, from)))
                    if (look.tasksEnabled) target(TargetSpan.Target.Task(MarkitTask(span.number("index"), span.number("offset"), !span.bool("checked"))), glyph)
                    val ink = if (look.tasksEnabled) theme.link else theme.secondaryText
                    mark(last = glyph) { it.ink = ink }
                }
                "math" -> formula(span)?.let { output.setSpan(it, from, to, WHOLE) }
            }
        }
        if (marks.isEmpty()) return targets
        val edges = IntArray(marks.size * 2)
        for ((at, mark) in marks.withIndex()) { edges[at * 2] = mark.start; edges[at * 2 + 1] = mark.end }
        edges.sort()
        var previous = -1
        // Marks come in document order, outer before inner, so later ones win.
        val order = marks.sortedBy { it.start }; val open = ArrayList<Mark>(); var next = 0
        for (edge in edges) {
            if (previous in 0 until edge && open.isNotEmpty()) {
                val style = Style(paint(base).textSize, base == Base.CODE || base == Base.TABLE && theme.tableMono)
                style.ink = theme.text
                for (mark in open) mark.apply(style)
                val size = style.size * style.scale
                output.setSpan(RunSpan(theme.fonts.face(style.mono, style.weight, style.italic), size, style.size * style.shift, style.ink, style.underline, style.strike),
                    previous, edge, WHOLE)
            }
            open.removeAll { it.end <= edge }
            while (next < order.size && order[next].start <= edge) { if (order[next].end > edge) open.add(order[next]); next++ }
            previous = edge
        }
        return targets
    }

    /** Lists and quotes indent whole paragraphs; a list item's marker hangs before its text. */
    private fun margins(output: Spannable, spans: List<MarkitSpan>, start: Int, end: Int) {
        val nested = spans.filter { it.kind == "quote" || it.kind == "list_item" }
        if (nested.isEmpty()) return
        var from = 0
        while (from < output.length) {
            val newline = output.indexOf('\n', from).let { if (it < 0) output.length else it + 1 }
            var first = 0; var rest = 0
            for (span in nested) if (span.start - start < newline && span.end - start > from) {
                val quote = span.kind == "quote"
                val indent = maxOf(1, span.number("depth")) * look.dp(if (quote) theme.quoteIndent else theme.listIndent)
                rest = max(rest, indent)
                first = max(first, if (quote) indent else indent - look.dp(theme.listMarkerWidth))
                // Later lines start under the first word, however wide the bullet or number before it is.
                val begin = span.start - start
                if (!quote && begin >= from) {
                    val word = (begin until newline).firstOrNull { output[it] != ' ' } ?: continue
                    val marker = (word until newline).firstOrNull { output[it] == ' ' } ?: continue
                    rest = max(rest, first + kotlin.math.ceil(Layout.getDesiredWidth(output, begin, marker + 1, body)).toInt())
                }
            }
            if (rest > 0) output.setSpan(LeadingMarginSpan.Standard(first, rest), from, newline, WHOLE)
            from = newline
        }
    }

    private fun syntax(span: MarkitSpan): Int {
        val kind = NativePatchReader.palette.indexOfFirst { it === span.fields || it == span.fields }
        theme.syntax.getOrNull(kind)?.let { return it }
        if (kind == 0) return theme.text
        return syntaxColour(span.string(if (theme.dark) "dark" else "light"))
    }

    private fun formula(span: MarkitSpan): FormulaSpan? {
        val picture = mathImage(span.string("png")) ?: return null
        val scale = body.textSize / 16f / 2
        val width = span.number("width") * scale; val height = span.number("height") * scale
        val fit = minOf(1f, look.dp(theme.maxFormulaWidth) / max(1f, width))
        return FormulaSpan(picture, span.string("raw").ifEmpty { span.string("tex") }, width * fit, height * fit, span.number("drop") * scale * fit, theme.text)
    }

    // MARK: Lines

    fun lay(styled: Styled, base: Base, width: Int, spacing: Int, align: Layout.Alignment = Layout.Alignment.ALIGN_NORMAL): LaidText {
        val layout = StaticLayout.Builder.obtain(styled.text, 0, styled.text.length, paint(base), max(1, width))
            .setAlignment(align).setLineSpacing(spacing.toFloat(), 1f).steady().build()
        val bands = ArrayList<Band>()
        for (quote in styled.quotes) if (quote.end > quote.start) {
            val left = look.dp((quote.depth - 1) * theme.quoteIndent + 2f).toFloat()
            bands.add(Band(left, layout.getLineTop(layout.getLineForOffset(quote.start)).toFloat(), left + look.dp(theme.quoteBarWidth),
                layout.getLineBottom(layout.getLineForOffset(quote.end - 1)).toFloat(), quote.ink))
        }
        if (styled.wells.isNotEmpty() && Color.alpha(theme.inlineCodeBackground) > 0) {
            val metrics = code.fontMetrics; val radius = look.dp(theme.inlineCodeRadius).toFloat()
            for ((from, to) in styled.wells) for (line in layout.getLineForOffset(from)..layout.getLineForOffset(max(from, to - 1))) {
                val first = max(from, layout.getLineStart(line)); val last = minOf(to, layout.getLineVisibleEnd(line))
                if (first >= last) continue
                val one = layout.getPrimaryHorizontal(first)
                val other = if (last < layout.getLineVisibleEnd(line)) layout.getPrimaryHorizontal(last) else layout.getLineRight(line)
                val baseline = layout.getLineBaseline(line)
                bands.add(Band(minOf(one, other), baseline + metrics.ascent, max(one, other), baseline + metrics.descent, theme.inlineCodeBackground, radius))
            }
        }
        return LaidText(layout, bands, styled.hasTargets)
    }

    /** Lines that never wrap. */
    fun layCode(styled: Styled, bands: List<Band> = emptyList()): LaidText {
        val layout = StaticLayout.Builder.obtain(styled.text, 0, styled.text.length, code, UNWRAPPED)
            .setLineSpacing(codeSpacing.toFloat(), 1f).setTextDirection(TextDirectionHeuristics.LTR).steady().build()
        return LaidText(layout, bands, false)
    }

    fun caption(text: String, width: Int, start: Boolean = false): Layout {
        val shown = android.text.TextUtils.ellipsize(text, caption, width.toFloat(), if (start) android.text.TextUtils.TruncateAt.START else android.text.TextUtils.TruncateAt.END)
        return StaticLayout.Builder.obtain(shown, 0, shown.length, caption, max(1, minOf(width, Layout.getDesiredWidth(shown, caption).toInt() + 1))).steady().build()
    }

    // MARK: Cells

    /** Lets paths and names in inline code wrap after their separators. The marks are left out when copied. */
    private fun breakCode(output: SpannableStringBuilder, wells: MutableList<IntArray>) {
        for (index in wells.indices.reversed()) {
            var added = 0
            for (at in wells[index][1] - 2 downTo wells[index][0]) if (output[at] in "/.-_:") { output.insert(at + 1, BREAK); added++ }
            wells[index][1] += added
            for (later in index + 1 until wells.size) { wells[later][0] += added; wells[later][1] += added }
        }
    }

    /** Width of the widest piece that cannot wrap. */
    fun widestPiece(text: Spannable): Float {
        var widest = 0f; var start = 0
        for (at in 0..text.length) if (at == text.length || text[at].isWhitespace() || text[at] == BREAK[0]) {
            if (at > start) widest = max(widest, Layout.getDesiredWidth(text, start, at, table))
            start = at + 1
        }
        return kotlin.math.ceil(widest)
    }

    companion object {
        const val UNWRAPPED = 1 shl 20
        const val BREAK = "\u200B"

        /** The settings text keeps when a text view takes over to select it, so no line moves. */
        private fun StaticLayout.Builder.steady(): StaticLayout.Builder {
            setIncludePad(false).setBreakStrategy(Layout.BREAK_STRATEGY_SIMPLE).setHyphenationFrequency(Layout.HYPHENATION_FREQUENCY_NONE)
            if (Build.VERSION.SDK_INT >= 28) setUseLineSpacingFromFallbacks(true)
            if (Build.VERSION.SDK_INT >= 35) { setUseBoundsForWidth(false); setShiftDrawingOffsetForStartOverhang(false) }
            return this
        }

        private fun CharSequence.indexOf(char: Char, from: Int): Int {
            for (at in from until length) if (this[at] == char) return at
            return -1
        }
    }
}
