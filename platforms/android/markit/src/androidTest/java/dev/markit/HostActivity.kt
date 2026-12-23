package dev.markit

import android.app.Activity
import android.os.Bundle

/** Holds one [MarkitView] for tests that need a real window. */
class HostActivity : Activity() {
    lateinit var markdown: MarkitView
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        markdown = MarkitView(this); setContentView(markdown)
    }
    override fun onDestroy() { markdown.close(); super.onDestroy() }
}
