package dev.markit.react

import com.facebook.react.bridge.ReactApplicationContext
import dev.markit.MarkitAnswer
import dev.markit.MarkitAnswer.Companion.pool
import kotlin.math.floor
import kotlin.math.roundToInt

internal class MarkitModule(context: ReactApplicationContext) : NativeMarkitSpec(context) {
    override fun getName() = NAME

    override fun append(answer: Double, markdown: String, finished: Boolean): Boolean {
        HostedAnswer.of(answer.toInt())?.append(markdown, finished) ?: return false
        return true
    }

    override fun makeRoom(answer: Double, slot: String, height: Double): Boolean {
        HostedAnswer.of(answer.toInt())?.answer?.setSlotHeight(slot, (height * Looks.density).roundToInt()) ?: return false
        return true
    }

    override fun addTheme(json: String): Double = Looks.add(json).toDouble()

    override fun prepare(
        markdown: String, flavor: Double, width: Double, theme: Double, collapseAbove: Double, visibleLines: Double, tasks: Boolean, draws: Boolean,
    ): Boolean {
        val kind = HostedAnswer.flavors[flavor.toInt()]
        pool.execute {
            if (Kept.has(markdown, kind)) return@execute
            val look = Looks.look(floor(width.toFloat() * Looks.density + 0.01f).toInt(), theme.toInt(), collapseAbove.toInt(), visibleLines.toInt(), tasks, draws)
            val answer = MarkitAnswer(kind)
            answer.replace(markdown); answer.frameNow(look)
            Kept.put(markdown, answer)
        }
        return true
    }

    companion object { const val NAME = NativeMarkitSpec.NAME }
}
