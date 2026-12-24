package dev.markit

import android.text.Layout
import android.text.Spannable
import kotlin.math.max

/**
 * One block, styled and laid out. Nothing here changes once made. An update
 * hands back the very same block when it looks the same, and the same pieces
 * inside a block that grew, so views tell what to redraw by identity.
 */
internal sealed class LaidBlock(val document: MarkitDocument, val plan: BlockPlan, val left: Int) {
    abstract val height: Int

    class Text(document: MarkitDocument, plan: BlockPlan, val text: LaidText, val slices: List<Piece.Words>) : LaidBlock(document, plan, 0) {
        override val height get() = text.height
    }

    class Rule(document: MarkitDocument, plan: BlockPlan, override val height: Int) : LaidBlock(document, plan, 0)

    /** Room for something the host draws. */
    class Slot(document: MarkitDocument, plan: BlockPlan, left: Int, val width: Int, override val height: Int) : LaidBlock(document, plan, left)

    /** A code block or table: pieces stacked in a frame, under an optional header. */
    class Panel(
        document: MarkitDocument, plan: BlockPlan, left: Int, val width: Int, override val height: Int,
        val pieces: List<Piece>, val tops: IntArray, val piecesTop: Int, val piecesLeft: Int, val contentWidth: Int, val contentHeight: Int,
        val title: Layout?, val toggle: Layout?, val lineCount: Int, val table: TableText?,
    ) : LaidBlock(document, plan, left)
}

/** What one view draws. */
internal sealed class Piece {
    abstract val height: Int

    /** Some lines of a text, drawn from the first layout that had them just so: later ones only add below. */
    class Words(val text: LaidText, val firstLine: Int, val lines: Int, val top: Int, override val height: Int) : Piece()
    /** Lines of a code block. [start] and [end] count from the start of the block. */
    class Lines(val text: LaidText, val first: Int, val count: Int, val start: Int, val end: Int) : Piece() {
        override val height get() = text.height
    }
    /** Rows of a table. */
    class Rows(val rows: List<Row>, val width: Int, override val height: Int, val last: Boolean) : Piece()
    class Row(val cells: List<Placed>, val top: Int, val height: Int, val header: Boolean)
    class Placed(val text: LaidText, val left: Int, val top: Int, val width: Int)
}

/** A table's cells, kept from one update to the next so only new ones are styled and measured. */
internal class TableText(val cells: List<Cell>, val widths: IntArray) {
    class Cell(val row: Int, val column: Int, val header: Boolean, val align: Layout.Alignment, val end: Int, val styled: Styled, val natural: Float) {
        var widest = -1f
        /** The text as last laid out. A cell belongs to one answer, whose updates happen one at a time. */
        var laid: LaidText? = null
        var laidFor = -1
    }
}

/** Something with a place of its own on the page: a slice of text, or a whole block of another kind. */
internal class Item(val block: LaidBlock, val piece: Piece.Words?, val top: Int, val height: Int)

/** An answer laid out for one look. Never changes, so any thread may hold it; make views from it on the main thread. */
class MarkitFrame internal constructor(
    internal val look: MarkitLook, internal val documents: List<MarkitDocument>,
    internal val blocks: List<LaidBlock>, internal val tops: IntArray, internal val items: List<Item>, val height: Int,
) {
    val width get() = look.width
    /** How much of [width] the text needs, for a view that hugs it. Code, tables and rules take all of it. */
    val contentWidth: Int by lazy(LazyThreadSafetyMode.PUBLICATION) {
        blocks.maxOfOrNull { block ->
            if (block !is LaidBlock.Text) return@maxOfOrNull look.width
            val layout = block.text.layout
            kotlin.math.ceil((0 until layout.lineCount).maxOfOrNull { layout.getLineRight(it) } ?: 0f).toInt()
        }?.coerceAtMost(look.width) ?: 0
    }
    /** Images and diagrams the host may draw, in pixels from the top left of the answer. One with no height has no room yet. */
    val slots: List<MarkitSlot> by lazy(LazyThreadSafetyMode.PUBLICATION) {
        blocks.withIndex().filter { it.value.plan.kind == BlockPlan.Kind.IMAGE || it.value.plan.kind == BlockPlan.Kind.DIAGRAM }.map { (at, block) ->
            val plan = block.plan; val image = plan.kind == BlockPlan.Kind.IMAGE
            MarkitSlot(slotKey(plan), if (image) "image" else "diagram", plan.name, if (image) block.document.source(plan.start, plan.end) else plan.source,
                block.left, tops[at], look.width - block.left, if (block is LaidBlock.Slot) block.height else 0)
        }
    }

    internal companion object {
        fun slotKey(plan: BlockPlan) = "${plan.document}:${plan.start}:${plan.name}:${plan.source.hashCode()}"
    }
}

/** An image ([name] is its URL and [source] its alt text) or a closed diagram fence ([name] is its language). */
data class MarkitSlot(val key: String, val kind: String, val name: String, val source: String, val left: Int, val top: Int, val width: Int, val height: Int)

/** Lays documents out, reusing every block and piece of the last frame that looks the same. */
internal class FrameBuilder(val look: MarkitLook) {
    private val styler = Styler(look)
    private val theme = look.theme

    fun build(before: MarkitFrame?, documents: List<MarkitDocument>, changedFrom: Int, expanded: Set<Long>, slots: Map<String, Int>, cancelled: () -> Boolean = { false }): MarkitFrame? {
        val old = before?.blocks ?: emptyList()
        val kept = if (before == null) 0 else old.indexOfFirst { it.plan.document >= changedFrom }.let { if (it < 0) old.size else it }
        val blocks = ArrayList<LaidBlock>(old.size + 4)
        blocks.addAll(old.subList(0, kept))
        for (index in (if (before == null) 0 else changedFrom) until documents.size) for (plan in InlinePlanner.plan(documents[index], index)) {
            if (cancelled()) return null
            blocks.add(block(old.getOrNull(blocks.size), documents[index], plan, expanded, slots))
        }
        val tops = IntArray(blocks.size); val items = ArrayList<Item>(blocks.size + 8); var y = 0; var placed = false
        val gap = look.dp(theme.blockSpacing); val small = look.dp(theme.paragraphSpacing)
        for ((at, block) in blocks.withIndex()) {
            if (block.height > 0 && placed) y += if (block.plan.continuation) small else gap
            tops[at] = y
            if (block is LaidBlock.Text) for (slice in block.slices) items.add(Item(block, slice, y + slice.top, slice.height))
            else if (block is LaidBlock.Panel) items.add(Item(block, null, y, block.height))
            if (block.height > 0) { y += block.height; placed = true }
        }
        return MarkitFrame(look, documents, blocks, tops, items, y)
    }

    private fun block(old: LaidBlock?, document: MarkitDocument, plan: BlockPlan, expanded: Set<Long>, slots: Map<String, Int>): LaidBlock {
        val left = minOf(plan.depth * look.dp(theme.listIndent), look.width - 1)
        val width = max(1, look.width - left)
        return when (plan.kind) {
            BlockPlan.Kind.TEXT -> {
                val before = old as? LaidBlock.Text
                val change = if (before == null) 0 else BlockChange.first(before.document, before.plan.start, before.plan.end, document, plan.start, plan.end)
                if (before != null && change == null) return moved(before, plan) { LaidBlock.Text(document, plan, before.text, before.slices) }
                val text = styler.lay(styler.prose(document, plan.start, plan.end), Styler.Base.BODY, look.width, look.dp(theme.lineSpacing))
                LaidBlock.Text(document, plan, text, slices(before, text, change ?: 0))
            }
            BlockPlan.Kind.RULE -> LaidBlock.Rule(document, plan, look.dp(8f) + look.hairline(theme.borderWidth))
            BlockPlan.Kind.IMAGE -> LaidBlock.Slot(document, plan, 0, look.width, slots[MarkitFrame.slotKey(plan)] ?: 0)
            BlockPlan.Kind.DIAGRAM -> {
                val height = if (look.hostDraws) slots[MarkitFrame.slotKey(plan)] else null
                if (height != null && height > 0) LaidBlock.Slot(document, plan, left, width, height) else code(old, document, plan, left, width, expanded)
            }
            BlockPlan.Kind.CODE -> code(old, document, plan, left, width, expanded)
            BlockPlan.Kind.TABLE -> table(old, document, plan, left, width)
        }
    }

    /** Slices that end before [change] and whose lines broke the same way are the old ones. */
    private fun slices(before: LaidBlock.Text?, text: LaidText, change: Int): List<Piece.Words> {
        val layout = text.layout; val result = ArrayList<Piece.Words>(layout.lineCount / SLICE + 1)
        var line = 0; var keeps = before != null
        while (line < layout.lineCount) {
            val count = minOf(SLICE, layout.lineCount - line)
            val old = if (keeps) before!!.slices.getOrNull(result.size) else null
            keeps = old != null && old.lines == count && count == SLICE && sameLines(before!!.text.layout, layout, line, count, change)
            result.add(if (keeps) old!! else Piece.Words(text, line, count, layout.getLineTop(line), layout.getLineBottom(line + count - 1) - layout.getLineTop(line)))
            line += count
        }
        return result
    }
    private fun sameLines(old: Layout, new: Layout, first: Int, count: Int, change: Int): Boolean {
        // The last lines of a text may still get spacing, a longer quote bar or another word.
        if (old.lineCount <= first + count || new.lineCount <= first + count || new.getLineEnd(first + count - 1) > change) return false
        for (line in first..first + count) if (old.getLineStart(line) != new.getLineStart(line) || old.getLineTop(line) != new.getLineTop(line)) return false
        return true
    }

    private fun change(old: LaidBlock, document: MarkitDocument, plan: BlockPlan): Int? =
        BlockChange.start(old.document, old.plan.start, old.plan.end, document, plan.start, plan.end)

    /** The same block when it is also in the same place: a view that shows it then has nothing to do. */
    private inline fun <T : LaidBlock> moved(old: T, plan: BlockPlan, make: () -> T): T =
        if (old.plan == plan) old else make()

    // MARK: Code

    private fun code(old: LaidBlock?, document: MarkitDocument, plan: BlockPlan, left: Int, width: Int, expanded: Set<Long>): LaidBlock {
        val before = (old as? LaidBlock.Panel)?.takeIf { it.table == null }
        val change = if (before == null) 0 else change(before, document, plan)
        val open = foldKey(plan) in expanded
        val text = document.text
        var lines = 1
        for (at in plan.start until plan.end) if (text[at] == '\n') lines++
        val fold = look.codeCollapse?.takeIf { lines > it.collapseAbove }
        val shown = if (fold == null || open) lines else fold.visibleLines.coerceIn(1, lines)

        val pieces = ArrayList<Piece.Lines>()
        // Pieces before the change stay, as long as they are whole.
        if (before != null) for (piece in before.pieces) {
            piece as Piece.Lines
            val whole = piece.first + piece.count <= shown && (piece.count == LINES || change == null && piece.first + piece.count == lines)
            if (!whole || change != null && piece.end >= change) break
            pieces.add(piece)
        }
        var line = pieces.lastOrNull()?.let { it.first + it.count } ?: 0
        var at = plan.start + (pieces.lastOrNull()?.let { it.end + 1 } ?: 0)
        while (line < shown) {
            val count = minOf(LINES, shown - line)
            var end = at
            for (n in 0 until count) { end = text.indexOf('\n', if (n == 0) at else end + 1); if (end < 0 || end >= plan.end) { end = plan.end; break } }
            pieces.add(Piece.Lines(lines(document, at, end), line, count, at - plan.start, end - plan.start))
            line += count; at = end + 1
        }
        val name = title(document, plan)
        val top = look.dp(theme.codeInsetTop); val side = look.dp(theme.codeInsetSide); val bar = look.dp(theme.codeHeaderHeight)
        val border = look.hairline(theme.borderWidth)
        val tops = IntArray(pieces.size); var y = 0; var widest = 0f
        for ((index, piece) in pieces.withIndex()) {
            tops[index] = y; y += piece.height + if (index < pieces.size - 1) styler.codeSpacing else 0
            widest = max(widest, width(piece))
        }
        val content = top + y + look.dp(theme.codeInsetBottom)
        val same = before != null && change == null && before.lineCount == lines && before.pieces.size == pieces.size && pieces.indices.all { before.pieces[it] === pieces[it] }
        val toggle = if (fold == null) null else if (same && before!!.toggle != null && (before.pieces.sumOf { (it as Piece.Lines).count } == shown)) before.toggle
            else styler.caption(if (open) "Collapse" else "Show all $lines lines", width - 2 * side)
        val title = if (before?.title != null && before.width == width && title(before.document, before.plan) == name) before.title
            else styler.caption(name, max(1, width - 2 * side - look.dp(64f)), start = true)
        return LaidBlock.Panel(document, plan, left, width, bar + border + content + if (fold != null) border + bar else 0,
            pieces, tops, bar + border + top, side, kotlin.math.ceil(widest).toInt() + 2 * side, content, title, toggle, lines, null)
    }

    private val widths = java.util.WeakHashMap<Piece.Lines, Float>()
    private fun width(piece: Piece.Lines): Float = widths.getOrPut(piece) {
        val layout = piece.text.layout
        (0 until layout.lineCount).maxOfOrNull { layout.getLineMax(it) } ?: 0f
    }

    private fun lines(document: MarkitDocument, start: Int, end: Int): LaidText {
        val laid = styler.layCode(styler.code(document, start, end))
        val bands = document.index.touching(start, max(end, start + 1)).mapNotNull { span ->
            if (span.kind != "diff") return@mapNotNull null
            val ink = when (span.string("change")) { "addition" -> theme.diffAddition; "deletion" -> theme.diffDeletion; else -> return@mapNotNull null }
            val first = laid.layout.getLineForOffset((span.start - start).coerceIn(0, laid.layout.text.length))
            val last = laid.layout.getLineForOffset((minOf(span.end, end) - start - 1).coerceIn(0, laid.layout.text.length))
            // Neighbouring lines meet, so a changed run is one band.
            Band(0f, laid.layout.getLineTop(first).toFloat(), -1f, laid.layout.getLineTop(last + 1).toFloat() + if (last == laid.layout.lineCount - 1) styler.codeSpacing else 0, ink)
        }
        return if (bands.isEmpty()) laid else LaidText(laid.layout, bands, false)
    }

    private fun title(document: MarkitDocument, plan: BlockPlan): String {
        val head = document.index.touching(plan.start, plan.start + 1).ifEmpty { document.spans.filter { it.start == plan.start } }
        return head.firstOrNull { it.kind == "code_metadata" && it.start == plan.start }?.string("file")?.ifEmpty { null }
            ?: head.firstOrNull { it.kind == "code_block" && it.start == plan.start }?.string("language")?.ifEmpty { null } ?: "text"
    }

    // MARK: Tables

    private fun table(old: LaidBlock?, document: MarkitDocument, plan: BlockPlan, left: Int, width: Int): LaidBlock {
        val before = (old as? LaidBlock.Panel)?.takeIf { it.table != null }
        val change = if (before == null) 0 else change(before, document, plan)
        if (before != null && change == null) return moved(before, plan) {
            LaidBlock.Panel(document, plan, left, width, before.height, before.pieces, before.tops, before.piecesTop, 0, before.contentWidth, before.contentHeight, null, null, 0, before.table)
        }
        val cells = cells(before?.table, document, plan, change ?: 0)
        val sides = 2 * look.dp(theme.tableInsetSide); val rise = look.dp(theme.tableInsetVertical); val border = look.hairline(theme.borderWidth)
        val columns = (cells.maxOfOrNull { it.column } ?: 0) + 1
        val natural = FloatArray(columns)
        for (cell in cells) natural[cell.column] = max(natural[cell.column], cell.natural)
        val fitted = if (theme.tableColumns == MarkitTableColumns.NATURAL) FloatArray(columns) { max(look.dp(24f).toFloat(), natural[it]) + sides } else {
            val least = look.dp(44f).toFloat()
            FittedColumns.columns(FloatArray(columns) { max(least, natural[it] + sides) }, width.toFloat(), styler.tableTextSize, look.dp(280f).toFloat()) {
                val widest = FloatArray(columns)
                for (cell in cells) { if (cell.widest < 0) cell.widest = styler.widestPiece(cell.styled.text); widest[cell.column] = max(widest[cell.column], cell.widest) }
                FloatArray(columns) { max(least, widest[it] + sides) }
            }
        }
        val widths = IntArray(columns) { kotlin.math.ceil(fitted[it]).toInt() }
        // Rounding up may pass the row by a pixel or two.
        if (theme.tableColumns == MarkitTableColumns.FITTED && widths.sum() > width && fitted.sum() <= width + 0.5f) widths[columns - 1] -= widths.sum() - width
        val lefts = IntArray(columns); for (at in 1 until columns) lefts[at] = lefts[at - 1] + widths[at - 1]
        val total = widths.sum()

        val pieces = ArrayList<Piece.Rows>(); val tops = ArrayList<Int>()
        val sameColumns = before != null && widths.contentEquals(before.table!!.widths)
        var rows = ArrayList<Piece.Row>(); var at = 0; var y = 0; var pieceHeight = 0
        fun close(last: Boolean) {
            val index = pieces.size
            val kept = (before?.pieces?.getOrNull(index) as? Piece.Rows)?.takeIf { sameColumns && it.last == last && sameRows(it.rows, rows) }
            pieces.add(kept ?: Piece.Rows(rows, total, pieceHeight, last)); tops.add(y)
            y += pieceHeight; pieceHeight = 0; rows = ArrayList()
        }
        while (at < cells.size) {
            val row = cells[at].row; val from = at; var height = 0
            while (at < cells.size && cells[at].row == row) at++
            val placed = ArrayList<Piece.Placed>(at - from)
            for (index in from until at) {
                val cell = cells[index]
                val room = max(1, minOf(kotlin.math.ceil(cell.natural).toInt(), widths[cell.column] - sides))
                val laid = cell.laid?.takeIf { cell.laidFor == room } ?: styler.lay(cell.styled, Styler.Base.TABLE, room, look.dp(theme.lineSpacing), cell.align).also { cell.laid = it; cell.laidFor = room }
                val spare = widths[cell.column] - sides - room
                val shift = when (cell.align) { Layout.Alignment.ALIGN_OPPOSITE -> spare; Layout.Alignment.ALIGN_CENTER -> spare / 2; else -> 0 }
                placed.add(Piece.Placed(laid, lefts[cell.column] + sides / 2 + shift, rise, room))
                height = max(height, laid.height)
            }
            height += 2 * rise + if (at < cells.size) border else 0
            rows.add(Piece.Row(placed, pieceHeight, height, cells[from].header)); pieceHeight += height
            if (rows.size == ROWS) close(at == cells.size)
        }
        if (rows.isNotEmpty() || pieces.isEmpty()) close(true)
        return LaidBlock.Panel(document, plan, left, width, y, pieces, tops.toIntArray(), 0, 0, total, y, null, null, 0, TableText(cells, widths))
    }

    private fun sameRows(old: List<Piece.Row>, new: List<Piece.Row>): Boolean = old.size == new.size && old.indices.all { at ->
        val a = old[at]; val b = new[at]
        a.height == b.height && a.header == b.header && a.cells.size == b.cells.size && a.cells.indices.all { a.cells[it].text === b.cells[it].text && a.cells[it].left == b.cells[it].left }
    }

    private fun cells(before: TableText?, document: MarkitDocument, plan: BlockPlan, change: Int): List<TableText.Cell> {
        val places = document.spans.filter { it.kind == "table_cell" && it.start >= plan.start && it.end <= plan.end }
        val limit = if (theme.tableColumns == MarkitTableColumns.NATURAL) look.dp(theme.tableMaxColumnWidth).toFloat() else Float.MAX_VALUE
        fun cell(row: Int, column: Int, header: Boolean, align: Layout.Alignment, start: Int, end: Int): TableText.Cell {
            val styled = styler.cell(document, start, end)
            return TableText.Cell(row, column, header, align, end - plan.start, styled, minOf(limit, kotlin.math.ceil(Layout.getDesiredWidth(styled.text, styler.paint(Styler.Base.TABLE)))))
        }
        // A table this build cannot read, or one still being written: show the text.
        if (places.isEmpty()) return listOf(cell(0, 0, false, Layout.Alignment.ALIGN_NORMAL, plan.start, plan.end))
        val kept = before?.cells?.takeWhile { it.end < change }?.take(places.size) ?: emptyList()
        val result = ArrayList<TableText.Cell>(places.size); result.addAll(kept)
        for (at in kept.size until places.size) places[at].let { place ->
            val align = when (place.string("alignment")) { "right" -> Layout.Alignment.ALIGN_OPPOSITE; "center" -> Layout.Alignment.ALIGN_CENTER; else -> Layout.Alignment.ALIGN_NORMAL }
            result.add(cell(place.number("row"), max(0, place.number("column")), place.bool("header"), align, place.start, place.end))
        }
        return result
    }

    companion object {
        /** Lines or rows one view draws: enough to need few views, few enough to redraw in a moment. */
        const val SLICE = 8
        const val LINES = 4
        const val ROWS = 4
        fun foldKey(plan: BlockPlan) = plan.document.toLong() shl 32 or plan.start.toLong()
    }
}
