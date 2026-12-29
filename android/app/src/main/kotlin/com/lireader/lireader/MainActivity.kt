package com.lireader.lireader

import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.lireader.app/hardware"
    private var hardwareChannel: MethodChannel? = null
    private var interceptVolumeKeys: Boolean = false
    private var interceptMediaButtons: Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        hardwareChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val enable = call.argument<Boolean>("enable") ?: false
                    runOnUiThread {
                        if (enable) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }
                "setWindowBrightness" -> {
                    val brightness = call.argument<Double>("brightness")
                    runOnUiThread {
                        val lp = window.attributes
                        lp.screenBrightness = if (brightness == null || brightness < 0.0) {
                            WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        } else {
                            brightness.toFloat().coerceIn(0.01f, 1.0f)
                        }
                        window.attributes = lp
                    }
                    result.success(true)
                }
                "setVolumeKeyIntercept" -> {
                    interceptVolumeKeys = call.argument<Boolean>("enable") ?: false
                    result.success(true)
                }
                "setMediaButtonIntercept" -> {
                    interceptMediaButtons = call.argument<Boolean>("enable") ?: false
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun mapMediaKeyAction(keyCode: Int): String? {
        return when (keyCode) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
            KeyEvent.KEYCODE_HEADSETHOOK,
            KeyEvent.KEYCODE_MEDIA_PLAY,
            KeyEvent.KEYCODE_MEDIA_PAUSE -> "playPause"
            KeyEvent.KEYCODE_MEDIA_NEXT -> "next"
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "prev"
            KeyEvent.KEYCODE_MEDIA_STOP -> "stop"
            else -> null
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptMediaButtons) {
            val mediaAction = mapMediaKeyAction(keyCode)
            if (mediaAction != null) {
                hardwareChannel?.invokeMethod("onMediaKey", mediaAction)
                return true
            }
        }
        if (interceptVolumeKeys) {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
                hardwareChannel?.invokeMethod("onVolumeKey", "down")
                return true
            } else if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
                hardwareChannel?.invokeMethod("onVolumeKey", "up")
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptMediaButtons && mapMediaKeyAction(keyCode) != null) {
            return true
        }
        if (interceptVolumeKeys &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || keyCode == KeyEvent.KEYCODE_VOLUME_UP)
        ) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }
}
