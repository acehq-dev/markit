package dev.markit

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Debug
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Main-thread time and pictures of whole answers, for comparing two builds of this library.
 * Runs only when asked: `adb shell am instrument -w -e bench 1 -e class dev.markit.RenderBench ...`.
 * `-e only mixed` runs one answer and `-e trace 1` also saves a method trace of it.
 * Writes to the test app's external files folder.
 */
@RunWith(AndroidJUnit4::class)
class RenderBench {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val output = File(instrumentation.targetContext.getExternalFilesDir(null), "bench").apply { mkdirs() }

    private fun <T> onMain(work: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(work) }
        return result!!.getOrThrow()
    }

    @Test fun streamingAndOpening() {
        val asked = InstrumentationRegistry.getArguments()
        assumeTrue(asked.getString("bench") != null)
        val code = (0 until 600).map { "export const step$it = async (id: string) => (await load(id, { n: $it })) ?? null; // $it\n" }
        val list = (0 until 160).map { "- item $it with `code$it` and **bold** words that run on a little\n" }
        val table = listOf("| name | value | note |\n| --- | ---: | --- |\n") + (0 until 80).map { "| row $it | ${it * 7} | `note$it` text |\n" }
        val mixed = (0 until 5).joinToString("") { part ->
            "## Part $part\n\nSome **bold** text, _emphasis_, `inline` and [a link](https://example.com/$part). " + "Words that wrap over lines. ".repeat(6) +
                "\n\n- one\n- two\n  - nested $part\n\n> A quote with `code`.\n\n```swift\nlet value$part = [1, 2, 3].map { \$0 * $part } // note\nprint(value$part)\n```\n\n"
        } + "The area is \\(\\pi r^2\\) and the sum \\(\\sum_{i=0}^{n} x_i\\) grows.\n\n".repeat(4)
        val report = StringBuilder()
        for ((name, steps) in listOf(
            "code" to listOf("Here it is:\n\n```ts\n") + code.chunked(5).map { it.joinToString("") },
            "list" to list.chunked(2).map { it.joinToString("") }, "table" to table, "mixed" to mixed.chunked(40),
        )) {
            if (asked.getString("only").let { it != null && it != name }) continue
            stream(name, steps) // Leaves the runtime's compiler warm, so the measured round is the code and not its compilation.
            if (asked.getString("trace") != null) Debug.startMethodTracingSampling(File(output, "$name.trace").path, 64 shl 20, 200)
            report.append(stream(name, steps)).append('\n')
            Debug.stopMethodTracing()
        }
        File(output, "times.txt").writeText(report.toString())
    }

    private fun stream(name: String, steps: List<String>): String {
        val activity = instrumentation.startActivitySync(
            Intent(instrumentation.targetContext, HostActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as HostActivity
        Thread.sleep(300)
        val source = StringBuilder(); val times = ArrayList<Double>()
        for ((index, step) in steps.withIndex()) {
            source.append(step); val text = source.toString()
            val before = onMain { Debug.threadCpuTimeNanos().also { activity.markdown.render(text, index == steps.size - 1) } }
            Thread.sleep(40)
            times.add((onMain { Debug.threadCpuTimeNanos() } - before) / 1e6)
            if (index == steps.size / 3) { Thread.sleep(200); pictures(activity.markdown, "$name-part") }
        }
        Thread.sleep(300)
        pictures(activity.markdown, "$name-whole")
        onMain { activity.finish() }
        val late = times.takeLast(maxOf(1, times.size / 10))
        return "%s: main thread %.0f ms over %d updates, late update %.2f ms".format(name, times.sum(), times.size, late.average())
    }

    private fun pictures(view: MarkitView, name: String) {
        for (page in 0 until 3) {
            onMain {
                val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
                Canvas(bitmap).apply { drawColor(Color.WHITE); view.draw(this) }
                File(output, "$name-$page.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
                view.scrollBy(0, view.height * 3 / 4)
            }
            Thread.sleep(150)
        }
        onMain { view.scrollToPosition(0) }
        Thread.sleep(150)
    }
}
