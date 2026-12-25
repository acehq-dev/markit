package dev.markit

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.SystemClock
import android.text.Spanned
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.HorizontalScrollView
import android.widget.TextView
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class InlineViewTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private lateinit var activity: InlineActivity
    private val view get() = activity.view
    private val code = (0 until 90).joinToString("\n") { "const value$it = await load($it); // line $it" }

    @Before fun open() {
        activity = instrumentation.startActivitySync(
            Intent(instrumentation.targetContext, InlineActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as InlineActivity
        waitFor("the first layout") { view.width > 0 }
    }
    @After fun close() { onMain { activity.finish() } }

    private fun <T> onMain(work: () -> T): T {
        var result: Result<T>? = null
        instrumentation.runOnMainSync { result = runCatching(work) }
        return result!!.getOrThrow()
    }
    private fun waitFor(what: String, done: () -> Boolean) {
        val end = SystemClock.uptimeMillis() + 5000
        while (!onMain(done)) { assertTrue("Timed out waiting for $what", SystemClock.uptimeMillis() < end); Thread.sleep(8) }
    }
    private fun textOf(frame: MarkitFrame?) = frame?.documents?.joinToString("\n") { it.text.trimEnd('\n') } ?: ""
    /** Renders and waits until the view shows exactly this, at its full height. */
    private fun show(source: String, finalized: Boolean = true) {
        onMain { view.render(source, finalized) }
        val expected = MarkitStream(MarkitFlavor.AGENT).use { it.append(source, finalized).documents.joinToString("\n") { document -> document.text.trimEnd('\n') } }
        waitFor("the answer to show") { textOf(view.frame) == expected && view.height == view.frame!!.height }
        instrumentation.waitForIdleSync()
    }
    private fun picture(of: View = view): Bitmap = onMain {
        Bitmap.createBitmap(of.width, minOf(of.height, 4000), Bitmap.Config.ARGB_8888).also { Canvas(it).apply { drawColor(Color.WHITE); of.draw(this) } }
    }
    private fun <T : View> all(type: Class<T>) = onMain { all(type, view) }
    private fun touch(on: View, x: Float, y: Float, hold: Long = 0) {
        val place = IntArray(2); onMain { on.getLocationOnScreen(place) }
        val down = SystemClock.uptimeMillis()
        fun send(action: Int) = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, place[0] + x, place[1] + y, 0).let { instrumentation.sendPointerSync(it); it.recycle() }
        send(MotionEvent.ACTION_DOWN); if (hold > 0) Thread.sleep(hold); send(MotionEvent.ACTION_UP)
        instrumentation.waitForIdleSync()
    }
    /** The middle of [word] as drawn, in the view that draws it. */
    private fun find(word: String): Triple<PieceView, Float, Float> = onMain {
        for (piece in all(PieceView::class.java, view)) for (y in 0 until piece.height step 8) for (x in 0 until piece.width step 24) {
            val spot = piece.spot(x.toFloat(), y.toFloat()) ?: continue
            val at = spot.text.layout.text.indexOf(word); if (at < 0) continue
            val layout = spot.text.layout; val line = layout.getLineForOffset(at)
            return@onMain Triple(piece, spot.left + (layout.getPrimaryHorizontal(at) + layout.getPrimaryHorizontal(at + word.length - 1)) / 2, spot.top + (layout.getLineTop(line) + layout.getLineBottom(line)) / 2f)
        }
        throw AssertionError("$word is not drawn")
    }

    @Test fun piecesEndUpLikeTheWholeAnswer() {
        val answers = listOf(
            "# Title\n\nSome **bold** and `code`, then [a link](https://example.com).\n\n- one\n- two\n  - three\n\n> quoted\n> text\n\nEnd.",
            "Look:\n\n```ts\n$code\n```\n\nThen *more*.\n\n---\n\n```diff\n-old\n+new\n same\n```",
            "| a | b |\n| --- | ---: |\n" + (0 until 30).joinToString("\n") { "| row $it | `value/$it` |" } + "\n\nAfter the table \\(x^2\\) ends.",
            "> [!WARNING]\n> Careful **now**\n\n- [ ] open\n- [x] done\n\nA note[^1].\n\n[^1]: The note.",
        )
        for (answer in answers) for (size in listOf(7, 90)) {
            var at = 0
            while (at < answer.length) { at = minOf(answer.length, at + size); onMain { view.render(answer.take(at), false) }; Thread.sleep(3) }
            show(answer)
            val streamed = picture()
            onMain { view.answer = null; view.render("other") }
            show(answer)
            assertTrue("streamed $size at a time: ${answer.take(40)}", streamed.sameAs(picture()))
        }
    }

    @Test fun textThatDidNotChangeKeepsItsViews() {
        show("First paragraph.\n\nSecond", false)
        val before = all(PieceView::class.java); val first = onMain { before[0].piece }
        show("First paragraph.\n\nSecond one grows.\n\nThird", false)
        val after = all(PieceView::class.java)
        assertSame(before[0], after[0]); assertSame(first, onMain { after[0].piece })
        assertSame(before[1], after[1]); assertEquals(3, after.size)
    }

    @Test fun aGrowingCodeBlockLaysOutOnlyItsLastLines() {
        onMain { view.codeCollapse = null }
        val lines = code.lines()
        show("```ts\n" + lines.take(62).joinToString("\n"), false)
        val before = onMain { (view.frame!!.blocks.single() as LaidBlock.Panel).pieces }
        show("```ts\n" + lines.take(63).joinToString("\n"), false)
        val after = onMain { (view.frame!!.blocks.single() as LaidBlock.Panel).pieces }
        for (at in 0 until before.size - 1) assertSame(before[at], after[at])
        assertNotSame(before.last(), after[before.size - 1])
    }

    @Test fun aGrowingParagraphRedrawsOnlyItsLastLines() {
        val words = "Words that wrap over the lines of a page, one after another. "
        show(words.repeat(20), false)
        val before = onMain { (view.frame!!.blocks.single() as LaidBlock.Text).slices }
        show(words.repeat(20) + "More", false)
        val after = onMain { (view.frame!!.blocks.single() as LaidBlock.Text).slices }
        assertTrue(before.size > 2)
        for (at in 0 until before.size - 1) assertSame(before[at], after[at])
        assertNotSame(before.last(), after[before.size - 1])
    }

    @Test fun aWideCodeBlockKeepsItsSidewaysPlaceWhileItGrows() {
        val wide = "const text = \"${"long ".repeat(40)}\";"
        show("```ts\n$wide", false)
        val scroller = all(HorizontalScrollView::class.java).single()
        onMain { scroller.scrollTo(300, 0) }
        show("```ts\n$wide\n$wide", false)
        assertSame(scroller, all(HorizontalScrollView::class.java).single()); assertEquals(300, onMain { scroller.scrollX })
    }

    @Test fun longCodeFoldsAndUnfolds() {
        show("```ts\n$code\n```\n\nAfter.")
        val folded = onMain { view.height }
        val labels = all(LabelView::class.java)
        assertEquals(listOf("Copy code", "Show all 90 lines"), onMain { labels.map { it.contentDescription.toString() } })
        onMain { labels[1].performClick() }
        waitFor("the block to open") { view.height > folded * 2 }
        assertEquals("Collapse", onMain { all(LabelView::class.java, view).last().contentDescription.toString() })
        onMain { all(LabelView::class.java, view).last().performClick() }
        waitFor("the block to fold") { view.height == folded }
    }

    @Test fun copyTakesTheWholeBlockEvenWhenFolded() {
        show("```ts\n$code\n```")
        onMain { all(LabelView::class.java, view).first().performClick() }
        val clipboard = instrumentation.targetContext.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        assertEquals(code, onMain { clipboard.primaryClip!!.getItemAt(0).text.toString() })
    }

    @Test fun onlyBlocksNearTheScreenHaveViews() {
        show((0 until 400).joinToString("\n\n") { "Paragraph $it with some words in it." })
        assertTrue(all(PieceView::class.java).size in 20..200)
        onMain { activity.scroller.scrollTo(0, view.height) }
        waitFor("the end to be drawn") { all(PieceView::class.java, view).any { it.whole!!.layout.text.toString() == "Paragraph 399 with some words in it." } }
        assertTrue(all(PieceView::class.java).size in 20..200)
        find("399")
    }

    @Test fun tappingOpensLinksReferencesAndTasks() {
        val opened = ArrayList<String>()
        onMain { view.onLink = { opened.add(it) }; view.onReference = { opened.add("${it.kind} ${it.target}") }; view.onTask = { opened.add("${it.offset} ${it.checked}") } }
        val source = "A [website](https://example.com/a) here[^n].\n\n- [ ] todo\n\n| a |\n| --- |\n| [cell](https://example.com/b) |\n\n[^n]: Note."
        show(source)
        find("website").let { (piece, x, y) -> touch(piece, x, y) }
        find("cell").let { (piece, x, y) -> touch(piece, x, y) }
        val (piece, _, y) = find("todo")
        val box = onMain { val text = piece.whole!!.layout; val at = (text.text as Spanned).getSpans(0, text.text.length, TargetSpan::class.java).first(); text.getPrimaryHorizontal((text.text as Spanned).getSpanStart(at)) + 6 }
        touch(piece, box, y)
        assertEquals(listOf("https://example.com/a", "https://example.com/b", "${source.indexOf("[ ]") + 1} true"), opened)
    }

    @Test fun holdingSelectsAWordWithoutMovingIt() {
        show("Some words that go on for a while. ".repeat(12) + "Then one to select, and **bold** ones after it. " + "Some words that go on for a while. ".repeat(12) + "Last.")
        val before = picture()
        val (piece, x, y) = find("select")
        touch(piece, x, y, hold = 700)
        waitFor("a selection") { all(TextView::class.java, view).singleOrNull()?.hasSelection() == true }
        val text = all(TextView::class.java).single()
        assertEquals("select", onMain { text.text.substring(text.selectionStart, text.selectionEnd) })
        val laid = onMain { piece.whole!!.layout }
        assertEquals(onMain { (0 until laid.lineCount).map { laid.getLineStart(it) to laid.getLineTop(it) } }, onMain { (0 until text.layout.lineCount).map { text.layout.getLineStart(it) to text.layout.getLineTop(it) } })
        // Clear of the system's Copy bar, which floats beside the selection.
        find("Last").let { (at, inX, inY) -> touch(at, inX, inY) }
        waitFor("the selection to end") { all(TextView::class.java, view).isEmpty() }
        assertTrue(before.sameAs(picture()))
    }

    @Test fun holdingCodeSelectsInTheWholeBlockWithoutMovingIt() {
        val source = (0 until 20).joinToString("\n") { "const value$it = await load($it, { wide: true, enough: \"to scroll sideways\" })" }
        show("Before.\n\n```ts\n$source\n```\n\nAfter.")
        val before = picture()
        val (piece, x, y) = find("value14")
        touch(piece, x, y, hold = 700)
        waitFor("a selection") { all(TextView::class.java, view).singleOrNull()?.hasSelection() == true }
        val text = all(TextView::class.java).single()
        assertEquals("value14", onMain { text.text.substring(text.selectionStart, text.selectionEnd) })
        assertEquals(source, onMain { text.text.toString() })
        val panel = onMain { view.frame!!.blocks.filterIsInstance<LaidBlock.Panel>().single() }
        val drawn = panel.pieces.flatMapIndexed { at, one -> (one as Piece.Lines).text.layout.let { laid -> (0 until laid.lineCount).map { panel.tops[at] + laid.getLineBaseline(it) } } }
        assertEquals(drawn, onMain { (0 until text.layout.lineCount).map { text.top + text.layout.getLineBaseline(it) } })
        find("After").let { (at, inX, inY) -> touch(at, inX, inY) }
        waitFor("the selection to end") { all(TextView::class.java, view).isEmpty() }
        assertTrue(before.sameAs(picture()))
    }

    @Test fun theHostGetsRoomForImagesAndDiagrams() {
        val answer = MarkitAnswer(MarkitFlavor.AGENT)
        val metrics = instrumentation.targetContext.resources.displayMetrics
        val look = MarkitLook(MarkitTheme.light, metrics, 900, hostDraws = true)
        answer.replace("![chart](https://example.com/c.png)\n\n```mermaid\ngraph TD; A-->B;\n```\n\nEnd.")
        val frame = answer.frameNow(look)!!
        assertEquals(listOf("image" to "https://example.com/c.png", "diagram" to "mermaid"), frame.slots.map { it.kind to it.name })
        assertTrue(frame.blocks.any { it is LaidBlock.Panel })
        val made = java.util.concurrent.LinkedBlockingQueue<MarkitFrame>()
        answer.onFrame = { made.add(it) }
        answer.setSlotHeight(frame.slots[1].key, 333)
        val next = made.poll(5, java.util.concurrent.TimeUnit.SECONDS)!!
        assertEquals(333, next.slots[1].height); assertTrue(next.blocks.none { it is LaidBlock.Panel })
        answer.close()
    }

    @Test fun formulasStandOnTheLineOfTheTextAroundThem() {
        for (formula in listOf("x", "\\frac{a}{b}x", "y_{j}x")) {
            show("x \\($formula\\)")
            val page = picture(); val letter = (7 * instrumentation.targetContext.resources.displayMetrics.density).toInt()
            fun bottom(columns: IntRange) = (page.height - 1 downTo 0).first { y -> columns.any { Color.green(page.getPixel(it, y)) < 128 } }
            val right = (page.width - 1 downTo 0).first { x -> (0 until page.height).any { Color.green(page.getPixel(x, it)) < 128 } }
            assertTrue(formula, right > 2 * letter)
            assertEquals(formula, bottom(0..letter).toFloat(), bottom(right - letter / 2..right).toFloat(), 2.5f)
        }
    }

    @Test fun aFittedTableStaysInsideThePage() {
        onMain { view.theme = MarkitTheme.light.copy(tableColumns = MarkitTableColumns.FITTED) }
        show("| Name | What it does |\n| --- | --- |\n| `packages/client/src/api.ts` | ${"It explains a lot of things. ".repeat(6)} |")
        val table = onMain { view.frame!!.blocks.single() as LaidBlock.Panel }
        assertEquals(onMain { view.width }, table.contentWidth)
        assertTrue(all(HorizontalScrollView::class.java).isEmpty())
    }

    /** What a screen reader stops on, in the order it steps through the page. */
    private fun heard(): List<String> {
        fun read(node: AccessibilityNodeInfo): List<String> = listOfNotNull((node.contentDescription ?: node.text)?.toString()?.takeIf { node.isVisibleToUser && (node.isScreenReaderFocusable || node.isClickable) }) +
            (0 until node.childCount).mapNotNull { node.getChild(it) }.flatMap { read(it) }
        val automation = instrumentation.uiAutomation
        // Tests see every view; a screen reader only those that matter to it.
        automation.serviceInfo = automation.serviceInfo.apply { flags = flags and AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS.inv() }
        val end = SystemClock.uptimeMillis() + 5000
        while (true) {
            val page = automation.rootInActiveWindow
            if (page?.packageName == instrumentation.targetContext.packageName) return read(page)
            assertTrue("Timed out waiting for the page to read", SystemClock.uptimeMillis() < end); Thread.sleep(8)
        }
    }

    @Test fun aScreenReaderReadsEveryBlockOnceInOrder() {
        onMain { view.codeCollapse = null }
        val wide = "val timer = clock.elapsedRealtime() + " + "delay + ".repeat(20) + "0"
        show("# Title\n\nA paragraph with [a link](https://example.com).\n\n- one\n- two\n\n```kotlin\nval short = 1\n```\n\n```kotlin\n$wide\n```\n\n| Test | Result |\n| --- | --- |\n| queue | passed |\n\nEnd.")
        assertEquals(
            listOf("Title", "A paragraph with a link.", "• one\n• two", "Copy code", "val short = 1", "Copy code", wide, "Test, Result\nqueue, passed", "End."),
            heard(),
        )
    }

    @Test fun aScreenReaderReadsALongTextOnce() {
        val long = "Every word of this is one thing to read. ".repeat(60).trim()
        show(long)
        assertTrue(all(PieceView::class.java).size > 1)
        assertEquals(listOf(long), heard())
    }

    @Test fun aFinishedAnswerCanStillGrow() {
        show("First.", true); show("First.\n\nSecond.", true); show("Other.", true)
        assertEquals("Other.", onMain { (all(PieceView::class.java, view).single().whole!!).layout.text.toString() })
    }
}
