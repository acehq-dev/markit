package dev.markit

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Column widths of a [MarkitTableColumns.FITTED] table, with the cell insets. The same rules as the Swift package's `FittedColumns`. */
internal object FittedColumns {
    /** Most of the row one column takes while others need room too. */
    private const val SHARE = 0.6f
    private const val SLACK = 1.1f

    /** [minimum] is asked for only when the table is too wide: the widest piece of each column that cannot wrap. */
    fun columns(natural: FloatArray, available: Float, textSize: Float, widest: Float, minimum: () -> FloatArray): FloatArray {
        val wanted = FloatArray(natural.size) { ceil(max(0f, natural[it])) }
        if (wanted.sum() <= available) return wanted
        val least = minimum()
        if (wanted.size <= 2) return share(wanted, least, available)
        val comfortable = FloatArray(wanted.size) { ceil(min(wanted[it], max(min(textSize * 13, widest), min(widest, least[it])))) }
        val readable = FloatArray(wanted.size) { floor(comfortable[it] / SLACK) }
        if (readable.sum() > available) return comfortable
        return share(wanted, readable, available)
    }

    /** Short columns keep their natural width; none drops below its minimum while others can give. */
    fun share(natural: FloatArray, minimum: FloatArray, available: Float): FloatArray {
        if (natural.sum() <= available || available <= 0) return natural
        val count = natural.size
        var least = FloatArray(count) { min(natural[it], ceil(max(0f, minimum[it]))) }
        val cap = if (count > 1) floor(available * SHARE) else available
        if (least.sum() > available) {
            val equal = floor(available / count)
            least = FloatArray(count) { min(least[it], equal) }
        }
        val widths = FloatArray(count)
        val open = (0 until count).toMutableList()
        var room = available
        fun settle(column: Int, width: Float) { widths[column] = width; room -= width; open.remove(column) }
        while (open.isNotEmpty()) {
            val equal = room / open.size
            val short = open.filter { natural[it] <= equal }
            if (short.isEmpty()) break
            for (column in short) settle(column, natural[column])
        }
        while (open.isNotEmpty()) {
            val total = open.fold(0f) { sum, column -> sum + natural[column] }
            fun shared(column: Int) = room * natural[column] / total
            val low = open.firstOrNull { shared(it) < least[it] }
            if (low != null) { settle(low, least[low]); continue }
            val high = open.firstOrNull { shared(it) > natural[it] }
            if (high != null) { settle(high, natural[high]); continue }
            val wide = if (open.size > 1) open.firstOrNull { shared(it) > cap } else null
            if (wide != null) { settle(wide, cap); continue }
            val last = open.removeAt(open.size - 1)
            var used = 0f
            for (column in open) { widths[column] = floor(shared(column)); used += widths[column] }
            widths[last] = room - used
            open.clear()
        }
        // Minimums can add up to more than the row: take it back where there is slack.
        var over = widths.sum() - available
        while (over > 0) {
            val column = (0 until count).filter { widths[it] > least[it] }.maxByOrNull { widths[it] - least[it] } ?: break
            val give = min(over, widths[column] - least[column])
            widths[column] -= give; over -= give
        }
        return widths
    }
}
