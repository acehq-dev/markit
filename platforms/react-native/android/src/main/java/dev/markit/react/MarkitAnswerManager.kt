package dev.markit.react

import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.WritableMap
import com.facebook.react.module.annotations.ReactModule
import com.facebook.react.uimanager.SimpleViewManager
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.UIManagerHelper
import com.facebook.react.uimanager.ViewManagerDelegate
import com.facebook.react.uimanager.events.Event
import com.facebook.react.uimanager.events.NativeGestureUtil
import com.facebook.react.viewmanagers.MarkitAnswerManagerDelegate
import com.facebook.react.viewmanagers.MarkitAnswerManagerInterface
import dev.markit.MarkitFrame
import dev.markit.MarkitInlineView
import dev.markit.MarkitSlot

@ReactModule(name = MarkitAnswerManager.NAME)
internal class MarkitAnswerManager : SimpleViewManager<MarkitInlineView>(), MarkitAnswerManagerInterface<MarkitInlineView> {
    private val delegate = MarkitAnswerManagerDelegate(this)
    override fun getDelegate(): ViewManagerDelegate<MarkitInlineView> = delegate
    override fun getName() = NAME

    override fun createViewInstance(context: ThemedReactContext) = MarkitInlineView(context).apply {
        hosted = true
        onLink = { url -> tell("topLink") { putString("url", url) } }
        onReference = { reference -> tell("topReference") { putString("kind", reference.kind); putString("target", reference.target) } }
        onError = { error -> tell("topFailure") { putString("message", error.message ?: error.toString()) } }
        onScrollStart = { event -> NativeGestureUtil.notifyNativeGestureStarted(this, event) }
    }

    override fun onDropViewInstance(view: MarkitInlineView) { view.answer = null; super.onDropViewInstance(view) }

    override fun setAnswer(view: MarkitInlineView, value: Int) { view.answer = HostedAnswer.of(value)?.answer }
    override fun setSelectable(view: MarkitInlineView, value: Boolean) { view.isTextSelectable = value }
    override fun setTasks(view: MarkitInlineView, value: Boolean) {
        view.onTask = if (!value) null else { task -> view.tell("topTask") { putInt("index", task.index); putInt("offset", task.offset); putBoolean("checked", task.checked) } }
    }
    override fun setDraws(view: MarkitInlineView, value: Boolean) {
        var told: List<MarkitSlot> = emptyList()
        val tell = { frame: MarkitFrame -> if (frame.slots != told) { told = frame.slots; view.tellSlots(told) } }
        view.onShow = if (value) tell else null
        if (value) view.frame?.let(tell)
    }

    // The shadow node reads these: they decide the layout, which the view only shows.
    override fun setMarkdown(view: MarkitInlineView, value: String?) = Unit
    override fun setFinished(view: MarkitInlineView, value: Boolean) = Unit
    override fun setFlavor(view: MarkitInlineView, value: Int) = Unit
    override fun setTheme(view: MarkitInlineView, value: Int) = Unit
    override fun setTextScale(view: MarkitInlineView, value: Float) = Unit
    override fun setCollapseAbove(view: MarkitInlineView, value: Int) = Unit
    override fun setVisibleLines(view: MarkitInlineView, value: Int) = Unit
    override fun setHugs(view: MarkitInlineView, value: Boolean) = Unit

    companion object { const val NAME = "MarkitAnswer" }
}

private class MarkitEvent(surface: Int, view: Int, private val name: String, private val data: WritableMap) : Event<MarkitEvent>(surface, view) {
    override fun getEventName() = name
    override fun canCoalesce() = false
    override fun getEventData() = data
}

private fun MarkitInlineView.tell(name: String, fill: WritableMap.() -> Unit) {
    val context = context as ThemedReactContext
    UIManagerHelper.getEventDispatcherForReactTag(context, id)?.dispatchEvent(MarkitEvent(UIManagerHelper.getSurfaceId(context), id, name, Arguments.createMap().apply(fill)))
}

private fun MarkitInlineView.tellSlots(slots: List<MarkitSlot>) = tell("topSlots") {
    val density = Looks.density.toDouble(); val list = Arguments.createArray()
    for (slot in slots) list.pushMap(Arguments.createMap().apply {
        putString("key", slot.key); putString("kind", slot.kind); putString("name", slot.name); putString("source", slot.source)
        putDouble("left", slot.left / density); putDouble("top", slot.top / density); putDouble("width", slot.width / density); putDouble("height", slot.height / density)
    })
    putArray("slots", list)
}
