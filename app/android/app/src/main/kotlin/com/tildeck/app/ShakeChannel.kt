package com.tildeck.app

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import kotlin.math.sqrt

class ShakeChannel(context: Context, messenger: BinaryMessenger) : EventChannel.StreamHandler, SensorEventListener {
    private val sensors = context.getSystemService(SensorManager::class.java)
    private var listener: EventChannel.EventSink? = null
    private val jolts = ArrayDeque<Long>()
    private var quietUntil = 0L

    init {
        EventChannel(messenger, "tildeck/shake").setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        listener = events
        val accelerometer = sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        sensors.registerListener(this, accelerometer, SensorManager.SENSOR_DELAY_GAME)
    }

    override fun onCancel(arguments: Any?) = close()

    fun close() {
        sensors.unregisterListener(this)
        listener = null
        jolts.clear()
    }

    override fun onSensorChanged(event: SensorEvent) {
        val (x, y, z) = event.values
        val force = sqrt(x * x + y * y + z * z) / SensorManager.GRAVITY_EARTH
        val now = event.timestamp / 1_000_000
        if (force < JOLT || now < quietUntil) return
        if (jolts.isNotEmpty() && now - jolts.last() < BETWEEN_JOLTS) return
        jolts.addLast(now)
        while (now - jolts.first() > WINDOW) jolts.removeFirst()
        if (jolts.size < JOLTS) return
        jolts.clear()
        quietUntil = now + QUIET
        listener?.success(null)
    }

    override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit

    private companion object {
        const val JOLT = 2.2f
        const val JOLTS = 3
        const val BETWEEN_JOLTS = 80L
        const val WINDOW = 800L
        const val QUIET = 1000L
    }
}
