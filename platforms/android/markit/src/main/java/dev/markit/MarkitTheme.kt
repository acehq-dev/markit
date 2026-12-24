package dev.markit

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.util.DisplayMetrics
import android.util.TypedValue
import kotlin.math.roundToInt

/** Picks the typeface of a run. Any thread may ask, so keep faces once made. */
fun interface MarkitFonts {
    fun face(mono: Boolean, weight: Int, italic: Boolean): Typeface
}

/** The phone's own sans and monospace faces. */
object MarkitSystemFonts : MarkitFonts {
    private val faces = java.util.concurrent.ConcurrentHashMap<Int, Typeface>()
    override fun face(mono: Boolean, weight: Int, italic: Boolean): Typeface =
        faces.getOrPut(weight * 4 + (if (mono) 2 else 0) + (if (italic) 1 else 0)) {
            val family = if (mono) Typeface.MONOSPACE else Typeface.DEFAULT
            if (Build.VERSION.SDK_INT >= 28) Typeface.create(family, weight, italic)
            else Typeface.create(family, (if (weight >= 600) Typeface.BOLD else 0) or (if (italic) Typeface.ITALIC else 0))
        }
}

/** When a long code block shows only its first lines. */
data class MarkitCodeCollapse(val collapseAbove: Int = 22, val visibleLines: Int = 20)

/** How wide a table's columns are. */
enum class MarkitTableColumns {
    /** As wide as their text, up to [MarkitTheme.tableMaxColumnWidth]. A wider table scrolls sideways. */
    NATURAL,
    /** Narrowed until the table fits. Three or more columns that would get too narrow to read scroll instead. */
    FITTED,
}

/**
 * Fonts, colours and spacing of a [MarkitInlineView]. Text sizes are in sp and
 * lengths in dp. Keep one value per appearance: views compare themes to tell
 * whether anything has to be styled again.
 */
data class MarkitTheme(
    val fonts: MarkitFonts = MarkitSystemFonts,
    val textSize: Float = 16f,
    /** Heading levels 1 to 6. Missing levels use the last entry. */
    val headingSizes: List<Float> = listOf(30f, 25f, 21f, 19f, 17f, 16f),
    val headingWeight: Int = 600,
    val codeSize: Float = 13f,
    val tableSize: Float = 13f,
    val tableMono: Boolean = true,
    val captionSize: Float = 12f,
    val footnoteSize: Float = 13f,

    val text: Int = Color.rgb(36, 41, 47),
    /** Quotes, code titles and controls. */
    val secondaryText: Int = Color.rgb(101, 109, 118),
    val link: Int = Color.rgb(9, 105, 218),
    val inlineCodeBackground: Int = Color.rgb(239, 241, 243),
    val codeBackground: Int = Color.TRANSPARENT,
    val codeHeaderBackground: Int = Color.rgb(246, 248, 250),
    val codeBorder: Int = Color.rgb(216, 222, 228),
    val quoteBar: Int = Color.rgb(208, 215, 222),
    val tableBorder: Int = Color.rgb(216, 222, 228),
    val tableHeaderBackground: Int = Color.rgb(246, 248, 250),
    val rule: Int = Color.rgb(216, 222, 228),
    val diffAddition: Int = 0x1f2ea043,
    val diffDeletion: Int = 0x1ff85149,
    val alertNote: Int = Color.rgb(9, 105, 218),
    val alertTip: Int = Color.rgb(26, 127, 55),
    val alertImportant: Int = Color.rgb(130, 80, 223),
    val alertWarning: Int = Color.rgb(154, 103, 0),
    val alertCaution: Int = Color.rgb(207, 34, 46),
    /** Replaces the renderer's eight syntax classes; empty keeps its colours for a light or [dark] page, with plain code in [text]. */
    val syntax: List<Int> = emptyList(),
    val dark: Boolean = false,

    val lineSpacing: Float = 3f,
    val codeLineSpacing: Float = 3f,
    val paragraphSpacing: Float = 6f,
    val blockSpacing: Float = 10f,
    val listIndent: Float = 16f,
    /** Room for the bullet or number before a list item's text. */
    val listMarkerWidth: Float = 12f,
    val quoteIndent: Float = 16f,
    val quoteBarWidth: Float = 3f,
    val borderWidth: Float = 1f,
    val codeInsetTop: Float = 8f,
    val codeInsetSide: Float = 12f,
    val codeInsetBottom: Float = 12f,
    val codeCornerRadius: Float = 8f,
    val codeHeaderHeight: Float = 32f,
    val inlineCodeRadius: Float = 0f,
    val tableInsetVertical: Float = 6f,
    val tableInsetSide: Float = 10f,
    val tableColumns: MarkitTableColumns = MarkitTableColumns.NATURAL,
    val tableMaxColumnWidth: Float = 280f,
    /** Widest a formula is drawn before it is scaled down. */
    val maxFormulaWidth: Float = 320f,
) {
    internal fun alert(kind: String): Int? = when (kind) {
        "note" -> alertNote
        "tip" -> alertTip
        "important" -> alertImportant
        "warning" -> alertWarning
        "caution" -> alertCaution
        else -> null
    }

    companion object {
        val light = MarkitTheme()
        val dark = MarkitTheme(
            text = Color.rgb(230, 237, 243), secondaryText = Color.rgb(141, 150, 160), link = Color.rgb(68, 147, 248),
            inlineCodeBackground = Color.rgb(38, 44, 54), codeHeaderBackground = Color.rgb(22, 27, 34),
            codeBorder = Color.rgb(48, 54, 61), quoteBar = Color.rgb(48, 54, 61), tableBorder = Color.rgb(48, 54, 61),
            tableHeaderBackground = Color.rgb(22, 27, 34), rule = Color.rgb(48, 54, 61),
            alertNote = Color.rgb(68, 147, 248), alertTip = Color.rgb(63, 185, 80), alertImportant = Color.rgb(171, 125, 248),
            alertWarning = Color.rgb(210, 153, 34), alertCaution = Color.rgb(248, 81, 73), dark = true,
        )

        /** [light] or [dark], as the system asks. */
        fun of(context: Context): MarkitTheme =
            if (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES) dark else light
    }
}

/** Everything an answer's layout depends on. Two equal looks lay the same text out the same way. */
class MarkitLook(
    val theme: MarkitTheme,
    metrics: DisplayMetrics,
    /** Width in pixels. */
    val width: Int,
    /** Null never folds code. */
    val codeCollapse: MarkitCodeCollapse? = null,
    val tasksEnabled: Boolean = false,
    /** The host draws images and diagrams in the room left for them; see [MarkitAnswer.setSlotHeight]. */
    val hostDraws: Boolean = false,
) {
    internal val metrics = DisplayMetrics().apply { setTo(metrics) }
    @Suppress("DEPRECATION") private val fontScale = metrics.scaledDensity / metrics.density

    internal fun dp(length: Float): Int = (length * metrics.density).roundToInt()
    internal fun hairline(length: Float): Int = if (length <= 0f) 0 else maxOf(1, dp(length))
    internal fun sp(size: Float): Float = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size, metrics)

    fun at(width: Int) = if (width == this.width) this else MarkitLook(theme, metrics, width, codeCollapse, tasksEnabled, hostDraws)

    override fun equals(other: Any?) = other === this || other is MarkitLook && width == other.width && metrics.density == other.metrics.density &&
        fontScale == other.fontScale && codeCollapse == other.codeCollapse && tasksEnabled == other.tasksEnabled &&
        hostDraws == other.hostDraws && (theme === other.theme || theme == other.theme)
    override fun hashCode() = width * 31 + metrics.densityDpi
}
