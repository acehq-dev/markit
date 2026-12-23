package dev.markit

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Debug
import android.os.Handler
import android.os.HandlerThread
import android.view.FrameMetrics
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.widget.LinearLayout
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * 99th percentiles of what the inline view costs, for a release build:
 *
 *   ./gradlew :markit:installReleaseAndroidTest -PmarkitTestBuildType=release
 *   adb shell am instrument -w -e bench 1 -e class dev.markit.InlineBench dev.markit.test/androidx.test.runner.AndroidJUnitRunner
 *
 * `updates` and `scrolling` are the main thread's CPU time and hold up on a busy machine; `frames` does not.
 */
@RunWith(AndroidJUnit4::class)
class InlineBench {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val output = File(instrumentation.targetContext.getExternalFilesDir(null), "bench").apply { mkdirs() }
    private val report = StringBuilder()

    private fun <T> onMain(work: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(work) }
        return result!!.getOrThrow()
    }
    private fun List<Double>.at(part: Double) = sorted().let { if (it.isEmpty()) Double.NaN else it[((it.size - 1) * part).toInt()] }
    private fun line(name: String, values: List<Double>) {
        val text = "%-34s p50 %6.2f  p95 %6.2f  p99 %6.2f  max %6.2f ms  (%d)".format(name, values.at(.5), values.at(.95), values.at(.99), values.maxOrNull() ?: Double.NaN, values.size)
        android.util.Log.i("InlineBench", text); report.append(text).append('\n')
    }

    private val code = (0 until 600).map { "export const step$it = async (id: string) => (await load(id, { n: $it })) ?? null; // $it\n" }
    private val list = (0 until 200).map { "- item $it with `code$it` and **bold** words that run on a little\n" }
    private val table = listOf("| name | value | note |\n| --- | ---: | --- |\n") + (0 until 120).map { "| row $it | ${it * 7} | `note$it` text |\n" }
    private fun mixed(parts: Int) = (0 until parts).joinToString("") { part ->
        "## Part $part\n\nSome **bold** text, _emphasis_, `inline` and [a link](https://example.com/$part). " + "Words that wrap over lines. ".repeat(6) +
            "\n\n- one\n- two\n  - nested $part\n\n> A quote with `code`.\n\n```swift\nlet value$part = [1, 2, 3].map { \$0 * $part } // note\nprint(value$part)\n```\n\n"
    }

    /** Collects every frame the window draws while [work] runs. */
    private fun frames(window: Window, work: () -> Unit): List<Double> {
        val times = java.util.Collections.synchronizedList(ArrayList<Double>())
        val thread = HandlerThread("frames").apply { start() }
        val listener = Window.OnFrameMetricsAvailableListener { _, metrics, _ ->
            // Waiting for the screen or for the emulator's GPU is not this view's work.
            val parts = intArrayOf(FrameMetrics.INPUT_HANDLING_DURATION, FrameMetrics.ANIMATION_DURATION, FrameMetrics.LAYOUT_MEASURE_DURATION, FrameMetrics.DRAW_DURATION, FrameMetrics.SYNC_DURATION, FrameMetrics.COMMAND_ISSUE_DURATION)
            times.add(parts.sumOf { metrics.getMetric(it) } / 1e6)
        }
        onMain { window.addOnFrameMetricsAvailableListener(listener, Handler(thread.looper)) }
        try { work() } finally { Thread.sleep(200); onMain { window.removeOnFrameMetricsAvailableListener(listener) }; thread.quitSafely() }
        return times.toList()
    }

    private fun open() = instrumentation.startActivitySync(
        Intent(instrumentation.targetContext, InlineActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as InlineActivity

    private val shapes get() = listOf(
        "prose" to "Words that wrap over lines, and more of them. ".repeat(400).chunked(24),
        "code" to listOf("```ts\n") + code.chunked(2).map { it.joinToString("") },
        "list" to list, "table" to table, "mixed" to mixed(12).chunked(24),
    )
    private fun cpu() = Debug.threadCpuTimeNanos() / 1e6
    /** Records what is new in [view], as drawing it on the screen would. Main thread. */
    private fun record(view: View) {
        val node = android.graphics.RenderNode("bench").apply { setPosition(0, 0, view.width, view.height) }
        val canvas = node.beginRecording(); view.draw(canvas); node.endRecording()
    }
    private var spun = 0
    /** Work that always takes the same time: how much its own 99th percentile moves is the machine, not the view. */
    private fun spin(): Double { val start = cpu(); for (at in 0 until 60_000) spun = spun * 31 + at; return cpu() - start }

    /**
     * Repeats [round], which times the same steps every time, and takes each step's median. What a step
     * costs comes back in every round; a pause caused by another program does not.
     */
    private fun steady(name: String, rounds: Int = ROUNDS, round: () -> Map<String, List<Double>>) {
        val all = (0 until rounds).map { round() }
        for (key in all[0].keys) {
            val steps = all[0].getValue(key).indices.map { step -> all.map { it.getValue(key)[step] }.sorted()[rounds / 2] }
            line("$name: $key", steps)
            if (InstrumentationRegistry.getArguments().getString("why") != null && !key.startsWith("("))
                android.util.Log.i("InlineBench", "$name: $key slow at " + steps.withIndex().filter { it.value > 1 }.take(60).joinToString(" ") { "${it.index}:%.1f".format(it.value) } + " (0)")
        }
    }

    /** Main-thread time of each update: taking the new frame in, then drawing what changed. */
    @Test fun updates() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("bench") != null)
        val activity = open(); Thread.sleep(300)
        val width = onMain { activity.view.width }
        val look = MarkitLook(MarkitTheme.light, activity.resources.displayMetrics, width)
        for ((name, steps) in shapes) {
            val answer = MarkitAnswer(MarkitFlavor.AGENT).apply { setLook(look) }; val made = ArrayList<Double>()
            val frames = steps.mapIndexed { index, step -> answer.append(step, index == steps.size - 1); val start = cpu(); answer.frameNow(look)!!.also { made.add(cpu() - start) } }
            line("$name: made (background)", made)
            if (InstrumentationRegistry.getArguments().getString("why") != null) for (at in 1 until frames.size) {
                val old = java.util.IdentityHashMap<Any, Boolean>(); pieces(frames[at - 1]).forEach { old[it] = true }
                val fresh = pieces(frames[at]).count { it !in old }
                val panel = frames[at].blocks.lastOrNull() as? LaidBlock.Panel; val before = frames[at - 1].blocks.lastOrNull() as? LaidBlock.Panel
                if (fresh > 20) {
                    val a = frames[at - 1].documents.last(); val b = frames[at].documents.last()
                    val differ = a.spans.indices.firstOrNull { a.spans[it] != b.spans.getOrNull(it) }
                    android.util.Log.i("InlineBench", "$name step $at: text ${a.text.length} -> ${b.text.length}, first change ${BlockChange.first(a, 0, a.text.trimEnd().length, b, 0, b.text.trimEnd().length)}, span $differ of ${a.spans.size}/${b.spans.size}: ${differ?.let { a.spans[it].copy(fields = emptyMap()) to b.spans.getOrNull(it)?.copy(fields = emptyMap()) }} same text ${b.text.startsWith(a.text.trimEnd())} (0)")
                }
                if (fresh > 3 || panel?.contentWidth != before?.contentWidth) android.util.Log.i("InlineBench", "$name step $at: $fresh of ${pieces(frames[at]).size} pieces new, content ${before?.contentWidth} -> ${panel?.contentWidth} (0)")
            }
            steady(name) {
                val swap = ArrayList<Double>(); val draw = ArrayList<Double>(); val both = ArrayList<Double>(); val dummy = ArrayList<Double>()
                // Whoever holds the view leaves it where this puts it, as React Native does.
                val holder = onMain {
                    object : android.widget.FrameLayout(activity) { override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) = Unit }.also {
                        it.addView(MarkitInlineView(activity).apply { theme = MarkitTheme.light })
                        activity.column.removeAllViews(); activity.column.addView(it, LinearLayout.LayoutParams(width, 2000))
                    }
                }
                Thread.sleep(30)
                for (batch in frames.chunked(8)) onMain {
                    val view = holder.getChildAt(0) as MarkitInlineView
                    for (frame in batch) {
                        // As in a chat that follows its end.
                        val above = maxOf(0, frame.height - activity.scroller.height)
                        val start = cpu()
                        view.layout(0, -above, frame.width, frame.height - above); view.show(frame)
                        val shown = cpu()
                        record(view)
                        val drawn = cpu()
                        swap.add(shown - start); draw.add(drawn - shown); both.add(drawn - start); dummy.add(spin())
                    }
                }
                mapOf("swap" to swap, "draw" to draw, "update (main)" to both, "(dummy)" to dummy)
            }
            answer.close()
        }
        onMain { activity.finish() }
        File(output, "updates.txt").writeText(report.toString())
    }

    private fun pieces(frame: MarkitFrame): List<Any> = frame.blocks.flatMap { when (it) { is LaidBlock.Text -> it.slices; is LaidBlock.Panel -> it.pieces; else -> emptyList() } }

    private class Holder(val view: MarkitInlineView) : RecyclerView.ViewHolder(view)
    private fun transcript(activity: InlineActivity, answers: List<MarkitAnswer>, width: Int) = RecyclerView(activity).apply {
        layoutManager = LinearLayoutManager(activity)
        adapter = object : RecyclerView.Adapter<Holder>() {
            override fun getItemCount() = answers.size
            override fun onCreateViewHolder(parent: ViewGroup, type: Int) = Holder(MarkitInlineView(activity).apply {
                theme = MarkitTheme.light; codeCollapse = MarkitCodeCollapse()
                layoutParams = RecyclerView.LayoutParams(width, ViewGroup.LayoutParams.WRAP_CONTENT)
            })
            override fun onBindViewHolder(holder: Holder, position: Int) { holder.view.answer = answers[position] }
        }
    }
    private fun answers(look: MarkitLook, count: Int): List<MarkitAnswer> {
        val build = ArrayList<Double>()
        val made = (0 until count).map { "# Answer $it\n\n" + when (it % 5) { 0 -> list.take(30).joinToString(""); 1 -> table.take(20).joinToString(""); 2 -> "```ts\n" + code.take(60).joinToString("") + "```\n"; else -> mixed(2) } }
            .map { text -> MarkitAnswer(MarkitFlavor.AGENT).apply { replace(text); val start = cpu(); frameNow(look); build.add(cpu() - start) } }
        line("whole answer (background)", build)
        return made
    }

    /** Main-thread time of scrolling a transcript by a fifth of a page at a time: binding, laying out and drawing. */
    @Test fun scrolling() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("bench") != null)
        val activity = open(); Thread.sleep(300)
        val metrics = activity.resources.displayMetrics
        val look = MarkitLook(MarkitTheme.light, metrics, metrics.widthPixels, MarkitCodeCollapse())
        val answers = answers(look, 120)
        steady("scroll a page fifth") {
            val frame = ArrayList<Double>(); val dummy = ArrayList<Double>()
            val list = onMain { transcript(activity, answers, metrics.widthPixels).also { activity.setContentView(it) } }
            Thread.sleep(300)
            repeat(25) { onMain { repeat(12) {
                val start = cpu()
                list.scrollBy(0, metrics.heightPixels / 5)
                list.viewTreeObserver.dispatchOnPreDraw()
                record(list)
                frame.add(cpu() - start); dummy.add(spin())
            } } }
            mapOf("frame (main)" to frame, "(dummy)" to dummy)
        }
        onMain { activity.finish() }; answers.forEach { it.close() }
        File(output, "scrolling.txt").writeText(report.toString())
    }

    /** Whole frames as Android times them, waits included: needs a phone or a machine that does nothing else. */
    @Test fun frames() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("bench") != null)
        for ((name, steps) in shapes) {
            val activity = open(); val source = StringBuilder()
            Thread.sleep(200)
            line("$name: frame while streaming", frames(activity.window) {
                for ((index, step) in steps.take(120).withIndex()) {
                    source.append(step); val text = source.toString()
                    onMain { activity.view.render(text, index == steps.size - 1); activity.scroller.scrollTo(0, activity.view.height) }
                    Thread.sleep(33)
                }
            })
            onMain { activity.finish() }
        }
        val activity = open(); Thread.sleep(200)
        val metrics = activity.resources.displayMetrics
        val answers = answers(MarkitLook(MarkitTheme.light, metrics, metrics.widthPixels, MarkitCodeCollapse()), 300)
        val list = onMain { transcript(activity, answers, metrics.widthPixels).also { activity.setContentView(it) } }
        Thread.sleep(300)
        line("frame while flinging", frames(activity.window) {
            repeat(24) { at -> onMain { list.fling(0, if (at % 8 < 6) 14000 else -14000) }; Thread.sleep(if (at % 3 == 0) 700 else 350) }
        })
        onMain { activity.finish() }; answers.forEach { it.close() }
        File(output, "frames.txt").writeText(report.toString())
    }

    /** One answer with everything in it, light and dark, to look at. */
    @Test fun pictures() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("bench") != null)
        val activity = open()
        val answer = "# Everything\n\nSome **bold**, _emphasis_, `inline/code.ts` and [a link](https://example.com). The area is \\(\\pi r^2\\).\n\n- one\n- two\n  - nested, with words that go on for long enough to wrap onto another line of the page\n1. first\n2. second\n\n> A quote with `code`.\n\n> [!WARNING]\n> Take care.\n\n```ts\nconst a = 1; // note\nawait load(\"x\");\n```\n\n```diff\n-old line\n+new line\n same line\n```\n\n| name | value | note |\n| --- | ---: | --- |\n| `a/b/c.ts` | 12 | fine |\n| b | 7 | **bold** |\n\n---\n\n- [ ] open\n- [x] done\n"
        for ((name, theme) in listOf("light" to MarkitTheme.light, "dark" to MarkitTheme.dark)) onMain {
            val view = MarkitInlineView(activity).apply { this.theme = theme; flavor = MarkitFlavor.AGENT; render(answer) }
            val column = LinearLayout(activity).apply { addView(view, LinearLayout.LayoutParams(1000, LinearLayout.LayoutParams.WRAP_CONTENT)) }
            column.measure(View.MeasureSpec.makeMeasureSpec(1000, View.MeasureSpec.EXACTLY), 0); column.layout(0, 0, 1000, column.measuredHeight)
            val bitmap = Bitmap.createBitmap(1080, column.height + 80, Bitmap.Config.ARGB_8888)
            Canvas(bitmap).apply { drawColor(if (theme.dark) Color.rgb(13, 17, 23) else Color.WHITE); translate(40f, 40f); column.draw(this) }
            File(output, "inline-$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
        onMain { activity.finish() }
    }

    private companion object { const val ROUNDS = 5 }
}
