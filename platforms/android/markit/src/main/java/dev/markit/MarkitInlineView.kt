package dev.markit

import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Paint
import android.net.Uri
import android.os.SystemClock
import android.util.AttributeSet
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Markdown that sizes itself to its content and never scrolls vertically, for
 * use as a row in a transcript. Code blocks and tables scroll sideways.
 *
 * Parsing, styling and line breaking happen on another thread; this view only
 * swaps in the blocks that changed, and gives views only to blocks near the
 * screen. While streaming call [render] with the whole text so far, or share a
 * [MarkitAnswer] through [answer] and append to that.
 *
 * Nothing is fetched here. Links open through [onLink]; images and diagrams get
 * room when the host asks for it with [MarkitAnswer.setSlotHeight].
 */
class MarkitInlineView @JvmOverloads constructor(context: Context, attrs: AttributeSet? = null) : ViewGroup(context, attrs) {
    var onLink: (String) -> Unit = { url ->
        if (Uri.parse(url).scheme?.lowercase() in setOf("http", "https", "mailto", "tel"))
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }
    /** App references. In the GitHub flavour also `mention`, `issue`, `commit` and `footnote` (its label). */
    var onReference: (MarkitReference) -> Unit = {}
    /** A task box was tapped. Boxes are tappable only while this is set. */
    var onTask: ((MarkitTask) -> Unit)? = null
        set(value) { val changed = (field == null) != (value == null); field = value; if (changed) lookChanged() }
    var onError: (Throwable) -> Unit = {}
    /** A frame is on screen: its height, and the rooms the host may draw in. */
    var onShow: ((MarkitFrame) -> Unit)? = null
    /** A code block or table took over a touch to scroll sideways. */
    var onScrollStart: ((MotionEvent) -> Unit)? = null
    var isTextSelectable = true

    /** Null follows the system's light or dark appearance. */
    var theme: MarkitTheme? = null
        set(value) { if (field != value) { field = value; lookChanged() } }
    /** Null never folds code. */
    var codeCollapse: MarkitCodeCollapse? = null
        set(value) { if (field != value) { field = value; lookChanged() } }
    /** The dialect of the next [render]. */
    var flavor: MarkitFlavor = MarkitFlavor.DEFAULT
        set(value) { if (field != value) { field = value; source = null } }

    /**
     * The host lays the answer out, sets this view's size from its frames and
     * keeps its look. This view only shows them, each once its size is there.
     */
    internal var hosted = false

    /** The answer shown. One made elsewhere is not closed by this view. */
    var answer: MarkitAnswer? = null
        set(value) {
            if (field === value) return
            field?.let { it.onFrame = null; it.onError = null; if (owned) it.close() }
            owned = false; source = null; field = value
            if (value == null) { clear(); return }
            value.onFrame = { frame -> offer(value, frame) }
            value.onError = { error -> post { if (answer === value) onError(error) } }
            value.latest?.let { if (hosted || it.width == width || width == 0) show(it) else requestLayout() } ?: requestLayout()
        }
    private var owned = false
    private var source: String? = null
    private var finalized = false

    var frame: MarkitFrame? = null
        private set
    /** Frames of another height, oldest first, wait for the size that fits them, so no line is ever cut off. */
    private val waiting = ArrayDeque<MarkitFrame>()

    init { setWillNotDraw(false) }

    // MARK: Content

    /** Shows [markdown]. While streaming pass the whole text so far with [finalized] false. */
    fun render(markdown: String, finalized: Boolean = true) {
        if (markdown == source && finalized == this.finalized) return
        val before = source
        if (answer == null || !owned || answer?.flavor != flavor) { answer = MarkitAnswer(flavor); owned = true }
        val answer = answer!!
        if (before != null && markdown.startsWith(before)) answer.append(markdown.substring(before.length), finalized) else answer.replace(markdown, finalized)
        source = markdown; this.finalized = finalized
        if (width > 0) answer.setLook(look(width)) else requestLayout()
    }

    /** How this view lays text out at [width], to prepare answers for it. */
    fun look(width: Int): MarkitLook = cachedLook?.takeIf { it.width == width }
        ?: MarkitLook(theme ?: MarkitTheme.of(context), resources.displayMetrics, width, codeCollapse, onTask != null).also { cachedLook = it }
    private var cachedLook: MarkitLook? = null

    private fun lookChanged() { cachedLook = null; if (width > 0 && !hosted) answer?.setLook(look(width)) }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) { super.onConfigurationChanged(newConfig); lookChanged() }

    private val offered = java.util.concurrent.atomic.AtomicReference<MarkitFrame?>()
    private fun offer(from: MarkitAnswer, frame: MarkitFrame) {
        // Several updates between two frames of the screen are one swap.
        if (offered.getAndSet(frame) != null) return
        post { offered.getAndSet(null)?.let { if (answer === from) take(it) } }
    }

    private fun take(next: MarkitFrame) {
        if (fits(next, height) && (hosted || next.width == width)) { show(next); return }
        waiting.add(next)
        if (!hosted) requestLayout()
        // Whoever sizes this view may have nothing to change.
        removeCallbacks(stopWaiting); postDelayed(stopWaiting, 250)
    }
    private val stopWaiting = Runnable { waiting.lastOrNull()?.let { show(it) } }
    /** A host that works in fractions of a pixel may round the other way. */
    private fun fits(frame: MarkitFrame, height: Int) = kotlin.math.abs(frame.height - height) <= if (hosted) 1 else 0

    private fun clear() { waiting.clear(); frame = null; removeAllViewsInLayout(); mounted.clear(); first = 0; clearSelection(); requestLayout(); invalidate() }

    /** Shows [next] now. Main thread. */
    fun show(next: MarkitFrame) {
        while (waiting.isNotEmpty()) if (waiting.removeFirst() === next) break
        val same = frame === next
        frame = next
        if (!same) { if (isAttachedToWindow) mount() else lastPlace = Int.MIN_VALUE; invalidate(); onShow?.invoke(next) }
    }

    // MARK: Size

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY || width == 0) { setMeasuredDimension(width, MeasureSpec.getSize(heightMeasureSpec)); return }
        val shown = waiting.lastOrNull()?.takeIf { it.width == width } ?: frame?.takeIf { it.width == width }
        val ready = shown ?: answer?.frameNow(look(width))?.also { waiting.clear(); waiting.add(it) }
        setMeasuredDimension(width, resolveSize(ready?.height ?: 0, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        waiting.lastOrNull { fits(it, bottom - top) }?.let { show(it) }
        // In a window the place is known only once everything around this view is laid out.
        if (isAttachedToWindow) lastPlace = Int.MIN_VALUE else mount()
    }

    // MARK: Views for the blocks near the screen

    private var first = 0
    private val mounted = ArrayList<View?>()
    /** Every view that draws [text], whole or in part. */
    private fun covering(text: LaidText) = mounted.filterIsInstance<PieceView>().filter { it.whole === text }
    private val place = IntArray(2)

    private fun mount() {
        val frame = frame ?: return
        val screen = resources.displayMetrics.heightPixels
        var from = 0; var to = frame.height
        if (isTall(frame, screen) && isAttachedToWindow) {
            getLocationInWindow(place)
            // Beyond the edges by half a screen, in steps, so most scrolled pixels change nothing.
            val step = screen / 8
            from = (Math.floorDiv(-place[1], step)) * step - screen / 2
            to = from + 2 * screen + step
        }
        val items = frame.items
        var start = 0
        while (start < items.size && items[start].top + items[start].height < from) start++
        var end = start
        while (end < items.size && items[end].top <= to) end++
        if (mounted.isEmpty() || start >= first + mounted.size || end <= first) { for (view in mounted) drop(view); mounted.clear(); first = start }
        while (mounted.isNotEmpty() && first < start) { drop(mounted.removeAt(0)); first++ }
        while (mounted.isNotEmpty() && first + mounted.size > end) drop(mounted.removeAt(mounted.size - 1))
        while (first > start) { first--; mounted.add(0, null) }
        while (first + mounted.size < end) mounted.add(null)
        for (at in mounted.indices) mounted[at] = bind(mounted[at], items[first + at], frame.look, from, to)
    }

    private fun bind(old: View?, item: Item, look: MarkitLook, from: Int, to: Int): View {
        val block = item.block; val top = item.top; val bottom = top + item.height
        if (block is LaidBlock.Panel) return (old as? PanelView ?: swap(old, PanelView(context, this))).also {
            it.place(block.left, top, block.left + block.width, bottom, 0); it.show(block, look, from - top, to - top)
        }
        return (old as? PieceView ?: swap(old, PieceView(context, this))).also { it.show(item.piece!!, look, (block as LaidBlock.Text).text); it.place(0, top, look.width, bottom, 0) }
    }
    private fun <T : View> swap(old: View?, new: T): T { drop(old); addViewInLayout(new, -1, LayoutParams(0, 0), true); return new }
    private fun drop(view: View?) {
        if (view == null) return
        if (selected?.over(view) == true) clearSelection()
        removeViewInLayout(view)
    }

    override fun onDraw(canvas: Canvas) {
        val frame = frame ?: return
        for ((at, block) in frame.blocks.withIndex()) if (block is LaidBlock.Rule) {
            val middle = frame.tops[at] + frame.look.dp(4f).toFloat()
            line.color = frame.look.theme.rule
            canvas.drawRect(0f, middle, width.toFloat(), middle + frame.look.hairline(frame.look.theme.borderWidth), line)
        }
    }

    private val beforeDraw = ViewTreeObserver.OnPreDrawListener { follow(); true }
    private var lastPlace = Int.MIN_VALUE
    /** What is drawn around the screen is two screens high, so anything shorter than this may as well stay whole. */
    private fun isTall(frame: MarkitFrame, screen: Int) = frame.height > screen * 1.5

    private fun follow() {
        val frame = frame ?: return
        val screen = resources.displayMetrics.heightPixels
        val step = if (!isTall(frame, screen)) 0 else { getLocationInWindow(place); Math.floorDiv(-place[1], screen / 8) }
        if (step == lastPlace) return
        lastPlace = step
        mount()
    }
    override fun onAttachedToWindow() { super.onAttachedToWindow(); lastPlace = Int.MIN_VALUE; viewTreeObserver.addOnPreDrawListener(beforeDraw) }
    override fun onDetachedFromWindow() {
        viewTreeObserver.removeOnPreDrawListener(beforeDraw); removeCallbacks(stopWaiting); clearSelection()
        super.onDetachedFromWindow()
    }

    // MARK: Actions

    private var cachedStyler: Styler? = null
    internal fun styler(look: MarkitLook): Styler = cachedStyler?.takeIf { it.look === look } ?: Styler(look).also { cachedStyler = it }

    internal fun open(target: TargetSpan.Target) = when (target) {
        is TargetSpan.Target.Link -> onLink(target.url)
        is TargetSpan.Target.Reference -> onReference(target.reference)
        is TargetSpan.Target.Task -> onTask?.invoke(target.task) ?: Unit
    }
    internal fun toggleFold(plan: BlockPlan) { answer?.toggleFold(plan) }

    // MARK: Selection

    private class Selected(val piece: PieceView, val text: SelectableText, val uncover: () -> Unit) {
        fun over(view: View): Boolean { var at: Any? = piece; while (at is View) { if (at === view) return true; at = at.parent }; return false }
    }
    private var selected: Selected? = null

    /** Puts a real text view over the text at a point of [piece] and starts selecting there. */
    internal fun select(piece: PieceView, x: Float, y: Float): SelectableText? {
        val strip = (piece.parent as? StripView)?.takeIf { piece.piece is Piece.Lines }
        // A code block is drawn in pieces but read, and so selected, as one text.
        val spot = (if (strip != null) strip.code(piece) else piece.spot(x, y)) ?: return null
        clearSelection()
        val text = SelectableText(context, spot.text)
        val width = if (spot.text.layout.width == Styler.UNWRAPPED) maxOf(spot.width, 1) else spot.text.layout.width
        if (strip != null) {
            // Among the code, so it scrolls sideways with it.
            strip.covered = spot.text; strip.add(text)
            text.place(spot.left, 0, spot.left + width, spot.text.height, 0)
            selected = Selected(piece, text) { strip.covered = null }
        } else {
            val (left, top) = within(piece).let { (x, y) -> x + spot.left to y + spot.top }
            addViewInLayout(text, -1, LayoutParams(0, 0), true)
            text.place(left, top, left + width, top + spot.text.height, 0)
            val views = covering(spot.text) + piece
            views.forEach { it.covered = spot.text }
            selected = Selected(piece, text) { views.forEach { it.covered = null } }
        }
        val end = { post { if (selected?.text === text) clearSelection() }; Unit }
        text.onEnd = end
        text.setOnFocusChangeListener { _, focused -> if (!focused) end() }
        // The text view places the selection where it last saw a finger.
        val now = SystemClock.uptimeMillis(); val inX = x - spot.left; val inY = y - spot.top
        MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, inX, inY, 0).let { text.onTouchEvent(it); it.recycle() }
        text.requestFocus()
        text.performLongClick(inX, inY)
        piece.parent?.requestDisallowInterceptTouchEvent(true)
        return text
    }

    /** Hands [event], which [piece] received, to the text view lying over it. */
    internal fun pass(event: MotionEvent, piece: PieceView, text: SelectableText) {
        if (text.parent == null) return
        val (left, top) = within(piece); val (atLeft, atTop) = within(text)
        MotionEvent.obtain(event).let { it.offsetLocation((left - atLeft).toFloat(), (top - atTop).toFloat()); text.onTouchEvent(it); it.recycle() }
    }

    /** Where [view] is in this view, however far it is scrolled sideways. */
    private fun within(view: View): Pair<Int, Int> {
        var left = 0; var top = 0; var at = view
        while (at !== this) { val parent = at.parent as? View ?: break; left += at.left - parent.scrollX; top += at.top; at = parent }
        return left to top
    }

    internal fun clearSelection() {
        val old = selected ?: return
        selected = null
        old.uncover()
        (old.text.parent as? ViewGroup)?.removeView(old.text)
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) { super.onInitializeAccessibilityNodeInfo(info); info.className = "android.view.ViewGroup" }

    private companion object { val line = Paint() }
}
