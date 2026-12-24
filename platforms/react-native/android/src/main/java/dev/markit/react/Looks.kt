package dev.markit.react

import android.content.Context
import dev.markit.MarkitCodeCollapse
import dev.markit.MarkitFonts
import dev.markit.MarkitLook
import dev.markit.MarkitTableColumns
import dev.markit.MarkitTheme
import com.facebook.react.common.assets.ReactFontManager
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArrayList

/** Themes that came from JavaScript, and the looks made of them. */
internal object Looks {
    private lateinit var context: Context
    private val themes = CopyOnWriteArrayList<MarkitTheme>()

    fun start(context: Context) { this.context = context.applicationContext }

    val density: Float get() = context.resources.displayMetrics.density

    /** Number of [json]'s theme; 0 is the plain light or dark one. */
    @Synchronized fun add(json: String): Int {
        val theme = read(JSONObject(json))
        val known = themes.indexOf(theme)
        if (known >= 0) return known + 1
        themes.add(theme)
        return themes.size
    }

    fun look(width: Int, theme: Int, collapseAbove: Int, visibleLines: Int, tasks: Boolean, draws: Boolean) = MarkitLook(
        themes.getOrNull(theme - 1) ?: MarkitTheme.of(context), context.resources.displayMetrics, width,
        if (collapseAbove > 0) MarkitCodeCollapse(collapseAbove, visibleLines) else null, tasks, draws,
    )

    private fun read(json: JSONObject): MarkitTheme {
        val base = if (json.optBoolean("dark")) MarkitTheme.dark else MarkitTheme.light
        fun number(name: String, base: Float) = json.optDouble(name, base.toDouble()).toFloat()
        fun ink(name: String, base: Int) = if (json.has(name)) json.getLong(name).toInt() else base
        return base.copy(
            fonts = json.optJSONObject("fonts")?.let { ReactFonts(faces(it, "text"), faces(it, "mono"), context) } ?: base.fonts,
            textSize = number("textSize", base.textSize),
            headingSizes = json.optJSONArray("headingSizes")?.map { getDouble(it).toFloat() } ?: base.headingSizes,
            headingWeight = json.optInt("headingWeight", base.headingWeight),
            codeSize = number("codeSize", base.codeSize),
            tableSize = number("tableSize", base.tableSize),
            tableMono = json.optBoolean("tableMono", base.tableMono),
            captionSize = number("captionSize", base.captionSize),
            footnoteSize = number("footnoteSize", base.footnoteSize),
            text = ink("text", base.text),
            secondaryText = ink("secondaryText", base.secondaryText),
            link = ink("link", base.link),
            inlineCodeBackground = ink("inlineCodeBackground", base.inlineCodeBackground),
            codeBackground = ink("codeBackground", base.codeBackground),
            codeHeaderBackground = ink("codeHeaderBackground", base.codeHeaderBackground),
            codeBorder = ink("codeBorder", base.codeBorder),
            quoteBar = ink("quoteBar", base.quoteBar),
            tableBorder = ink("tableBorder", base.tableBorder),
            tableHeaderBackground = ink("tableHeaderBackground", base.tableHeaderBackground),
            rule = ink("rule", base.rule),
            diffAddition = ink("diffAddition", base.diffAddition),
            diffDeletion = ink("diffDeletion", base.diffDeletion),
            alertNote = ink("alertNote", base.alertNote),
            alertTip = ink("alertTip", base.alertTip),
            alertImportant = ink("alertImportant", base.alertImportant),
            alertWarning = ink("alertWarning", base.alertWarning),
            alertCaution = ink("alertCaution", base.alertCaution),
            syntax = json.optJSONArray("syntax")?.map { getLong(it).toInt() } ?: base.syntax,
            lineSpacing = number("lineSpacing", base.lineSpacing),
            codeLineSpacing = number("codeLineSpacing", base.codeLineSpacing),
            paragraphSpacing = number("paragraphSpacing", base.paragraphSpacing),
            blockSpacing = number("blockSpacing", base.blockSpacing),
            listIndent = number("listIndent", base.listIndent),
            listMarkerWidth = number("listMarkerWidth", base.listMarkerWidth),
            quoteIndent = number("quoteIndent", base.quoteIndent),
            quoteBarWidth = number("quoteBarWidth", base.quoteBarWidth),
            borderWidth = number("borderWidth", base.borderWidth),
            codeInsetTop = number("codeInsetTop", base.codeInsetTop),
            codeInsetSide = number("codeInsetSide", base.codeInsetSide),
            codeInsetBottom = number("codeInsetBottom", base.codeInsetBottom),
            codeCornerRadius = number("codeCornerRadius", base.codeCornerRadius),
            codeHeaderHeight = number("codeHeaderHeight", base.codeHeaderHeight),
            inlineCodeRadius = number("inlineCodeRadius", base.inlineCodeRadius),
            tableInsetVertical = number("tableInsetVertical", base.tableInsetVertical),
            tableInsetSide = number("tableInsetSide", base.tableInsetSide),
            tableColumns = if (json.optString("tableColumns") == "fitted") MarkitTableColumns.FITTED else base.tableColumns,
            tableMaxColumnWidth = number("tableMaxColumnWidth", base.tableMaxColumnWidth),
            maxFormulaWidth = number("maxFormulaWidth", base.maxFormulaWidth),
        )
    }

    private fun <T> JSONArray.map(read: JSONArray.(Int) -> T) = List(length()) { read(it) }

    /** Family names by weight; one name alone stands for every weight. */
    private fun faces(json: JSONObject, kind: String): Map<Int, String> =
        json.optJSONObject(kind)?.let { faces -> faces.keys().asSequence().associate { it.toInt() to faces.getString(it) } } ?: emptyMap()
}

/** Typefaces the app has registered with React Native, by family name. */
internal data class ReactFonts(private val text: Map<Int, String>, private val mono: Map<Int, String>, private val context: Context) : MarkitFonts {
    private val faces = java.util.concurrent.ConcurrentHashMap<Int, android.graphics.Typeface>()

    override fun face(mono: Boolean, weight: Int, italic: Boolean): android.graphics.Typeface =
        faces.getOrPut(weight * 4 + (if (mono) 2 else 0) + (if (italic) 1 else 0)) {
            val named = if (mono) this.mono else text
            // A family for a weight is already that heavy; asking for the weight again would thicken it a second time.
            val nearest = named.keys.minByOrNull { kotlin.math.abs(it - weight) }
            if (nearest == null) dev.markit.MarkitSystemFonts.face(mono, weight, italic)
            else ReactFontManager.getInstance().getTypeface(named.getValue(nearest), if (named.size > 1) 400 else weight, italic, context.assets)
        }
}
