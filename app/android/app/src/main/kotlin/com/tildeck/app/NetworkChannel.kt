package com.tildeck.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class NetworkChannel(context: Context, messenger: BinaryMessenger) : ConnectivityManager.NetworkCallback() {
    private val channel = MethodChannel(messenger, "tildeck/network")
    private val connectivity = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())

    init {
        connectivity.registerDefaultNetworkCallback(this)
    }

    override fun onAvailable(network: Network) {
        main.post { channel.invokeMethod("available", null) }
    }

    fun close() {
        connectivity.unregisterNetworkCallback(this)
        main.removeCallbacksAndMessages(null)
    }
}
