package dev.markit

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Build
import android.os.Bundle
import android.text.Layout
import android.text.Spanned
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import kotlin.math.abs

/** Draws one [Piece]. It has no layout or text of its own to work out, so showing one costs a redraw. */
@SuppressLint("ViewConstructor")
internal class PieceView(context: Context, private val host: MarkitInlineView) : View(context) {
    var piece: Piece? = null
        private set
    private var look: MarkitLook? = null
    /** The text this is a slice of, as it is now. */
    var whole: LaidText? = null
        private set
    /** Text a text view shows on top while it is being selected. */
    var covered: LaidText? = null
        set(value) { if (field !== value) { field = value; invalidate() } }

    init {
        // Android leaves out a view that only draws.
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_YES
        // Inside a scroll view TalkBack would read all blocks as one, without their links.
        if (Build.VERSION.SDK_INT >= 28) isScreenReaderFocusable = true
    }

    class Spot(val text: LaidText, val left: Int, val top: Int, val width: Int)

    fun show(piece: Piece, look: MarkitLook, whole: LaidText? = null) {
        if (covered != null && (this.piece !== piece || this.whole !== whole)) host.clearSelection()
        this.whole = whole
        if (this.piece === piece && this.look === look) return
        this.piece = piece; this.look = look
        invalidate()
    }

    // MARK: Drawing

    override fun onDraw(canvas: Canvas) {
        val look = look ?: return
        when (val piece = piece) {
            is Piece.Words -> {
                canvas.save(); canvas.clipRect(0, 0, width, height); canvas.translate(0f, -piece.top.toFloat())
                draw(canvas, piece.text, piece.top, piece.top + piece.height, covered = covered != null)
                canvas.restore()
            }
            is Piece.Lines -> { canvas.save(); canvas.translate(paddingLeft.toFloat(), 0f); draw(canvas, piece.text); canvas.restore() }
            is Piece.Rows -> {
                val theme = look.theme; val border = look.hairline(theme.borderWidth).toFloat()
                for ((at, row) in piece.rows.withIndex()) {
                    val top = row.top.toFloat(); val bottom = top + row.height
                    if (row.header) { fill.color = theme.tableHeaderBackground; canvas.drawRect(0f, top, piece.width.toFloat(), bottom, fill) }
                    if (at < piece.rows.size - 1 || !piece.last) { fill.color = theme.tableBorder; canvas.drawRect(0f, bottom - border, piece.width.toFloat(), bottom, fill) }
                    for (cell in row.cells) {
                        canvas.save(); canvas.translate(cell.left.toFloat(), top + cell.top)
                        draw(canvas, cell.text)
                        canvas.restore()
                    }
                }
            }
            null -> Unit
        }
    }

    private fun draw(canvas: Canvas, text: LaidText, from: Int = 0, to: Int = Int.MAX_VALUE, covered: Boolean = text === this.covered || piece is Piece.Lines && this.covered != null) {
        for (band in text.bands) {
            if (band.bottom <= from || band.top >= to) continue
            fill.color = band.ink
            if (band.right < 0) canvas.drawRect(-paddingLeft.toFloat(), band.top, (width - paddingLeft).toFloat(), band.bottom, fill)
            else if (band.radius > 0) { box.set(band.left, band.top, band.right, band.bottom); canvas.drawRoundRect(box, band.radius, band.radius, fill) }
            else canvas.drawRect(band.left, band.top, band.right, band.bottom, fill)
        }
        if (!covered) text.layout.draw(canvas)
    }

    // MARK: Touch

    fun spot(x: Float, y: Float): Spot? = when (val piece = piece) {
        is Piece.Words -> Spot(whole ?: piece.text, 0, -piece.top, width)
        is Piece.Lines -> piece.text.layout.let { layout -> Spot(piece.text, paddingLeft, 0, (0 until layout.lineCount).maxOf { layout.getLineMax(it) }.toInt() + 1) }
        is Piece.Rows -> piece.rows.firstOrNull { y >= it.top && y < it.top + it.height }?.let { row ->
            row.cells.lastOrNull { x >= it.left }?.let { Spot(it.text, it.left, row.top + it.top, it.width) }
        }
        null -> null
    }

    private fun target(x: Float, y: Float): TargetSpan? {
        val spot = spot(x, y)?.takeIf { it.text.hasTargets } ?: return null
        val layout = spot.text.layout; val inX = x - spot.left; val inY = y - spot.top
        if (inY < 0 || inY >= layout.height) return null
        val line = layout.getLineForVertical(inY.toInt())
        // Beside the text is not on it, but a fingertip is wide.
        val slack = 4 * resources.displayMetrics.density
        if (inX < layout.getLineLeft(line) - slack || inX > layout.getLineRight(line) + slack) return null
        val offset = layout.getOffsetForHorizontal(line, inX)
        return (layout.text as Spanned).getSpans(offset, offset, TargetSpan::class.java).firstOrNull()
    }

    private var downX = 0f; private var downY = 0f
    private var pressed: TargetSpan? = null
    private val hold = Runnable { pressed = null; selecting = host.select(this, downX, downY) }
    /** The text view that took this touch over: it gets the rest, so dragging on extends the selection. */
    private var selecting: SelectableText? = null

    @SuppressLint("ClickableViewAccessibility") // Links have their own accessibility actions.
    override fun onTouchEvent(event: MotionEvent): Boolean {
        selecting?.let { text ->
            val ended = event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL
            if (event.actionMasked != MotionEvent.ACTION_DOWN) { host.pass(event, this, text); if (ended) selecting = null; return true }
            selecting = null
        }
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x; downY = event.y; pressed = target(event.x, event.y)
                host.clearSelection()
                if (host.isTextSelectable) postDelayed(hold, ViewConfiguration.getLongPressTimeout().toLong())
                return pressed != null || host.isTextSelectable
            }
            MotionEvent.ACTION_MOVE -> {
                val slop = ViewConfiguration.get(context).scaledTouchSlop
                if (abs(event.x - downX) > slop || abs(event.y - downY) > slop) { pressed = null; removeCallbacks(hold) }
            }
            MotionEvent.ACTION_UP -> { removeCallbacks(hold); pressed?.let { playSoundEffect(android.view.SoundEffectConstants.CLICK); host.open(it.target) }; pressed = null }
            MotionEvent.ACTION_CANCEL -> { removeCallbacks(hold); pressed = null }
        }
        return true
    }

    override fun onDetachedFromWindow() { removeCallbacks(hold); super.onDetachedFromWindow() }

    // MARK: Accessibility

    private fun texts(): List<LaidText> = when (val piece = piece) {
        // A long text is one thing to read, however many views draw it.
        is Piece.Words -> if (piece.firstLine == 0) listOf(whole ?: piece.text) else emptyList()
        is Piece.Lines -> listOf(piece.text)
        is Piece.Rows -> piece.rows.flatMap { row -> row.cells.map { it.text } }
        null -> emptyList()
    }
    private fun targets(): List<Pair<String, TargetSpan>> = texts().filter { it.hasTargets }.flatMap { laid ->
        val text = laid.layout.text as Spanned
        text.getSpans(0, text.length, TargetSpan::class.java).map { sourceText(text, text.getSpanStart(it), text.getSpanEnd(it)) to it }
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if ((piece as? Piece.Words)?.firstLine ?: 0 > 0) { info.isVisibleToUser = false; return }
        info.className = "android.widget.TextView"
        info.text = when (val piece = piece) {
            is Piece.Rows -> piece.rows.joinToString("\n") { row -> row.cells.joinToString(", ") { plainText(it.text.layout.text) } }
            else -> texts().joinToString("\n") { plainText(it.layout.text) }
        }
        for ((at, target) in targets().withIndex()) if (at < MOST_ACTIONS) info.addAction(AccessibilityNodeInfo.AccessibilityAction(ACTIONS + at, target.first))
        if (host.isTextSelectable) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_LONG_CLICK)
    }
    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        if (action in ACTIONS until ACTIONS + MOST_ACTIONS) { targets().getOrNull(action - ACTIONS)?.let { host.open(it.second.target); return true } }
        if (action == AccessibilityNodeInfo.ACTION_LONG_CLICK && host.isTextSelectable) {
            host.select(this, 0f, 0f)?.let { text -> MotionEvent.obtain(0, 0, MotionEvent.ACTION_CANCEL, 0f, 0f, 0).let { text.onTouchEvent(it); it.recycle() } }
            return true
        }
        return super.performAccessibilityAction(action, arguments)
    }

    private companion object {
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        val box = RectF()
        const val ACTIONS = 0x4d4b0000
        const val MOST_ACTIONS = 32
    }
}

/** A short text that is pressed, such as Copy. Cheaper than a button and read out like one. */
@SuppressLint("ViewConstructor")
internal class LabelView(context: Context) : View(context) {
    private var text: Layout? = null
    private var atEnd = false

    fun show(text: Layout, atEnd: Boolean) {
        if (this.text === text) return
        this.text = text; this.atEnd = atEnd
        contentDescription = text.text
        invalidate()
    }
    override fun onDraw(canvas: Canvas) {
        val text = text ?: return
        canvas.save()
        canvas.translate(if (atEnd) (width - text.width).toFloat() else 0f, (height - text.height) / 2f)
        text.draw(canvas)
        canvas.restore()
    }
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.Button"
    }
}
