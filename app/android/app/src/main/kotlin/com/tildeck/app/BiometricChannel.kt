package com.tildeck.app

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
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
import java.security.KeyStore
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class BiometricChannel(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    private val keyStore: KeyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }
    private val newKeysTakeScreenLock = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R

    init {
        MethodChannel(messenger, "tildeck/biometric").setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun alias(call: MethodCall) = "tildeck-bio-" + call.argument<String>("vaultId")!!

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "support" -> result.success(support(screenLock = call.argument<Boolean>("screenLock") ?: newKeysTakeScreenLock))
            "enroll" -> enroll(call, result)
            "obtain" -> obtain(call, result)
            "remove" -> {
                try {
                    keyStore.deleteEntry(alias(call))
                } catch (_: Exception) {
                }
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
        prompt(call, cipher, screenLock, result) { ready ->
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
        prompt(call, cipher, screenLock, result) { ready -> ready.doFinal(ciphertext) }
    }

    // Without the second case a dead key fails at every unlock: engineGetKey reports it as an UnrecoverableKeyException without a cause.
    private val Exception.saysKeyIsInvalidated
        get() = this is KeyPermanentlyInvalidatedException || this is UnrecoverableKeyException && cause == null

    private fun prompt(
        call: MethodCall,
        cipher: Cipher,
        screenLock: Boolean,
        result: MethodChannel.Result,
        use: (Cipher) -> Any,
    ) {
        if (activity.supportFragmentManager.isStateSaved) {
            return result.error("interrupted", "The app is not in front", null)
        }
        var answered = false
        fun answer(block: () -> Unit) {
            if (!answered) {
                answered = true
                block()
            }
        }
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(auth: BiometricPrompt.AuthenticationResult) {
                val ready = auth.cryptoObject?.cipher
                    ?: return answer { result.error("failed", "No cipher came back", null) }
                answer {
                    try {
                        result.success(use(ready))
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
        BiometricPrompt(activity, ContextCompat.getMainExecutor(activity), callback)
            .authenticate(info, BiometricPrompt.CryptoObject(cipher))
    }

    private fun newKey(alias: String): SecretKey {
        fun spec(strongBox: Boolean): KeyGenParameterSpec {
            val builder = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setUserAuthenticationRequired(true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setUserAuthenticationParameters(
                    FOR_EVERY_USE,
                    KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
                )
            } else {
                builder.setInvalidatedByBiometricEnrollment(true)
                @Suppress("DEPRECATION")
                builder.setUserAuthenticationValidityDurationSeconds(FOR_EVERY_USE_BY_BIOMETRIC_ONLY)
            }
            if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) builder.setIsStrongBoxBacked(true)
            return builder.build()
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        return try {
            generator.init(spec(strongBox = true))
            generator.generateKey()
        } catch (e: ProviderException) {
            generator.init(spec(strongBox = false))
            generator.generateKey()
        }
    }

    companion object {
        private const val KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val TAG_BITS = 128
        private const val FOR_EVERY_USE = 0
        private const val FOR_EVERY_USE_BY_BIOMETRIC_ONLY = -1
    }
}
