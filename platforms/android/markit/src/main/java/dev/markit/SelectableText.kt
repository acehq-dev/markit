package dev.markit

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.text.Layout
import android.text.Spanned
import android.widget.TextView

/** The text without formulas' placeholders or the marks that let code wrap. */
internal fun plainText(text: CharSequence, start: Int = 0, end: Int = text.length): String {
    val spanned = text as? Spanned ?: return text.subSequence(start, end).toString()
    val output = StringBuilder(); var at = start
    for (span in spanned.getSpans(start, end, FormulaSpan::class.java).sortedBy { spanned.getSpanStart(it) }) {
        val from = maxOf(at, spanned.getSpanStart(span))
        output.append(text, at, from).append(span.raw); at = minOf(end, spanned.getSpanEnd(span))
    }
    return output.append(text, at, end).toString().replace(Styler.BREAK, "")
}

/** Lies over drawn text while the reader selects in it, with every line in the same place. */
@SuppressLint("ViewConstructor", "AppCompatCustomView")
internal class SelectableText(context: Context, val shown: LaidText) : TextView(context) {
    init {
        val layout = shown.layout
        setPadding(0, 0, 0, 0); background = null; includeFontPadding = false
        breakStrategy = Layout.BREAK_STRATEGY_SIMPLE; hyphenationFrequency = Layout.HYPHENATION_FREQUENCY_NONE
        if (Build.VERSION.SDK_INT >= 28) isFallbackLineSpacing = true
        if (Build.VERSION.SDK_INT >= 35) { useBoundsForWidth = false; shiftDrawingOffsetForStartOverhang = false }
        paint.set(layout.paint); setTextColor(layout.paint.color)
        setLineSpacing(layout.spacingAdd, 1f)
        textAlignment = when (layout.alignment) {
            Layout.Alignment.ALIGN_OPPOSITE -> TEXT_ALIGNMENT_TEXT_END; Layout.Alignment.ALIGN_CENTER -> TEXT_ALIGNMENT_CENTER; else -> TEXT_ALIGNMENT_TEXT_START
        }
        setTextIsSelectable(true)
        setText(layout.text, BufferType.SPANNABLE)
    }

    /** The selection was there and is gone. */
    var onEnd: (() -> Unit)? = null
    private var selecting = false
    override fun onSelectionChanged(start: Int, end: Int) {
        super.onSelectionChanged(start, end)
        if (start != end) selecting = true else if (selecting) { selecting = false; onEnd?.invoke() }
    }

    override fun onTextContextMenuItem(id: Int): Boolean {
        val start = minOf(selectionStart, selectionEnd).coerceAtLeast(0); val end = maxOf(selectionStart, selectionEnd).coerceAtLeast(0)
        val taken = plainText(text, start, end)
        if (start == end || taken == text.substring(start, end)) return super.onTextContextMenuItem(id)
        return when (id) {
            android.R.id.copy -> super.onTextContextMenuItem(id).also {
                (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText(null, taken))
            }
            android.R.id.shareText -> {
                context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, taken), null)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                true
            }
            else -> super.onTextContextMenuItem(id)
        }
    }
}
