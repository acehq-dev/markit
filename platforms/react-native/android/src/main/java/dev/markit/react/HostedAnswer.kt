package dev.markit.react

import com.facebook.proguard.annotations.DoNotStrip
import dev.markit.MarkitAnswer
import dev.markit.MarkitFlavor
import dev.markit.MarkitFrame
import dev.markit.MarkitLook
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.floor

/**
 * The answer behind one mounted `<Markit>`. C++ makes it with the shadow node
 * and closes it with the last one; layout, JavaScript and the view all find it
 * here by [name].
 */
@DoNotStrip
internal class HostedAnswer @DoNotStrip constructor(
    private val serial: Long, private val name: Int, private var markdown: String, private var finished: Boolean, flavor: Int,
) {
    val answer: MarkitAnswer = (if (finished) Kept.take(markdown, flavors[flavor]) else null)
        ?: MarkitAnswer(flavors[flavor]).also { if (markdown.isNotEmpty() || finished) it.replace(markdown, finished) }
    /** Text that came after [markdown]. */
    private val added = StringBuilder()

    private class Asked(val ticket: Int, val look: MarkitLook)
    @Volatile private var asked: Asked? = null
    /** Height the shadow node has, or was last told. */
    @Volatile private var height = -1

    init {
        answer.onSize = { frame ->
            val asked = asked
            if (asked != null && frame.look === asked.look && frame.height != height) {
                height = frame.height
                val density = Looks.density
                resized(serial, asked.ticket, frame.contentWidth / density, frame.height / density)
            }
        }
        living[name] = this
    }

    fun append(text: String, finished: Boolean) {
        synchronized(added) { added.append(text); this.finished = finished }
        answer.append(text, finished)
    }

    /** Lays the answer out on this thread if that has not been done for this look, and returns the size it needs. */
    @DoNotStrip
    fun measure(ticket: Int, width: Float, theme: Int, collapseAbove: Int, visibleLines: Int, tasks: Boolean, draws: Boolean): Long {
        val density = Looks.density
        var asked = asked
        if (asked == null || asked.ticket != ticket) {
            // The same look object for as long as the ticket holds, so frames are matched to it by identity.
            val look = Looks.look(floor(width * density + 0.01f).toInt(), theme, collapseAbove, visibleLines, tasks, draws)
            asked = Asked(ticket, answer.latest?.look?.takeIf { it == look } ?: look)
            this.asked = asked
        }
        val ready = answer.latest?.takeIf { it.look === asked.look }
        val frame: MarkitFrame = ready ?: answer.frameNow(asked.look) ?: return 0
        height = frame.height
        // React Native may have made the view before it laid anything out.
        if (ready == null) answer.onFrame?.invoke(frame)
        return pack(frame.contentWidth / density, frame.height / density)
    }

    @DoNotStrip
    fun close() {
        living.remove(name, this)
        answer.onSize = null; answer.onFrame = null; answer.onError = null
        val text = synchronized(added) { if (!finished) null else if (added.isEmpty()) markdown else markdown + added }
        if (text == null) answer.close() else Kept.put(text, answer)
    }

    companion object {
        init { System.loadLibrary("react_codegen_MarkitSpec") }

        private val living = ConcurrentHashMap<Int, HostedAnswer>()
        fun of(name: Int): HostedAnswer? = living[name]

        val flavors = arrayOf(MarkitFlavor.DEFAULT, MarkitFlavor.GITHUB, MarkitFlavor.AGENT)

        private fun pack(width: Float, height: Float) = (width.toRawBits().toLong() shl 32) or (height.toRawBits().toLong() and 0xffffffffL)

        @JvmStatic private external fun resized(serial: Long, ticket: Int, width: Float, height: Float)
    }
}

/**
 * Finished answers no view shows now: prepared ones, and those scrolled away.
 * Coming back to one costs a lookup.
 */
internal object Kept {
    private const val ANSWERS = 48
    private const val CHARACTERS = 1_000_000
    private val answers = LinkedHashMap<String, MarkitAnswer>()
    private var characters = 0

    private fun key(text: String, flavor: MarkitFlavor) = "${flavor.ordinal}$text"

    @Synchronized fun take(text: String, flavor: MarkitFlavor): MarkitAnswer? {
        if (answers.isEmpty()) return null
        return answers.remove(key(text, flavor))?.also { characters -= text.length }
    }

    @Synchronized fun has(text: String, flavor: MarkitFlavor) = answers.containsKey(key(text, flavor))

    @Synchronized fun put(text: String, answer: MarkitAnswer) {
        val key = key(text, answer.flavor)
        answers.remove(key)?.let { characters -= text.length; it.close() }
        answers[key] = answer; characters += text.length
        val oldest = answers.entries.iterator()
        while (oldest.hasNext() && (answers.size > ANSWERS || characters > CHARACTERS)) {
            val (old, unused) = oldest.next()
            oldest.remove(); characters -= old.length - 1; unused.close()
        }
    }

    @Synchronized fun clear() { answers.values.forEach { it.close() }; answers.clear(); characters = 0 }
}
