package dev.markit

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.HorizontalScrollView

/** The pieces of a code block or table, of which only those near the screen have views. */
@SuppressLint("ViewConstructor")
internal class StripView(context: Context, private val host: MarkitInlineView) : ViewGroup(context) {
    private var block: LaidBlock.Panel? = null
    private var look: MarkitLook? = null
    private var first = 0
    private val shown = ArrayList<PieceView>()

    /** Shows the pieces between [from] and [to], in pixels from the top of the first one. */
    fun show(block: LaidBlock.Panel, look: MarkitLook, from: Int, to: Int) {
        if (covered != null && this.block !== block) host.clearSelection()
        this.block = block; this.look = look
        var start = 0
        while (start < block.pieces.size && block.tops[start] + block.pieces[start].height < from) start++
        var end = start
        while (end < block.pieces.size && block.tops[end] <= to) end++
        if (shown.isEmpty() || start >= first + shown.size || end <= first) { clear(); first = start }
        while (shown.isNotEmpty() && first < start) { removeViewInLayout(shown.removeAt(0)); first++ }
        while (shown.isNotEmpty() && first + shown.size > end) removeViewInLayout(shown.removeAt(shown.size - 1))
        while (first > start) { first--; shown.add(0, add()) }
        while (first + shown.size < end) shown.add(add())
        // Wider than the text and only ever doubled, so a longer line does not redraw every other one. This view cuts it off.
        var width = block.width
        while (width < block.contentWidth) width *= 2
        if (block.table != null) width = block.contentWidth
        for ((at, view) in shown.withIndex()) {
            val piece = block.pieces[first + at]; val top = block.tops[first + at]
            view.show(piece, look)
            // Bands of a changed line reach past the text, to the edges of the block.
            view.place(0, top, width, top + piece.height, block.piecesLeft)
        }
    }
    private fun add() = PieceView(context, host).also { it.covered = covered; addViewInLayout(it, -1, LayoutParams(0, 0), true) }
    private fun clear() { shown.forEach { removeViewInLayout(it) }; shown.clear(); first = 0 }

    /** The whole code, while a text view shows it on top. */
    var covered: LaidText? = null
        set(value) { field = value; shown.forEach { it.covered = value } }

    /** All the code shown, as one text whose lines are where the pieces draw them. */
    fun code(at: PieceView): PieceView.Spot? {
        val block = block ?: return null; val look = look ?: return null
        val first = block.pieces.firstOrNull() as? Piece.Lines ?: return null; val last = block.pieces.last() as Piece.Lines
        val styler = host.styler(look)
        val text = styler.layCode(styler.code(block.document, block.plan.start + first.start, block.plan.start + last.end))
        return PieceView.Spot(text, block.piecesLeft, -at.top, block.contentWidth - 2 * block.piecesLeft + 1)
    }
    fun add(text: View) { addViewInLayout(text, -1, LayoutParams(0, 0), true) }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) = Unit
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(block?.let { maxOf(it.contentWidth, it.width) } ?: 0, block?.let { it.height - it.piecesTop } ?: 0)
}

/** The frame around code or a table, its header, and sideways scrolling when the content is wider. */
@SuppressLint("ViewConstructor")
internal class PanelView(context: Context, private val host: MarkitInlineView) : ViewGroup(context) {
    private val strip = StripView(context, host)
    private var scroller: Scroller? = null
    private var copy: LabelView? = null
    private var toggle: LabelView? = null
    private var block: LaidBlock.Panel? = null
    private var look: MarkitLook? = null
    private val copied = Runnable { labelCopy(false) }

    private inner class Scroller(context: Context) : HorizontalScrollView(context) {
        init { isHorizontalScrollBarEnabled = false; overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS }
        // A selection starts in text the reader sees; showing the start of the code instead would move it away.
        override fun requestChildFocus(child: View?, focused: View?) { val left = scrollX; super.requestChildFocus(child, focused); scrollX = left }
        override fun onInterceptTouchEvent(event: MotionEvent): Boolean = super.onInterceptTouchEvent(event).also { if (it) host.onScrollStart?.invoke(event) }
    }

    init { setWillNotDraw(false); clipChildren = true; addViewInLayout(strip, -1, LayoutParams(0, 0), true) }

    fun show(block: LaidBlock.Panel, look: MarkitLook, from: Int, to: Int) {
        val fresh = this.block !== block || this.look !== look
        this.block = block; this.look = look
        strip.show(block, look, from - block.piecesTop, to - block.piecesTop)
        if (!fresh) return
        val width = block.width; val theme = look.theme
        val wide = block.contentWidth > width
        if (wide && scroller == null) {
            removeViewInLayout(strip)
            scroller = Scroller(context).also { it.addView(strip, ViewGroup.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT)); addViewInLayout(it, 0, LayoutParams(0, 0), true) }
        } else if (!wide) scroller?.let { gone ->
            gone.removeView(strip); removeViewInLayout(gone); scroller = null
            addViewInLayout(strip, 0, LayoutParams(0, 0), true)
        }
        (scroller ?: strip).let { it.forceLayout(); strip.forceLayout(); it.place(0, block.piecesTop, width, block.height, 0) }
        val bar = look.dp(theme.codeHeaderHeight); val side = look.dp(theme.codeInsetSide)
        if (block.title != null) {
            val copy = copy ?: LabelView(context).also { view ->
                copy = view; addViewInLayout(view, -1, LayoutParams(0, 0), true)
                view.setOnClickListener { copyCode() }
                labelCopy(false)
            }
            copy.place(width - side - look.dp(64f), 0, width - side, bar, 0)
        } else copy?.let { removeViewInLayout(it); copy = null }
        if (block.toggle != null) {
            val toggle = toggle ?: LabelView(context).also { view ->
                toggle = view; addViewInLayout(view, -1, LayoutParams(0, 0), true)
                view.setOnClickListener { this.block?.let { host.toggleFold(it.plan) } }
            }
            toggle.show(block.toggle, atEnd = false)
            toggle.place(side, block.height - bar, width - side, block.height, 0)
        } else toggle?.let { removeViewInLayout(it); toggle = null }
        invalidate()
    }

    private fun labelCopy(done: Boolean) {
        val look = look ?: return
        val view = copy ?: return
        view.show(host.styler(look).caption(if (done) "Copied" else "Copy", look.dp(64f)), atEnd = true)
        view.contentDescription = if (done) "Copied" else "Copy code"
    }
    private fun copyCode() {
        val block = block ?: return
        (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("Code", block.document.source(block.plan.start, block.plan.end)))
        labelCopy(true)
        removeCallbacks(copied); postDelayed(copied, 1500)
    }

    private val outline = Path(); private val box = RectF()

    override fun dispatchDraw(canvas: Canvas) {
        val block = block ?: return; val look = look ?: return; val theme = look.theme
        val table = block.table != null
        val right = (if (table) minOf(block.contentWidth, block.width) else block.width).toFloat(); val bottom = height.toFloat()
        val radius = look.dp(theme.codeCornerRadius).toFloat(); val border = look.hairline(theme.borderWidth).toFloat()
        box.set(0f, 0f, right, bottom)
        outline.rewind(); outline.addRoundRect(box, radius, radius, Path.Direction.CW)
        canvas.save(); canvas.clipPath(outline)
        fill.color = theme.codeBackground; canvas.drawRect(box, fill)
        if (!table) {
            val bar = look.dp(theme.codeHeaderHeight).toFloat()
            fill.color = theme.codeHeaderBackground; canvas.drawRect(0f, 0f, right, bar, fill)
            fill.color = theme.codeBorder; canvas.drawRect(0f, bar, right, bar + border, fill)
            block.title?.let { title ->
                canvas.save(); canvas.translate(look.dp(theme.codeInsetSide).toFloat(), (bar - title.height) / 2f); title.draw(canvas); canvas.restore()
            }
            if (block.toggle != null) canvas.drawRect(0f, bottom - bar - border, right, bottom - bar, fill.apply { color = theme.codeBorder })
        }
        super.dispatchDraw(canvas)
        canvas.restore()
        if (border > 0) {
            line.color = if (table) theme.tableBorder else theme.codeBorder; line.strokeWidth = border
            box.inset(border / 2, border / 2)
            canvas.drawRoundRect(box, radius - border / 2, radius - border / 2, line)
        }
    }

    override fun onDetachedFromWindow() { removeCallbacks(copied); super.onDetachedFromWindow() }
    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) = Unit

    private companion object {
        val fill = Paint(); val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    }
}

/** Sizes and places a view whose frame is already known, without a layout pass. */
internal fun View.place(left: Int, top: Int, right: Int, bottom: Int, inset: Int) {
    if (inset != paddingLeft) setPadding(inset, 0, inset, 0)
    if (!isLayoutRequested && this.left == left && this.top == top && this.right == right && this.bottom == bottom) return
    measure(View.MeasureSpec.makeMeasureSpec(right - left, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(bottom - top, View.MeasureSpec.EXACTLY))
    layout(left, top, right, bottom)
}
