package com.eidnoat.reader.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Stores cloud sync secrets encrypted with an Android Keystore AES-GCM key.
 *
 * All secrets live in a single encrypted preference so they are written, read,
 * and migrated together (mirrors Apple KeychainCredentialStore).
 */
class SecureCredentialStore(context: Context) {
    private val core = SecureCredentialCore(
        backend = SharedPreferencesSecretBackend(
            context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE),
        ),
        cipher = KeystoreSecretCipher(),
    )

    fun load(): SecureCredentialCore.Secrets = core.load()

    fun save(secrets: SecureCredentialCore.Secrets) = core.save(secrets)

    fun clear() = core.clear()

    private companion object {
        const val PREFS = "reader_secure_prefs"
    }
}

/** Plain key/value storage holding already-encrypted payloads. */
interface SecretBackend {
    fun read(key: String): String?
    fun write(key: String, value: String)
    fun remove(key: String)
}

/** Encrypts/decrypts secret payloads before they reach [SecretBackend]. */
interface SecretCipher {
    fun encrypt(plaintext: String): String
    fun decrypt(payload: String): String?
}

/**
 * Merge/migration logic shared by the production store and unit tests.
 *
 * Secrets used to be stored per key ([KEY_LEGACY_PASSWORD], [KEY_LEGACY_S3_SECRET]);
 * they now live in one entry ([KEY_CREDENTIALS]) so they are read and written together.
 */
class SecureCredentialCore(
    private val backend: SecretBackend,
    private val cipher: SecretCipher,
) {
    data class Secrets(
        val password: String = "",
        val s3SecretKey: String = "",
    ) {
        val isEmpty: Boolean get() = password.isEmpty() && s3SecretKey.isEmpty()
    }

    fun load(): Secrets {
        readSecret(KEY_CREDENTIALS)?.let { return decode(it) }
        return migrateLegacySecrets()
    }

    fun save(secrets: Secrets) {
        if (secrets.isEmpty) {
            clear()
            return
        }
        writeSecret(KEY_CREDENTIALS, encode(secrets))
        backend.remove(KEY_LEGACY_PASSWORD)
        backend.remove(KEY_LEGACY_S3_SECRET)
    }

    fun clear() {
        backend.remove(KEY_CREDENTIALS)
        backend.remove(KEY_LEGACY_PASSWORD)
        backend.remove(KEY_LEGACY_S3_SECRET)
    }

    /** Reads the pre-merge entries once, folds them into the combined entry, then removes them. */
    private fun migrateLegacySecrets(): Secrets {
        val legacy = Secrets(
            password = readSecret(KEY_LEGACY_PASSWORD) ?: "",
            s3SecretKey = readSecret(KEY_LEGACY_S3_SECRET) ?: "",
        )
        if (legacy.isEmpty) return Secrets()
        save(legacy)
        return legacy
    }

    private fun encode(secrets: Secrets): String =
        JSONObject()
            .put(FIELD_PASSWORD, secrets.password)
            .put(FIELD_S3_SECRET, secrets.s3SecretKey)
            .toString()

    private fun decode(json: String): Secrets = runCatching {
        val obj = JSONObject(json)
        Secrets(
            password = obj.optString(FIELD_PASSWORD, ""),
            s3SecretKey = obj.optString(FIELD_S3_SECRET, ""),
        )
    }.getOrElse { Secrets() }

    private fun writeSecret(key: String, value: String) {
        backend.write(key, cipher.encrypt(value))
    }

    private fun readSecret(key: String): String? {
        val payload = backend.read(key) ?: return null
        return cipher.decrypt(payload)
    }

    companion object {
        const val KEY_CREDENTIALS = "credentials"
        const val KEY_LEGACY_PASSWORD = "webdav_password"
        const val KEY_LEGACY_S3_SECRET = "s3_secret_key"
        private const val FIELD_PASSWORD = "password"
        private const val FIELD_S3_SECRET = "s3SecretKey"
    }
}

/** [SecretBackend] on top of SharedPreferences; payloads are already encrypted. */
class SharedPreferencesSecretBackend(
    private val prefs: android.content.SharedPreferences,
) : SecretBackend {
    override fun read(key: String): String? = prefs.getString(key, null)

    override fun write(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }

    override fun remove(key: String) {
        prefs.edit().remove(key).apply()
    }
}

/** [SecretCipher] backed by an Android Keystore AES-GCM key. */
class KeystoreSecretCipher : SecretCipher {
    override fun encrypt(plaintext: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val enc = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(enc, Base64.NO_WRAP)
    }

    override fun decrypt(payload: String): String? = runCatching {
        val (iv, data) = payload.split(":", limit = 2)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(
            Cipher.DECRYPT_MODE,
            key(),
            GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)),
        )
        String(cipher.doFinal(Base64.decode(data, Base64.NO_WRAP)), Charsets.UTF_8)
    }.getOrNull()

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER)
        gen.init(
            KeyGenParameterSpec.Builder(
                ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "reader_webdav_aes_key"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
