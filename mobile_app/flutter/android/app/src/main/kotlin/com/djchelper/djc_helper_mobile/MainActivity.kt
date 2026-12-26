package com.djchelper.djc_helper_mobile

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var oneKeyChannel: MethodChannel? = null
    private var pendingCallbackUrl: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        oneKeyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.djchelper/onekey")
        oneKeyChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialCallbackUrl" -> {
                    val url = pendingCallbackUrl
                    pendingCallbackUrl = null
                    result.success(url)
                }
                else -> result.notImplemented()
            }
        }
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val url = extractCallbackUrl(intent) ?: return
        val channel = oneKeyChannel
        if (channel != null) {
            channel.invokeMethod("onOneKeyCallback", url)
        } else {
            pendingCallbackUrl = url
        }
    }

    private fun handleIntent(intent: Intent?) {
        val url = extractCallbackUrl(intent) ?: return
        pendingCallbackUrl = url
    }

    private fun extractCallbackUrl(intent: Intent?): String? {
        val data = intent?.data ?: return null
        return if (data.scheme == "djcmobile") data.toString() else null
    }
}
