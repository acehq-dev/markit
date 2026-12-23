package dev.markit

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.text.TextUtils
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView

/** A code block or table: a header with Copy over rows that scroll both ways. Only visible rows have views. */
internal class RowsPane(
    context: Context, private val onLink: (String) -> Unit, private val onReference: (MarkitReference) -> Unit,
) : LinearLayout(context) {
    private val label = TextView(context)
    private val copy = Button(context)
    private val rowList = RecyclerView(context)
    private val scroller = HorizontalScrollView(context)
    private val rowAdapter = Rows()
    private var row: Row? = null
    /** Where each code line starts and ends in the document's text. */
    private val lineStarts = ArrayList<Int>(); private val lineEnds = ArrayList<Int>()
    private var cells: List<List<MarkitSpan>> = emptyList()
    private var rowHeight = 0

    init {
        orientation = VERTICAL
        val header = LinearLayout(context); header.gravity = Gravity.CENTER_VERTICAL
        label.textSize = 12f; label.maxLines = 1; label.ellipsize = TextUtils.TruncateAt.START
        header.addView(label, LayoutParams(0, context.dp(40), 1f))
        copy.setOnClickListener {
            val shown = row ?: return@setOnClickListener
            (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager)
                .setPrimaryClip(ClipData.newPlainText("Code", shown.document.source(shown.start, shown.end)))
            copy.text = "Copied"
        }
        header.addView(copy); addView(header)
        rowList.layoutManager = LinearLayoutManager(context); rowList.itemAnimator = null; rowList.adapter = rowAdapter
        // A scroll view lets its child pick a width. The frame gives the list its exact size, so new rows never measure it again.
        rowList.setHasFixedSize(true)
        scroller.addView(FrameLayout(context).apply { addView(rowList, FrameLayout.LayoutParams(0, 0)) })
        addView(scroller)
    }

    /** Shows [next]. With [inPlace], rows before the first change keep their views, and scrolling stays where it is. */
    fun show(next: Row, available: Int, inPlace: Boolean) {
        val before = row
        val same = inPlace && before != null && before.kind == next.kind && before.start == next.start
        val change = if (same) next.changeFrom(before!!) else 0
        val oldCount = rowAdapter.itemCount
        row = next
        title(next, reset = !same)
        if (change == null) return
        val table = next.kind == "table"
        val first: Int
        if (table) {
            cells = next.document.spans.filter { it.kind == "table_cell" && it.start >= next.start && it.end <= next.end }
                .groupBy { it.number("row") }.toSortedMap().values.map { it.sortedBy { cell -> cell.number("column") } }
            first = cells.indexOfFirst { line -> line.any { it.end >= next.start + change } }.let { if (it < 0) cells.size else it }
        } else {
            first = findLines(next, next.start + change)
        }
        val count = rowAdapter.itemCount
        rowHeight = context.dp(if (table) 48 else (22 * resources.configuration.fontScale).toInt())
        val width = maxOf(available, if (table) (cells.firstOrNull()?.size ?: 1) * context.dp(160)
            else context.dp(minOf(12000, (lineStarts.indices.maxOfOrNull { lineEnds[it] - lineStarts[it] } ?: 0) * 8 + 64)))
        val height = minOf(context.dp(320), maxOf(rowHeight, count * rowHeight))
        if (rowList.layoutParams.width != width || rowList.layoutParams.height != height) {
            rowList.layoutParams = rowList.layoutParams.also { it.width = width; it.height = height }
        }
        if (!same) { rowAdapter.notifyDataSetChanged(); rowList.scrollToPosition(0); scroller.scrollTo(0, 0); return }
        val kept = minOf(first, oldCount, count)
        if (minOf(oldCount, count) > kept) rowAdapter.notifyItemRangeChanged(kept, minOf(oldCount, count) - kept)
        if (oldCount > count) rowAdapter.notifyItemRangeRemoved(count, oldCount - count)
        if (count > oldCount) rowAdapter.notifyItemRangeInserted(oldCount, count - oldCount)
    }

    private fun title(row: Row, reset: Boolean) {
        val table = row.kind == "table"
        val head = row.document.index.touching(row.start, row.start + 1)
        val file = head.firstOrNull { it.kind == "code_metadata" && it.start == row.start }?.string("file")?.ifEmpty { null }
        label.setTextColor(context.ink())
        label.text = if (table) "Table" else file ?: head.firstOrNull { it.kind == "code_block" && it.start == row.start }?.string("language") ?: "Code"
        if (!reset) return
        rowList.contentDescription = if (table) "Markdown table" else "Source code"
        copy.text = "Copy"; copy.contentDescription = if (table) "Copy table" else "Copy code"
    }

    /** Lines before [change] are where they were. Returns the first line that may differ. */
    private fun findLines(row: Row, change: Int): Int {
        while (lineStarts.isNotEmpty() && (change <= row.start || lineStarts.last() >= change || lineEnds.last() >= change - 1)) {
            lineStarts.removeAt(lineStarts.size - 1); lineEnds.removeAt(lineEnds.size - 1)
        }
        val first = lineStarts.size
        var at = if (first == 0) row.start else lineEnds.last() + 1
        while (at < row.end) {
            val newline = row.document.text.indexOf('\n', at).let { if (it < 0 || it >= row.end) row.end else it }
            lineStarts.add(at); lineEnds.add(newline); at = newline + 1
        }
        return first
    }

    private class RowHolder(val root: LinearLayout) : RecyclerView.ViewHolder(root)
    private inner class Rows : RecyclerView.Adapter<RowHolder>() {
        override fun getItemCount() = if (row?.kind == "table") cells.size else lineStarts.size
        override fun getItemViewType(position: Int) = if (row?.kind == "table") cells[position].size else -1
        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RowHolder {
            val root = LinearLayout(context).apply { orientation = HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; layoutParams = RecyclerView.LayoutParams(LayoutParams.MATCH_PARENT, rowHeight) }
            if (viewType >= 0) repeat(viewType) {
                root.addView(TextView(context).apply { textSize = 13f; maxLines = 2; setPadding(context.dp(8), 0, context.dp(8), 0) }, LayoutParams(context.dp(160), rowHeight))
            } else {
                root.addView(TextView(context).apply { textSize = 11f; gravity = Gravity.END }, LayoutParams(context.dp(40), rowHeight))
                root.addView(TextView(context).apply { setSingleLine(true); setPadding(context.dp(12), 0, 0, 0) }, LayoutParams(LayoutParams.WRAP_CONTENT, rowHeight))
            }
            return RowHolder(root)
        }
        override fun onBindViewHolder(holder: RowHolder, position: Int) {
            val shown = row ?: return
            if (holder.root.layoutParams.height != rowHeight) {
                holder.root.layoutParams.height = rowHeight
                for (at in 0 until holder.root.childCount) holder.root.getChildAt(at).layoutParams.height = rowHeight
            }
            if (shown.kind == "table") {
                for ((column, cell) in cells[position].withIndex()) {
                    val text = holder.root.getChildAt(column) as TextView
                    text.setTextColor(context.ink())
                    text.text = styled(shown.document, cell.start, cell.end, context, onLink, onReference)
                    text.gravity = when (cell.string("alignment")) { "right" -> Gravity.END; "center" -> Gravity.CENTER; else -> Gravity.START }
                }
                return
            }
            (holder.root.getChildAt(0) as TextView).apply { text = (position + 1).toString(); setTextColor(context.ink()) }
            (holder.root.getChildAt(1) as TextView).apply {
                setTextColor(context.ink())
                text = styled(shown.document, lineStarts[position], lineEnds[position], context, onLink, onReference)
            }
        }
    }
}
