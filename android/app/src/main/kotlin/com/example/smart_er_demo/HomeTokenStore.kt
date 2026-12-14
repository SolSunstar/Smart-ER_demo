package com.example.smart_er_demo

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Debug-only fictional Home Token; never log a credential or address. */
internal class HomeTokenStore(context: Context) {
    private val directory = context.noBackupFilesDir
    private val pending = File(directory, "home_token_pending")
    private val encrypted = AtomicFile(File(directory, "home_token_encrypted"))
    private val alias = "smart_er_demo_home_token_v1"
    private val references = mapOf("R-001" to "DEMO-HOME-JORDAN", "R-002" to "DEMO-HOME-TAYLOR")

    // Android Keystore holds the AES key. The encrypted token file lives in
    // noBackupFilesDir; it is not bundled into APKs or copied to cloud backups.
    private fun key(create: Boolean): SecretKey? {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(alias, null) as? SecretKey
        if (existing != null || !create) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
        }.generateKey()
    }

    private fun parse(data: ByteArray): JSONObject {
        require(data.size in 1..1024)
        val item = JSONObject(data.toString(Charsets.UTF_8))
        val participant = item.getString("participant")
        require(references[participant] == item.getString("homeReference"))
        require(item.getString("token").matches(Regex("[A-Za-z0-9_-]{43}")))
        require(item.getString("label").length in 1..100)
        return item
    }

    // Import a staff-provisioned fixture and atomically replace its ciphertext.
    // The pending plaintext is deleted only after the encrypted write succeeds.
    fun importPending(): Boolean {
        if (Build.VERSION.SDK_INT < 23) return false
        if (!pending.exists()) return true
        return try {
            require(pending.length() in 1L..1024L)
            val data = pending.readBytes()
            parse(data)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key(true) ?: error("Missing key"))
            val iv = cipher.iv
            require(iv.size == 12)
            val bytes = iv + cipher.doFinal(data)
            val output = encrypted.startWrite()
            try {
                output.write(bytes)
                encrypted.finishWrite(output)
            } catch (error: Exception) {
                encrypted.failWrite(output)
                throw error
            }
            // Never leave a successfully imported plaintext provisioning file behind.
            pending.delete()
        } catch (_: Exception) {
            // Do not fall back to an older credential after a failed replacement.
            false
        }
    }

    // Authenticate/decrypt the stored record and reject a mismatched rider.
    // Server-side hash verification is still required for destination approval.
    fun read(participant: String): Map<String, String>? {
        if (participant !in references || !importPending()) return null
        return try {
            val bytes = encrypted.readFully()
            require(bytes.size in 29..1100)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(false) ?: return null,
                GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
            val item = parse(cipher.doFinal(bytes.copyOfRange(12, bytes.size)))
            if (item.getString("participant") != participant) return null
            mapOf("token" to item.getString("token"), "label" to item.getString("label"))
        } catch (_: Exception) {
            null
        }
    }
}
