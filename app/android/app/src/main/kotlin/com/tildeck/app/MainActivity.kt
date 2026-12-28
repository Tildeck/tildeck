package com.tildeck.app

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.OnBackPressedCallback
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// A FragmentActivity: BiometricPrompt needs one.
class MainActivity : FlutterFragmentActivity() {
    companion object {
        const val EXTRA_LINK = "link"
        const val EXTRA_OPEN = "open"
        const val EXTRA_SHARED = "shared"

        // Android opens a second copy of the app beside one that was started with another intent than the launcher's.
        fun launchIntent(context: Context): Intent = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)

        fun frontIntent(context: Context): Intent = launchIntent(context)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }

    private var background: MethodChannel? = null
    private var network: NetworkChannel? = null
    private var shake: ShakeChannel? = null
    private var securityKeys: SecurityKeyChannel? = null
    private var documents: DocumentsChannel? = null
    private var startedNow = false

    override fun onCreate(savedInstanceState: Bundle?) {
        startedNow = savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0
        keepRunningOnBack()
        super.onCreate(savedInstanceState)
    }

    private fun keepRunningOnBack() {
        onBackPressedDispatcher.addCallback(object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                moveTaskToBack(true)
            }
        })
    }

    override fun getInitialRoute(): String? = intent.getStringExtra(EXTRA_LINK) ?: super.getInitialRoute()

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
                "copySecret" -> {
                    copySecret(call.arguments())
                    result.success(null)
                }
                "deviceName" -> result.success(
                    Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
                )
                else -> result.notImplemented()
            }
        }
        ConnectionService.hideWaiting(this)
        BiometricChannel(this, messenger)
        HostShortcuts(this, messenger)
        securityKeys = SecurityKeyChannel(this, messenger)
        documents = DocumentsChannel(this, messenger).also { if (startedNow) takeShared(it, intent) }
        network = NetworkChannel(this, messenger)
        shake = ShakeChannel(this, messenger)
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
                    "waiting" -> {
                        ConnectionService.showWaiting(this@MainActivity, call.arguments<Map<String, String>>()!!)
                        result.success(null)
                    }
                    "stopWaiting" -> {
                        ConnectionService.hideWaiting(this@MainActivity)
                        result.success(null)
                    }
                    "limitedInBackground" -> result.success(isLimitedInBackground())
                    "openAppSettings" -> {
                        openAppSettings()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun copySecret(secret: String?) {
        val clip = ClipData.newPlainText(null, secret)
        clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ConnectionService.ACTION_DISCONNECT) background?.invokeMethod("disconnectAll", null)
        intent.getStringExtra(EXTRA_LINK)?.let { flutterEngine?.navigationChannel?.pushRouteInformation(it) }
        intent.getStringExtra(EXTRA_OPEN)?.let { background?.invokeMethod("open", it) }
        documents?.let { takeShared(it, intent) }
    }

    private fun takeShared(documents: DocumentsChannel, intent: Intent) {
        if (intent.getBooleanExtra(EXTRA_SHARED, false)) documents.receive(intent)
    }

    private fun isLimitedInBackground() =
        !getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)

    private fun openAppSettings() = startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)),
    )

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (Manifest.permission.POST_NOTIFICATIONS in permissions) ConnectionService.showAgain(this)
    }

    override fun onDestroy() {
        ConnectionService.hide(this)
        securityKeys?.close()
        network?.close()
        shake?.close()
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
