package com.tildeck.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.OnBackPressedCallback
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// A FragmentActivity: BiometricPrompt needs one.
class MainActivity : FlutterFragmentActivity() {
    private var background: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) keepRunningOnBack()
        super.onCreate(savedInstanceState)
    }

    private fun keepRunningOnBack() {
        onBackPressedDispatcher.addCallback(object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                moveTaskToBack(true)
            }
        })
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Keeps the window out of screenshots, screen recordings, and the
        // recent apps preview while the user asks for it.
        MethodChannel(messenger, "tildeck/window").setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        BiometricChannel(this, messenger)
        DocumentsChannel(this, messenger)
        background = MethodChannel(messenger, "tildeck/background").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "show" -> {
                        try {
                            ConnectionService.show(this@MainActivity, call.arguments<Map<String, String>>()!!)
                            result.success(true)
                        } catch (_: IllegalStateException) {
                            result.success(false)
                        }
                    }
                    "askForNotifications" -> {
                        askForNotifications()
                        result.success(true)
                    }
                    "hide" -> {
                        ConnectionService.hide(this@MainActivity)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ConnectionService.ACTION_DISCONNECT) background?.invokeMethod("disconnectAll", null)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (Manifest.permission.POST_NOTIFICATIONS in permissions) ConnectionService.showAgain(this)
    }

    override fun onDestroy() {
        ConnectionService.hide(this)
        super.onDestroy()
    }

    private fun askForNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (ContextCompat.checkSelfPermission(this, permission) != PackageManager.PERMISSION_GRANTED) {
            ActivityCompat.requestPermissions(this, arrayOf(permission), 0)
        }
    }
}
