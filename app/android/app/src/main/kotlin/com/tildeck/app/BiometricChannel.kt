package com.tildeck.app

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators.BIOMETRIC_STRONG
import androidx.biometric.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.ProviderException
import java.security.Signature
import java.security.UnrecoverableKeyException
import java.security.spec.ECGenParameterSpec
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class BiometricChannel(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    private val keyStore: KeyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }
    private val newKeysTakeScreenLock = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
    private var openPrompt: BiometricPrompt? = null

    init {
        MethodChannel(messenger, "tildeck/biometric").setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun alias(call: MethodCall) = "tildeck-bio-" + call.argument<String>("vaultId")!!

    private fun deviceKeyAlias(call: MethodCall) = "tildeck-key-" + call.argument<String>("id")!!

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "support" -> result.success(support(screenLock = call.argument<Boolean>("screenLock") ?: newKeysTakeScreenLock))
            "keySupport" -> result.success(support(screenLock = false))
            "enroll" -> enroll(call, result)
            "obtain" -> obtain(call, result)
            "remove" -> {
                try {
                    keyStore.deleteEntry(alias(call))
                } catch (_: Exception) {
                }
                result.success(null)
            }
            "createKey" -> createDeviceKey(call, result)
            "keyState" -> deviceKeyState(call, result)
            "signWithKey" -> signWithDeviceKey(call, result)
            "removeKey" -> removeDeviceKey(call, result)
            "cancelPrompt" -> {
                openPrompt?.cancelAuthentication()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun support(screenLock: Boolean) = when {
        !canAuthenticate(screenLock) -> "none"
        screenLock -> "screen_lock"
        else -> "available"
    }

    private fun authenticators(screenLock: Boolean) =
        if (screenLock) BIOMETRIC_STRONG or DEVICE_CREDENTIAL else BIOMETRIC_STRONG

    private fun canAuthenticate(screenLock: Boolean) =
        BiometricManager.from(activity).canAuthenticate(authenticators(screenLock)) == BiometricManager.BIOMETRIC_SUCCESS

    private fun enroll(call: MethodCall, result: MethodChannel.Result) {
        val screenLock = newKeysTakeScreenLock
        if (!canAuthenticate(screenLock)) return result.error("unavailable", "Nothing to authenticate with is set up", null)
        val alias = alias(call)
        val key = call.argument<ByteArray>("key")!!
        val cipher: Cipher
        try {
            keyStore.deleteEntry(alias)
            val secret = newKey(alias)
            cipher = Cipher.getInstance(TRANSFORMATION).apply { init(Cipher.ENCRYPT_MODE, secret) }
        } catch (e: Exception) {
            return result.error("failed", e.toString(), null)
        }
        prompt(call, BiometricPrompt.CryptoObject(cipher), screenLock, result) { released ->
            val ready = released.cipher!!
            val ciphertext = ready.doFinal(key)
            mapOf("nonce" to ready.iv, "ciphertext" to ciphertext, "screenLock" to screenLock)
        }
    }

    private fun obtain(call: MethodCall, result: MethodChannel.Result) {
        val screenLock = call.argument<Boolean>("screenLock") == true
        if (!canAuthenticate(screenLock)) return result.error("unavailable", "Nothing to authenticate with is set up", null)
        val nonce = call.argument<ByteArray>("nonce")!!
        val ciphertext = call.argument<ByteArray>("ciphertext")!!
        val cipher: Cipher
        try {
            val secret = keyStore.getKey(alias(call), null) as SecretKey?
                ?: return result.error("invalidated", "The Keystore key is gone", null)
            cipher = Cipher.getInstance(TRANSFORMATION).apply {
                init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(TAG_BITS, nonce))
            }
        } catch (e: Exception) {
            return result.error(if (e.saysKeyIsInvalidated) "invalidated" else "failed", e.toString(), null)
        }
        prompt(call, BiometricPrompt.CryptoObject(cipher), screenLock, result) { released ->
            released.cipher!!.doFinal(ciphertext)
        }
    }

    // Without the second case a dead key fails at every unlock: engineGetKey reports it as an UnrecoverableKeyException without a cause.
    private val Exception.saysKeyIsInvalidated
        get() = this is KeyPermanentlyInvalidatedException || this is UnrecoverableKeyException && cause == null

    private fun createDeviceKey(call: MethodCall, result: MethodChannel.Result) {
        if (!canAuthenticate(screenLock = false)) return result.error("unavailable", "No strong biometric is set up", null)
        val alias = deviceKeyAlias(call)
        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE)
        val pair = try {
            inStrongBoxIfPossible { strongBox ->
                generator.initialize(
                    KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
                        .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                        .setDigests(KeyProperties.DIGEST_SHA256)
                        .askingEveryTime(strongBox, screenLock = false)
                        .build()
                )
                generator.generateKeyPair()
            }
        } catch (e: Exception) {
            return result.error("failed", e.toString(), null)
        }
        if (!pair.private.isInSecureHardware) {
            keyStore.deleteEntry(alias)
            return result.error("unprotected", "The key is not in secure hardware", null)
        }
        result.success(pair.public.encoded)
    }

    private val PrivateKey.isInSecureHardware: Boolean
        get() {
            val info = KeyFactory.getInstance(algorithm, KEYSTORE).getKeySpec(this, KeyInfo::class.java)
            @Suppress("DEPRECATION")
            return if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) info.isInsideSecureHardware
            else info.securityLevel != KeyProperties.SECURITY_LEVEL_SOFTWARE && info.securityLevel != KeyProperties.SECURITY_LEVEL_UNKNOWN
        }

    private fun deviceKeySignature(call: MethodCall): Signature? {
        val key = keyStore.getKey(deviceKeyAlias(call), null) as PrivateKey? ?: return null
        return Signature.getInstance("SHA256withECDSA").apply { initSign(key) }
    }

    private fun deviceKeyState(call: MethodCall, result: MethodChannel.Result) {
        try {
            result.success(if (deviceKeySignature(call) == null) "missing" else "here")
        } catch (e: Exception) {
            if (e.saysKeyIsInvalidated) result.success("invalidated") else result.error("failed", e.toString(), null)
        }
    }

    private fun signWithDeviceKey(call: MethodCall, result: MethodChannel.Result) {
        val data = call.argument<ByteArray>("data")!!
        val signature = try {
            deviceKeySignature(call) ?: return result.error("not_found", "The Keystore key is gone", null)
        } catch (e: Exception) {
            return result.error(if (e.saysKeyIsInvalidated) "invalidated" else "failed", e.toString(), null)
        }
        if (!canAuthenticate(screenLock = false)) return result.error("unavailable", "No strong biometric is available", null)
        prompt(call, BiometricPrompt.CryptoObject(signature), screenLock = false, result) { released ->
            released.signature!!.run {
                update(data)
                sign()
            }
        }
    }

    private fun removeDeviceKey(call: MethodCall, result: MethodChannel.Result) {
        val alias = deviceKeyAlias(call)
        try {
            if (keyStore.containsAlias(alias)) keyStore.deleteEntry(alias)
            result.success(null)
        } catch (e: Exception) {
            result.error("failed", e.toString(), null)
        }
    }

    private fun prompt(
        call: MethodCall,
        crypto: BiometricPrompt.CryptoObject,
        screenLock: Boolean,
        result: MethodChannel.Result,
        use: (BiometricPrompt.CryptoObject) -> Any,
    ) {
        if (openPrompt != null) return result.error("interrupted", "Another prompt is open", null)
        if (activity.supportFragmentManager.isStateSaved) {
            return result.error("interrupted", "The app is not in front", null)
        }
        var answered = false
        fun answer(block: () -> Unit) {
            if (!answered) {
                answered = true
                openPrompt = null
                block()
            }
        }
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(auth: BiometricPrompt.AuthenticationResult) {
                val released = auth.cryptoObject
                    ?: return answer { result.error("failed", "No key came back", null) }
                answer {
                    try {
                        result.success(use(released))
                    } catch (e: Exception) {
                        result.error("failed", e.toString(), null)
                    }
                }
            }

            override fun onAuthenticationError(code: Int, message: CharSequence) {
                val kind = when (code) {
                    BiometricPrompt.ERROR_USER_CANCELED,
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON -> "cancelled"
                    BiometricPrompt.ERROR_CANCELED -> "interrupted"
                    BiometricPrompt.ERROR_NO_BIOMETRICS,
                    BiometricPrompt.ERROR_NO_DEVICE_CREDENTIAL,
                    BiometricPrompt.ERROR_HW_NOT_PRESENT,
                    BiometricPrompt.ERROR_HW_UNAVAILABLE,
                    BiometricPrompt.ERROR_LOCKOUT,
                    BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "unavailable"
                    else -> "failed"
                }
                answer { result.error(kind, message.toString(), null) }
            }
        }
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(call.argument<String>("title") ?: "Tildeck")
            .setSubtitle(call.argument<String>("subtitle"))
            .apply { if (!screenLock) setNegativeButtonText(call.argument<String>("cancel") ?: "Cancel") }
            .setAllowedAuthenticators(authenticators(screenLock))
            .setConfirmationRequired(false)
            .build()
        openPrompt = BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback).apply {
            authenticate(info, crypto)
        }
    }

    private fun newKey(alias: String): SecretKey {
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        return inStrongBoxIfPossible { strongBox ->
            generator.init(
                KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .askingEveryTime(strongBox, newKeysTakeScreenLock)
                    .build()
            )
            generator.generateKey()
        }
    }

    private fun KeyGenParameterSpec.Builder.askingEveryTime(strongBox: Boolean, screenLock: Boolean) = apply {
        setUserAuthenticationRequired(true)
        if (!screenLock) setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            setUserAuthenticationParameters(
                FOR_EVERY_USE,
                if (screenLock) KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL
                else KeyProperties.AUTH_BIOMETRIC_STRONG,
            )
        } else {
            @Suppress("DEPRECATION")
            setUserAuthenticationValidityDurationSeconds(FOR_EVERY_USE_BY_BIOMETRIC_ONLY)
        }
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) setIsStrongBoxBacked(true)
    }

    private fun <T> inStrongBoxIfPossible(generate: (strongBox: Boolean) -> T): T =
        try {
            generate(true)
        } catch (_: ProviderException) {
            generate(false)
        }

    companion object {
        private const val KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val TAG_BITS = 128
        private const val FOR_EVERY_USE = 0
        private const val FOR_EVERY_USE_BY_BIOMETRIC_ONLY = -1
    }
}
