package com.tildeck.app

import android.app.Activity
import android.content.Intent
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import kotlin.concurrent.thread

class HostShortcuts(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val EXTRA_HOST = "host"
        var opened: String? = null
    }

    init {
        MethodChannel(messenger, "tildeck/shortcuts").setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(ShortcutManagerCompat.isRequestPinShortcutSupported(activity))
                "pin" -> {
                    val shortcut = shortcut(call.argument("host")!!, call.argument("name")!!)
                    thread {
                        val asked = runCatching { ShortcutManagerCompat.requestPinShortcut(activity, shortcut, null) }
                        activity.runOnUiThread {
                            asked.fold(result::success) { result.error("failed", it.message, null) }
                        }
                    }
                }
                "takeOpened" -> {
                    result.success(opened)
                    opened = null
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun shortcut(host: String, name: String): ShortcutInfoCompat {
        val open = Intent(Intent.ACTION_VIEW).setClass(activity, ShortcutActivity::class.java).putExtra(EXTRA_HOST, host)
        return ShortcutInfoCompat.Builder(activity, UUID.randomUUID().toString())
            .setShortLabel(name)
            .setIcon(IconCompat.createWithResource(activity, R.mipmap.ic_launcher))
            .setIntent(open)
            .build()
    }
}
