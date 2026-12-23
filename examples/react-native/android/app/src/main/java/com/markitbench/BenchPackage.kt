package com.markitbench

import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.Printer
import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.bridge.WritableMap
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider

/**
 * CPU time of the two threads that must stay quick. Unlike the clock on the
 * wall it does not count the time other programs keep them waiting.
 */
class BenchModule(context: ReactApplicationContext) : ReactContextBaseJavaModule(context) {
    override fun getName() = "Bench"

    /** Milliseconds this thread, which runs the JavaScript, has worked. */
    @ReactMethod(isBlockingSynchronousMethod = true)
    fun cpu(): Double = Debug.threadCpuTimeNanos() / 1e6

    /** What the main thread did since the last call: all of it, and its longest single turn. */
    @ReactMethod(isBlockingSynchronousMethod = true)
    fun main(): WritableMap = MainThread.take()

    @ReactMethod(isBlockingSynchronousMethod = true)
    fun log(line: String): Boolean { Log.i("MarkitBench", line); return true }
}

private object MainThread : Printer {
    private var start = 0L; private var total = 0L; private var longest = 0L
    init { Handler(Looper.getMainLooper()).post { Looper.getMainLooper().setMessageLogging(this) } }

    override fun println(line: String) {
        if (line.startsWith('>')) { start = Debug.threadCpuTimeNanos(); return }
        if (start == 0L) return
        val spent = Debug.threadCpuTimeNanos() - start
        synchronized(this) { total += spent; longest = maxOf(longest, spent) }
    }

    fun take(): WritableMap = synchronized(this) {
        Arguments.createMap().apply { putDouble("total", total / 1e6); putDouble("longest", longest / 1e6) }.also { total = 0; longest = 0 }
    }
}

class BenchPackage : BaseReactPackage() {
    override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? = if (name == "Bench") BenchModule(reactContext) else null
    override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
        mapOf("Bench" to ReactModuleInfo("Bench", BenchModule::class.java.name, false, false, false, false))
    }
}
