package com.anxcye.anx_reader

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// The non-exportable AES key stays in Android Keystore. Only authenticated
// ciphertext is written to the app's no-backup directory, never preferences.
internal object VaultDeviceStore {
    private const val provider = "AndroidKeyStore"
    private fun key(alias: String, create: Boolean): SecretKey {
        val store = KeyStore.getInstance(provider).apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create)
        val params = KeyGenParameterSpec.Builder(
            alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, provider)
            .apply { init(params) }.generateKey()
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        registerStore(context, messenger, "vault")
        registerStore(context, messenger, "history")
        registerStore(context, messenger, "voice")
        registerStore(context, messenger, "ai")
        for (service in listOf("doubao", "minimax", "elevenlabs")) {
            registerStore(context, messenger, "tts-$service")
        }
        registerStore(context, messenger, "conversion")
    }

    private fun registerStore(context: Context, messenger: BinaryMessenger, scope: String) {
        val alias = "anx.$scope.device.v1"
        val file = AtomicFile(File(context.noBackupFilesDir, "$scope-device-v1"))
        MethodChannel(messenger, "anx/$scope-device",
            io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> {
                        if (!file.baseFile.exists()) {
                            result.success(null)
                        } else {
                            val sealed = file.readFully()
                            check(sealed.size >= 28)
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            cipher.init(Cipher.DECRYPT_MODE, key(alias, false), GCMParameterSpec(128, sealed, 0, 12))
                            result.success(String(cipher.doFinal(sealed, 12, sealed.size - 12), Charsets.UTF_8))
                        }
                    }
                    "write" -> {
                        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                        cipher.init(Cipher.ENCRYPT_MODE, key(alias, true))
                        check(cipher.iv.size == 12)
                        val data = cipher.iv + cipher.doFinal((call.arguments as String).toByteArray())
                        val out = file.startWrite()
                        try {
                            out.write(data)
                            file.finishWrite(out)
                        } catch (e: Exception) {
                            file.failWrite(out)
                            throw e
                        }
                        result.success(null)
                    }
                    "delete" -> {
                        val store = KeyStore.getInstance(provider).apply { load(null) }
                        if (store.containsAlias(alias)) store.deleteEntry(alias)
                        file.delete()
                        check(!file.baseFile.exists())
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("keystore", "Vault Keystore unavailable", null)
            }
        }
    }
}
