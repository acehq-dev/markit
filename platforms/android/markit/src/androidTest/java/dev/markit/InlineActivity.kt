package dev.markit

import android.app.Activity
import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView

/** One answer in a page that scrolls, the way a transcript holds it. */
class InlineActivity : Activity() {
    lateinit var scroller: ScrollView
    lateinit var column: LinearLayout
    lateinit var view: MarkitInlineView
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        view = MarkitInlineView(this).apply { theme = MarkitTheme.light; codeCollapse = MarkitCodeCollapse(); flavor = MarkitFlavor.AGENT }
        column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; addView(view, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)) }
        scroller = ScrollView(this).apply { fitsSystemWindows = true; isVerticalScrollBarEnabled = false; addView(column) }
        setContentView(scroller)
    }
    override fun onDestroy() { view.answer = null; super.onDestroy() }
}

fun <T : View> all(type: Class<T>, view: View): List<T> = (if (type.isInstance(view)) listOf(type.cast(view)!!) else emptyList()) +
    if (view is android.view.ViewGroup) (0 until view.childCount).flatMap { all(type, view.getChildAt(it)) } else emptyList()
