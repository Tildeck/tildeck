package com.tildeck.app

import android.app.Activity
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.nfc.NfcAdapter
import android.nfc.tech.IsoDep
import android.os.Handler
import android.os.Looper
import com.yubico.yubikit.android.transport.nfc.NfcConfiguration
import com.yubico.yubikit.android.transport.nfc.NfcNotAvailable
import com.yubico.yubikit.android.transport.nfc.NfcYubiKeyDevice
import com.yubico.yubikit.android.transport.nfc.NfcYubiKeyManager
import com.yubico.yubikit.android.transport.usb.DeviceFilter
import com.yubico.yubikit.android.transport.usb.UsbConfiguration
import com.yubico.yubikit.android.transport.usb.UsbYubiKeyDevice
import com.yubico.yubikit.android.transport.usb.UsbYubiKeyManager
import com.yubico.yubikit.android.transport.usb.connection.UsbFidoConnection
import com.yubico.yubikit.core.application.ApplicationNotAvailableException
import com.yubico.yubikit.core.application.CommandState
import com.yubico.yubikit.core.fido.CtapException
import com.yubico.yubikit.core.fido.FidoProtocol
import com.yubico.yubikit.core.smartcard.ApduException
import com.yubico.yubikit.core.smartcard.SmartCardConnection
import com.yubico.yubikit.fido.ctap.ClientPin
import com.yubico.yubikit.fido.ctap.Ctap2Session
import com.yubico.yubikit.fido.ctap.PinUvAuthProtocolV1
import com.yubico.yubikit.fido.ctap.PinUvAuthProtocolV2
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

private typealias Work = (MethodCall, Ctap2Session, CommandState) -> Map<String, ByteArray>

class SecurityKeyChannel(private val activity: Activity, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val usb = UsbYubiKeyManager(activity)
    private val nfc: NfcYubiKeyManager? = try {
        NfcYubiKeyManager(activity, null)
    } catch (_: NfcNotAvailable) {
        null
    }
    private var running: Operation? = null

    init {
        MethodChannel(messenger, "tildeck/security_key").setMethodCallHandler { call, result ->
            when (call.method) {
                "nfc" -> {
                    running?.listenToNfc()
                    result.success(nfcState())
                }
                "create" -> start(call, result, ::create)
                "sign" -> start(call, result, ::sign)
                "cancel" -> {
                    running?.takeIf { it.id == call.argument<Int>("operation") }?.cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun close() {
        running?.cancel()
    }

    private fun nfcState() = when {
        nfc == null -> "none"
        NfcAdapter.getDefaultAdapter(activity)?.isEnabled == true -> "on"
        else -> "off"
    }

    private fun start(call: MethodCall, result: MethodChannel.Result, work: Work) {
        running?.cancel()
        running = Operation(call, result, work).also { it.start() }
    }

    private inner class Operation(
        private val call: MethodCall,
        private val result: MethodChannel.Result,
        private val work: Work,
    ) {
        val id = call.argument<Int>("operation")
        private val state = CommandState()
        private val inSession = AtomicBoolean()
        private val heldToPhone = AtomicReference<NfcYubiKeyDevice>()
        private var answered = false
        private var listensToNfc = false

        fun start() {
            usb.enable(UsbConfiguration().setDeviceFilter(MaybeSecurityKey(activity.getSystemService(UsbManager::class.java))), ::onUsb)
            listenToNfc()
        }

        fun listenToNfc() {
            if (listensToNfc) return
            try {
                nfc?.enable(activity, NfcConfiguration().timeout(NFC_TIMEOUT_MILLISECONDS), ::onNfc)
                listensToNfc = true
            } catch (_: NfcNotAvailable) {
            }
        }

        fun cancel() {
            state.cancel()
            finish { it.error("cancelled", null, null) }
        }

        private fun onUsb(device: UsbYubiKeyDevice) {
            if (!inSession.compareAndSet(false, true)) return
            try {
                device.requestConnection(UsbFidoConnection::class.java) { opened ->
                    val connection = try {
                        opened.value
                    } catch (e: IOException) {
                        if (e.cause !is IllegalStateException) fail(e)
                        inSession.set(false)
                        return@requestConnection
                    }
                    attempt {
                        val speaksFido2 = FidoProtocol(connection).supports(FidoProtocol.Capability.CBOR.toInt())
                        if (!speaksFido2) throw Refusal("tooOld")
                        Ctap2Session(connection)
                    }
                }
            } catch (_: IllegalStateException) {
                inSession.set(false)
            }
        }

        private fun onNfc(device: NfcYubiKeyDevice) {
            val speaksToSmartCards = IsoDep.get(device.tag) != null
            if (!speaksToSmartCards || !inSession.compareAndSet(false, true)) return
            heldToPhone.set(device)
            device.requestConnection(SmartCardConnection::class.java) { opened ->
                val connection = try {
                    opened.value
                } catch (e: IOException) {
                    fail(e)
                    return@requestConnection
                }
                attempt {
                    try {
                        Ctap2Session(connection)
                    } catch (_: ApplicationNotAvailableException) {
                        throw Refusal("tooOld")
                    } catch (_: ApduException) {
                        throw Refusal("tooOld")
                    }
                }
            }
        }

        private fun attempt(open: () -> Ctap2Session) {
            try {
                val answer = work(call, open(), state)
                finish { it.success(answer) }
            } catch (e: Exception) {
                fail(e)
            } finally {
                forgetPin()
            }
        }

        private fun fail(e: Exception) {
            forgetPin()
            val refusal = refusalOf(e)
            finish { it.error(refusal.code, refusal.detail, refusal.triesLeft) }
        }

        private fun finish(answer: (MethodChannel.Result) -> Unit) {
            main.post {
                if (answered) return@post
                answered = true
                val noSessionWillStart = inSession.compareAndSet(false, true)
                if (noSessionWillStart) forgetPin()
                if (running == this) {
                    running = null
                    usb.disable()
                }
                val held = heldToPhone.get()
                if (held == null) stopNfcUnlessReused() else held.remove { main.post(::stopNfcUnlessReused) }
                answer(result)
            }
        }

        private fun forgetPin() {
            call.argument<ByteArray>("pin")?.fill(0)
        }

        private fun stopNfcUnlessReused() {
            if (running == null && !activity.isDestroyed) nfc?.disable(activity)
        }
    }

    private class MaybeSecurityKey(private val usbManager: UsbManager) : DeviceFilter() {
        override fun checkVendorProductIds(vendorId: Int, productId: Int) =
            usbManager.deviceList.values.any { it.vendorId == vendorId && hasPlainHid(it) }

        override fun checkUsbDevice(usbManager: UsbManager, usbDevice: UsbDevice) = hasPlainHid(usbDevice)

        private fun hasPlainHid(device: UsbDevice) = (0 until device.interfaceCount).map(device::getInterface).any {
            it.interfaceClass == UsbConstants.USB_CLASS_HID && it.interfaceSubclass == 0 && hasBothDirections(it)
        }

        private fun hasBothDirections(hid: UsbInterface) = (0 until hid.endpointCount)
            .map { hid.getEndpoint(it).direction }
            .containsAll(listOf(UsbConstants.USB_DIR_IN, UsbConstants.USB_DIR_OUT))
    }

    private fun create(call: MethodCall, session: Ctap2Session, state: CommandState): Map<String, ByteArray> {
        val needsPin = call.argument<Boolean>("needsPin")!!
        if (needsPin && CRED_PROTECT !in session.cachedInfo.extensions) throw Refusal("algorithm")
        val algorithm = if (call.argument<Boolean>("ed25519")!!) ED_DSA else ES256
        val hash = sha256(fresh())
        val permission = authorise(call, session, ClientPin.PIN_PERMISSION_MC, APPLICATION, hash)
        val made = session.makeCredential(
            hash,
            mapOf("id" to APPLICATION, "name" to "Tildeck"),
            mapOf("id" to fresh(), "name" to "Tildeck", "displayName" to "Tildeck"),
            listOf(mapOf("type" to "public-key", "alg" to algorithm)),
            null,
            if (needsPin) mapOf(CRED_PROTECT to VERIFICATION_ALWAYS) else null,
            null,
            permission?.proof,
            permission?.protocol,
            null,
            state,
        )
        return mapOf("authenticatorData" to made.authenticatorData)
    }

    private fun sign(call: MethodCall, session: Ctap2Session, state: CommandState): Map<String, ByteArray> {
        val application = call.argument<String>("application")!!
        val hash = sha256(call.argument<ByteArray>("data")!!)
        val permission = authorise(call, session, ClientPin.PIN_PERMISSION_GA, application, hash)
        val assertion = session.getAssertions(
            application,
            hash,
            listOf(mapOf("type" to "public-key", "id" to call.argument<ByteArray>("keyHandle")!!)),
            null,
            if (call.argument<Boolean>("needsTouch")!!) null else mapOf("up" to false),
            permission?.proof,
            permission?.protocol,
            state,
        ).first()
        return mapOf("authenticatorData" to assertion.authenticatorData, "signature" to assertion.signature)
    }

    private class Permission(val proof: ByteArray, val protocol: Int)

    private fun authorise(call: MethodCall, session: Ctap2Session, permission: Int, application: String, hash: ByteArray): Permission? {
        val info = session.cachedInfo
        val pin = call.argument<ByteArray>("pin")
        val hasPin = info.options["clientPin"] == true
        if (!hasPin && call.argument<Boolean>("needsPin")!!) throw Refusal("noPin")
        if (pin == null || !hasPin) return null
        val protocol = if (PinUvAuthProtocolV2.VERSION in info.pinUvAuthProtocols) PinUvAuthProtocolV2() else PinUvAuthProtocolV1()
        val clientPin = ClientPin(session, protocol)
        val typed = Charsets.UTF_8.decode(ByteBuffer.wrap(pin))
        val characters = CharArray(typed.remaining()).also(typed::get)
        try {
            val token = clientPin.getPinToken(characters, permission, application)
            try {
                return Permission(protocol.authenticate(token, hash), protocol.version)
            } finally {
                token.fill(0)
            }
        } catch (e: CtapException) {
            if (e.ctapError != CtapException.ERR_PIN_INVALID) throw e
            throw Refusal("pinWrong", triesLeft = clientPin.pinRetries.count)
        } catch (_: IllegalArgumentException) {
            throw Refusal("pinWrong")
        } finally {
            typed.array().fill('\u0000')
            characters.fill('\u0000')
            pin.fill(0)
        }
    }

    private fun refusalOf(e: Exception) = when (e) {
        is Refusal -> e
        is CtapException -> when (e.ctapError) {
            CtapException.ERR_PUAT_REQUIRED -> Refusal("pinNeeded")
            CtapException.ERR_PIN_AUTH_BLOCKED -> Refusal("pinLocked")
            CtapException.ERR_PIN_BLOCKED -> Refusal("pinBlocked")
            CtapException.ERR_PIN_NOT_SET -> Refusal("noPin")
            CtapException.ERR_NO_CREDENTIALS, CtapException.ERR_INVALID_CREDENTIAL -> Refusal("otherKey")
            CtapException.ERR_UNSUPPORTED_ALGORITHM -> Refusal("algorithm")
            CtapException.ERR_OPERATION_DENIED,
            CtapException.ERR_USER_ACTION_TIMEOUT,
            CtapException.ERR_ACTION_TIMEOUT -> Refusal("notTouched")
            CtapException.ERR_KEEPALIVE_CANCEL -> Refusal("cancelled")
            else -> Refusal("failed", "CTAP 0x%02x".format(e.ctapError))
        }
        is IOException -> Refusal("lost")
        else -> Refusal("failed", e.javaClass.simpleName)
    }

    private fun sha256(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data)

    private fun fresh() = ByteArray(32).also(SecureRandom()::nextBytes)

    private class Refusal(val code: String, val detail: String? = null, val triesLeft: Int? = null) : Exception(code)

    companion object {
        private const val NFC_TIMEOUT_MILLISECONDS = 5000
        private const val APPLICATION = "ssh:"
        private const val ES256 = -7
        private const val ED_DSA = -8
        private const val CRED_PROTECT = "credProtect"
        private const val VERIFICATION_ALWAYS = 3
    }
}
