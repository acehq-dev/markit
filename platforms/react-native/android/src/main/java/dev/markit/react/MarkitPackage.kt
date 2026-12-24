package dev.markit.react

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider
import com.facebook.react.uimanager.ViewManager

class MarkitPackage : BaseReactPackage() {
    override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? {
        Looks.start(reactContext)
        return if (name == MarkitModule.NAME) MarkitModule(reactContext) else null
    }

    override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
        mapOf(MarkitModule.NAME to ReactModuleInfo(MarkitModule.NAME, MarkitModule::class.java.name, false, false, false, true))
    }

    override fun createViewManagers(reactContext: ReactApplicationContext): List<ViewManager<*, *>> {
        Looks.start(reactContext)
        return listOf(MarkitAnswerManager())
    }
}
