package dev.markit

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffColorFilter
import android.graphics.RectF
import android.graphics.Typeface
import android.text.TextPaint
import android.text.style.ClickableSpan
import android.text.style.LineHeightSpan
import android.text.style.MetricAffectingSpan
import android.text.style.ReplacementSpan
import android.view.View
import kotlin.math.ceil
import kotlin.math.roundToInt

/** A task box the reader tapped: tick or clear `source[offset]` and render again. */
data class MarkitTask(val index: Int, val offset: Int, val checked: Boolean)

/** Everything about one run of text in one span: every extra span is another run to measure. */
internal class RunSpan(
    val face: Typeface, val size: Float, private val shift: Float, private val ink: Int,
    private val underline: Boolean, private val strike: Boolean,
) : MetricAffectingSpan() {
    override fun updateMeasureState(paint: TextPaint) {
        paint.typeface = face; paint.textSize = size
        paint.baselineShift -= shift.roundToInt()
    }
    override fun updateDrawState(paint: TextPaint) {
        updateMeasureState(paint)
        paint.color = ink; paint.isUnderlineText = underline; paint.isStrikeThruText = strike
    }
}

/** What a tap on a run does. The colour belongs to the [RunSpan] under it. */
internal class TargetSpan(val target: Target) : ClickableSpan() {
    sealed class Target {
        class Link(val url: String) : Target()
        class Reference(val reference: MarkitReference) : Target()
        class Task(val task: MarkitTask) : Target()
    }
    override fun updateDrawState(paint: TextPaint) = Unit
    override fun onClick(widget: View) {
        var at: Any? = widget
        while (at is View) { if (at is MarkitInlineView) { at.open(target); return }; at = at.parent }
    }
}

/** Space after each paragraph but the last. */
internal class ParagraphGap(private val gap: Int) : LineHeightSpan {
    override fun chooseHeight(text: CharSequence, start: Int, end: Int, spanStart: Int, lineHeight: Int, metrics: Paint.FontMetricsInt) {
        if (end <= start || end >= text.length || text[end - 1] != '\n') return
        metrics.descent += gap; metrics.bottom += gap
    }
}

/** A formula's picture in the line, with its source for copying. */
internal class FormulaSpan(
    private val picture: Bitmap, val raw: String, private val width: Float, private val height: Float, private val drop: Float, ink: Int,
) : ReplacementSpan() {
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply { colorFilter = PorterDuffColorFilter(ink, PorterDuff.Mode.SRC_IN) }

    override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, metrics: Paint.FontMetricsInt?): Int {
        metrics?.let {
            it.ascent = minOf(it.ascent, -ceil(height - drop).toInt()); it.descent = maxOf(it.descent, ceil(drop).toInt())
            it.top = minOf(it.top, it.ascent); it.bottom = maxOf(it.bottom, it.descent)
        }
        return ceil(width).toInt()
    }
    override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) =
        canvas.drawBitmap(picture, null, RectF(x, y - height + drop, x + width, y + drop), this.paint)
}
