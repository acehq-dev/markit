package dev.markit

import java.io.Closeable
import java.util.concurrent.Executors
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * One answer: its Markdown, parsed and laid out away from the main thread.
 * Give it the new text as it arrives; each result is a [MarkitFrame] that a
 * [MarkitInlineView] shows. Any thread may call it.
 */
class MarkitAnswer(flavor: MarkitFlavor = MarkitFlavor.DEFAULT) : Closeable {
    val flavor = flavor
    /** Called with every new frame, on the thread that made it. */
    @Volatile var onFrame: ((MarkitFrame) -> Unit)? = null
    @Volatile var onError: ((Throwable) -> Unit)? = null
    /** Called before [onFrame], for a host that sizes the view itself. */
    @Volatile internal var onSize: ((MarkitFrame) -> Unit)? = null

    private sealed class Input { class Append(val text: String) : Input(); object Restart : Input() }
    private val queue = Any()
    private val inputs = ArrayList<Input>()
    private var finishing = false
    private var scheduled = false
    private var wantedLook: MarkitLook? = null
    /** How often something was asked for, and what of it [latest] shows. */
    private var wanted = 0
    private var met = 0
    @Volatile private var closed = false

    /** Guards everything below: one thread at a time parses and lays out. */
    private val work = ReentrantLock()
    private var stream: MarkitStream? = null
    /** Text so far, needed again only if a finished answer grows. */
    private val source = StringBuilder()
    private var documents: List<MarkitDocument> = emptyList()
    private var dirty = 0
    private var builder: FrameBuilder? = null
    private val expanded = HashSet<Long>()
    private val slots = HashMap<String, Int>()
    private var frame: MarkitFrame? = null
    @Volatile var latest: MarkitFrame? = null
        private set

    /** Adds [text] to the end. Returns at once; [onFrame] follows. */
    fun append(text: String, finished: Boolean = false) = submit { if (text.isNotEmpty()) inputs.add(Input.Append(text)); finishing = finished }

    /** Starts over with [text]. */
    fun replace(text: String, finished: Boolean = true) = submit {
        inputs.clear(); inputs.add(Input.Restart); if (text.isNotEmpty()) inputs.add(Input.Append(text)); finishing = finished
    }

    /** Lays out for [look] from now on. */
    fun setLook(look: MarkitLook) { if (synchronized(queue) { wantedLook } != look) submit { wantedLook = look } }

    /** Gives the image or diagram [key] this much room; 0 takes it back. */
    fun setSlotHeight(key: String, height: Int) = onWork { if (slots.put(key, height) != height) dirty = 0 }

    internal fun toggleFold(plan: BlockPlan) = onWork {
        val key = FrameBuilder.foldKey(plan)
        if (!expanded.remove(key)) expanded.add(key)
        dirty = minOf(dirty, plan.document)
    }

    /** The frame for [look] with all text so far, made on this thread if there is none yet. */
    fun frameNow(look: MarkitLook): MarkitFrame? {
        synchronized(queue) { wantedLook = look }
        latest?.let { if (it.look == look && synchronized(queue) { met == wanted }) return it }
        return work.withLock { advance(announce = false) }
    }

    private fun onWork(change: () -> Unit) { pool.execute { work.withLock { if (!closed) { change(); advance(announce = true) } } } }

    private inline fun submit(change: () -> Unit) {
        val start = synchronized(queue) {
            if (closed) return
            change()
            wanted++
            !scheduled.also { scheduled = true }
        }
        if (start) pool.execute { synchronized(queue) { scheduled = false }; work.withLock { advance(announce = true) } }
    }

    /** Takes in everything asked for so far. Late text joins the text before it, so a slow phone does fewer, larger updates. */
    private fun advance(announce: Boolean): MarkitFrame? {
        if (closed) return null
        val taken: List<Input>; val finish: Boolean; val look: MarkitLook?; val asked: Int
        synchronized(queue) { taken = inputs.toList(); inputs.clear(); finish = finishing; look = wantedLook; asked = wanted }
        try {
            if (taken.isNotEmpty() || finish && stream != null) read(taken, finish)
            if (look == null) return null
            val before = frame?.takeIf { it.look == look }
            if (before != null && dirty >= documents.size && before.documents.size == documents.size) { synchronized(queue) { met = asked }; return before }
            val builder = builder?.takeIf { it.look == look } ?: FrameBuilder(look).also { builder = it }
            val made = builder.build(before, documents, if (before == null) 0 else minOf(dirty, documents.size), expanded, slots) ?: return null
            dirty = Int.MAX_VALUE
            frame = made; synchronized(queue) { latest = made; met = asked }
            if (announce) { onSize?.invoke(made); onFrame?.invoke(made) }
            return made
        } catch (error: Exception) {
            startOver()
            onError?.invoke(error)
            return null
        }
    }

    private fun read(inputs: List<Input>, finish: Boolean) {
        val text = StringBuilder()
        for (input in inputs) when (input) {
            is Input.Append -> text.append(input.text)
            Input.Restart -> { startOver(); source.setLength(0); text.setLength(0); expanded.clear(); slots.clear() }
        }
        source.append(text)
        val stream = stream ?: MarkitStream(flavor).also {
            this.stream = it
            // The parser let go of a finished answer: read it again from the start.
            documents = emptyList(); dirty = 0
            text.setLength(0); text.append(source)
        }
        val patch = stream.append(text.toString(), finish)
        documents = documents.subList(0, patch.replaceFrom) + patch.documents
        dirty = minOf(dirty, patch.replaceFrom)
        if (finish) { stream.close(); this.stream = null }
    }

    private fun startOver() { stream?.close(); stream = null; documents = emptyList(); dirty = 0 }

    override fun close() {
        synchronized(queue) { closed = true; inputs.clear() }
        onFrame = null; onSize = null
        pool.execute { work.withLock { stream?.close(); stream = null } }
    }

    companion object {
        internal val pool = Executors.newFixedThreadPool(2) { task ->
            Thread({ android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DISPLAY); task.run() }, "markit-answer").apply { isDaemon = true }
        }
    }
}
