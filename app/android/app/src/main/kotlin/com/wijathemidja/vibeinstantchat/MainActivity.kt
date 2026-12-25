package com.wijathemidja.vibeinstantchat

import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var media: MediaBridge? = null
    private var store: StoreBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        media = MediaBridge(messenger, flutterEngine.renderer)
        store = StoreBridge(messenger, this)
        IconBridge(messenger, this)
        MethodChannel(messenger, "vibeinstantchat/integrity").setMethodCallHandler { _, result ->
            result.success(Integrity.problems(this))
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        media?.stop()
        store?.close()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before super, so there is never an unprotected frame. Android then
        // refuses screenshots, recordings, casting and recents thumbnails.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            window.setHideOverlayWindows(true)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(false)
        }
        super.onCreate(savedInstanceState)
    }
}
