package io.github.emmetmattie.midair

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Settings. Your API key is encrypted with a key that never leaves the phone's secure storage. */
class Prefs(context: Context) {
    private val p = context.applicationContext.getSharedPreferences("midair", Context.MODE_PRIVATE)
    var model: String
        get() = p.getString("model", null)?.takeIf { it.isNotBlank() } ?: MODEL
        set(v) = p.edit().putString("model", v.trim()).apply()
    var askFirst: Boolean
        get() = p.getBoolean("askFirst", true)
        set(v) = p.edit().putBoolean("askFirst", v).apply()
    var speak: Boolean
        get() = p.getBoolean("speak", true)
        set(v) = p.edit().putBoolean("speak", v).apply()
    var key: String
        get() = runCatching {
            val b = Base64.decode(p.getString("key", null) ?: return "", Base64.NO_WRAP)
            val c = Cipher.getInstance(AES); c.init(Cipher.DECRYPT_MODE, secret(), GCMParameterSpec(128, b, 0, 12))
            String(c.doFinal(b, 12, b.size - 12))
        }.getOrDefault("")
        set(v) {
            if (v.isBlank()) { p.edit().remove("key").apply(); return }
            val c = Cipher.getInstance(AES); c.init(Cipher.ENCRYPT_MODE, secret())
            p.edit().putString("key", Base64.encodeToString(c.iv + c.doFinal(v.trim().toByteArray()), Base64.NO_WRAP)).apply()
        }

    private fun secret(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey("midair", null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder("midair", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }
    companion object { const val MODEL = "openai/gpt-6.1-terra"; private const val AES = "AES/GCM/NoPadding" }
}
