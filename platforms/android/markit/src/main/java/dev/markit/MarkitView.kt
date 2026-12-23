package dev.markit

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.graphics.Bitmap
import android.text.method.LinkMovementMethod
import android.util.AttributeSet
import android.view.View
import android.view.ViewGroup
import android.widget.*
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import java.io.Closeable
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/** One block, or one piece of a long text block. */
internal class Row(val docIndex: Int, val document: MarkitDocument, val start: Int, val end: Int, val kind: String) {
    val isPane get() = kind == "code" || kind == "table"
    private var comparedWith = WeakReference<Row>(null)
    private var change: Int? = 0

    /** [BlockChange.start] from [before], worked out once: the list and the pane inside it both ask. */
    fun changeFrom(before: Row): Int? {
        if (comparedWith.get() !== before) {
            change = BlockChange.start(before.document,before.start,before.end,document,start,end)
            comparedWith = WeakReference(before)
        }
        return change
    }
}

/** Native block virtualization. Call close() when the owning screen is destroyed.
 * Image resolvers return already-authorized, decoded bytes; no network is used. */
class MarkitView @JvmOverloads constructor(context: Context, attrs: AttributeSet? = null) : RecyclerView(context,attrs), Closeable {
    var onReference: (MarkitReference) -> Unit = {}
    var onLink: (String) -> Unit = { url -> context.startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    var resolveImage: ((String) -> Bitmap?)? = null
    /** Dialect of the next render. Changing it renders the source again from a new stream. */
    @Volatile var flavor: MarkitFlavor = MarkitFlavor.DEFAULT
        set(value) { if (field != value) { field = value; lastRequested = null } }
    var onError: (Throwable) -> Unit = {}
    private data class Job(val source: String, val finalized: Boolean, val revision: Long)
    private val rows = mutableListOf<Row>()
    private val documents = mutableListOf<MarkitDocument>()
    private val blockAdapter = Blocks()
    private val lock = Any(); private val processing = Any()
    private var pending: Job? = null; private var running = false
    @Volatile private var closed = false
    private var revision = 0L; private var lastRequested: Pair<String,Boolean>? = null
    private val parsedDocuments = mutableListOf<MarkitDocument>()
    private var previous = ""; private var stream: MarkitStream? = null
    private var dirty = Int.MAX_VALUE
    private companion object {
        val pool = Executors.newFixedThreadPool(2)
        /** Marks a row whose content moved on, as opposed to one that needs restyling from the top. */
        val UPDATE = Any()
    }
    init { layoutManager = LinearLayoutManager(context); adapter = blockAdapter; itemAnimator = null }

    fun render(source: String, finalized: Boolean = true) {
        check(android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) { "Call render on the UI thread" }
        check(!closed) { "Renderer closed" }
        if (lastRequested == Pair(source,finalized)) return
        if (lastRequested == null) dirty = 0
        lastRequested = Pair(source,finalized); revision++
        synchronized(lock) {
            pending = Job(source,finalized,revision)
            if (!running) { running = true; pool.execute { drain() } }
        }
    }
    private fun drain() {
        while (true) {
            val job = synchronized(lock) { val next = pending; pending = null; if (next == null) running = false; next } ?: return
            try {
                val patch = synchronized(processing) {
                    if (closed) return
                    if (stream == null || stream!!.flavor != flavor || !job.source.startsWith(previous)) { stream?.close(); stream = MarkitStream(flavor); previous = ""; parsedDocuments.clear() }
                    val result = stream!!.append(job.source.substring(previous.length),job.finalized)
                    for (document in result.documents) document.index
                    parsedDocuments.subList(result.replaceFrom,parsedDocuments.size).clear(); parsedDocuments.addAll(result.documents)
                    previous = job.source
                    Pair(result,parsedDocuments.toList()).also { if (job.finalized) finish() }
                }
                post {
                    if (closed || lastRequested == null) return@post
                    documents.clear(); documents.addAll(patch.second)
                    dirty = minOf(dirty,patch.first.replaceFrom)
                    if (job.revision == revision) { display(dirty); dirty = Int.MAX_VALUE }
                }
            } catch (error: Throwable) { post { if (!closed && job.revision == revision) onError(error) } }
        }
    }
    /** Most answers never change again; one that does is parsed again from the start. */
    private fun finish() { stream?.close(); stream = null; previous = ""; parsedDocuments.clear() }
    fun setDocument(document: MarkitDocument) {
        check(android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) { "Call setDocument on the UI thread" }
        revision++; lastRequested = null; documents.clear(); documents.add(document); dirty = Int.MAX_VALUE; display(0)
    }
    private fun display(changedFrom: Int) {
        var first = rows.indexOfFirst { it.docIndex >= changedFrom }.let { if (it < 0) rows.size else it }
        val replaced = rows.subList(first,rows.size).toList()
        rows.subList(first,rows.size).clear()
        for (index in changedFrom until documents.size) {
            val document = documents[index]
            for (block in document.blocks) {
                var start = block.start
                if (block.kind != "text" || block.end - start <= 3000) { rows.add(Row(index,document,start,block.end,block.kind)); continue }
                while (start < block.end) {
                    var end = minOf(block.end,start+2500)
                    if (end < block.end) {
                        var split = end
                        while (split > start+1500 && !document.text[split-1].isWhitespace()) split--
                        if (split > start+1500) end = split
                        if (document.text[end-1].isHighSurrogate()) end--
                    }
                    rows.add(Row(index,document,start,end,"text")); start = end
                }
            }
        }
        // Rows that look the same keep their views; the rest update in the views they have.
        var same = 0
        while (same < replaced.size && first < rows.size && looksSame(replaced[same],rows[first])) { same++; first++ }
        val changed = minOf(replaced.size - same, rows.size - first)
        if (changed > 0) blockAdapter.notifyItemRangeChanged(first,changed,UPDATE)
        val removed = replaced.size - same - changed
        if (removed > 0) blockAdapter.notifyItemRangeRemoved(first + changed,removed)
        if (rows.size > first + changed) blockAdapter.notifyItemRangeInserted(first + changed,rows.size - first - changed)
    }
    /** A row with images is asked for again on every update: the host may have loaded one by now. */
    private fun looksSame(old: Row, new: Row) = old.docIndex == new.docIndex && old.kind == new.kind && new.changeFrom(old) == null &&
        (resolveImage == null || new.document.index.touching(new.start,new.end).none { it.kind == "image" })
    private inner class Blocks : Adapter<Holder>() {
        override fun getItemCount() = rows.size
        override fun getItemViewType(position: Int) = if (rows[position].isPane) 1 else 0
        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): Holder {
            val root = LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT)
            }
            val body = if (viewType == 1) RowsPane(context,{ onLink(it) },{ onReference(it) }) else TextView(context).apply {
                textSize = 16f; enableSourceCopy(this); movementMethod = LinkMovementMethod.getInstance()
            }
            root.addView(body)
            return Holder(root,body)
        }
        override fun onBindViewHolder(holder: Holder, position: Int, payloads: MutableList<Any>) = bind(holder,rows[position],inPlace = payloads.isNotEmpty())
        override fun onBindViewHolder(holder: Holder, position: Int) = bind(holder,rows[position],inPlace = false)
    }
    private class Holder(val root: LinearLayout, val body: View) : ViewHolder(root)
    private fun bind(holder: Holder, row: Row, inPlace: Boolean) {
        val root = holder.root
        val inset = if (row.isPane) row.document.index.touching(row.start,row.end).filter { (it.kind == "list_item" || it.kind == "quote") && it.start <= row.start && it.end >= row.end }.maxOfOrNull { it.number("depth") } ?: 0 else 0
        root.setPadding(context.dp(12 + inset*16),context.dp(8),context.dp(12),context.dp(8))
        if (holder.body is RowsPane) { holder.body.show(row,this@MarkitView.width - context.dp(24),inPlace); return }
        val text = holder.body as TextView
        text.setTextColor(context.ink())
        text.text = styled(row.document,row.start,row.end,context,onLink,onReference)
        while (root.childCount > 1) root.removeViewAt(1)
        for (span in row.document.index.touching(row.start,row.end)) {
            if (span.kind != "image") continue
            resolveImage?.invoke(span.string("url"))?.let { bitmap -> root.addView(ImageView(context).apply {
                setImageBitmap(bitmap); adjustViewBounds = true; maxHeight = context.dp(320); scaleType = ImageView.ScaleType.FIT_CENTER
                contentDescription = row.document.text.substring(span.start,span.end)
            }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,context.dp(240))) }
        }
    }
    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig); blockAdapter.notifyItemRangeChanged(0,rows.size)
    }
    override fun close() {
        synchronized(processing) { closed = true; stream?.close(); stream = null }
        synchronized(lock) { pending = null }
    }
}
