package dev.markit

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView
import android.widget.TextView
import androidx.recyclerview.widget.RecyclerView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Views that were updated piece by piece must end up exactly like views that got the whole answer at once. */
@RunWith(AndroidJUnit4::class)
class StreamingUpdateTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private lateinit var activity: HostActivity
    private val markdown get() = activity.markdown

    @Before fun open() {
        activity = instrumentation.startActivitySync(
            Intent(instrumentation.targetContext, HostActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as HostActivity
    }
    @After fun close() { onMain { activity.finish() } }

    private fun <T> onMain(work: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(work) }
        return result!!.getOrThrow()
    }

    /** Renders and waits until the views show it. */
    private fun show(source: String, finalized: Boolean, view: MarkitView = markdown) {
        onMain { view.render(source, finalized) }
        Thread.sleep(60)
        instrumentation.waitForIdleSync()
    }

    private fun picture(): Bitmap = onMain {
        hideScrollbars(markdown)
        Bitmap.createBitmap(markdown.width, markdown.height, Bitmap.Config.ARGB_8888).also {
            Canvas(it).apply { drawColor(Color.WHITE); markdown.draw(this) }
        }
    }
    /** They fade with time, so two pictures of the same content can differ in them. */
    private fun hideScrollbars(view: View) {
        view.isVerticalScrollBarEnabled = false; view.isHorizontalScrollBarEnabled = false
        if (view is ViewGroup) for (at in 0 until view.childCount) hideScrollbars(view.getChildAt(at))
    }
    private fun <T : View> all(type: Class<T>, view: View = markdown): List<T> =
        (if (type.isInstance(view)) listOf(type.cast(view)!!) else emptyList()) +
            if (view is ViewGroup) (0 until view.childCount).flatMap { all(type, view.getChildAt(it)) } else emptyList()

    @Test fun piecesEndUpLikeTheWholeAnswer() {
        val answers = listOf(
            "# Title\n\nSome **bold** and `code`, then [a link](https://example.com).\n\n- one\n- two\n  - three\n\n> quoted\n> text\n\nEnd.",
            "Look:\n\n```ts\nconst a = 1; // one\n/* open\nconst b = `text`;\n*/\nconst c = 2;\n```\n\nThen *more*.",
            "| a | b |\n| --- | ---: |\n| 1 | `2` |\n| **3** | 4 |\n\nAfter the table \\(x^2\\) ends.",
            "Setext\n===\n\nA [ref][r] and ~~gone~~.\n\n[r]: https://example.com\n",
        )
        for (answer in answers) for (size in listOf(3, 17)) {
            var at = 0
            while (at < answer.length) { at = minOf(answer.length, at + size); onMain { markdown.render(answer.take(at), false) }; Thread.sleep(12) }
            show(answer, true)
            val streamed = picture()
            onMain { markdown.setDocument(Markit.parse("")) }
            show(answer, true)
            assertTrue("streamed $size at a time: $answer", streamed.sameAs(picture()))
        }
    }

    @Test fun aGrowingCodeBlockKeepsItsPlaceAndItsLines() {
        val lines = (0 until 60).map { "const value$it = \"${"long ".repeat(30)}\";\n" }
        show("```ts\n" + lines.take(30).joinToString(""), false)
        val scroller = onMain { all(HorizontalScrollView::class.java).single() }
        val inner = onMain { all(RecyclerView::class.java).single { it !== markdown } }
        onMain { scroller.scrollTo(200, 0); inner.scrollBy(0, 300) }
        val first = onMain { inner.getChildAt(0) }
        show("```ts\n" + lines.joinToString(""), false)
        onMain {
            assertSame(scroller, all(HorizontalScrollView::class.java).single())
            assertEquals(200, scroller.scrollX)
            assertEquals(300, inner.computeVerticalScrollOffset())
            assertSame(first, inner.getChildAt(0))
            assertEquals(60, inner.adapter!!.itemCount)
        }
    }

    @Test fun anAnswerThatEndedCanStillGrow() {
        show("First.", true)
        show("First.\n\nSecond.", true)
        assertEquals(listOf("First.", "Second."), onMain { all(TextView::class.java).map { it.text.toString().trim() }.filter { it.isNotEmpty() } })
    }

    @Test fun anImageThatLoadsLateAppears() {
        var image: Bitmap? = null
        onMain { markdown.resolveImage = { image } }
        val answer = "![chart](https://example.com/chart.png) shows"
        show(answer, false)
        assertEquals(0, onMain { all(android.widget.ImageView::class.java).size })
        image = Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888)
        show("$answer more", false)
        assertEquals(1, onMain { all(android.widget.ImageView::class.java).size })
    }
}
