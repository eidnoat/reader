package com.eidnoat.reader.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import org.json.JSONArray
import org.json.JSONObject
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Stores cloud sync secrets (WebDAV password + S3 secret key) as one JSON blob encrypted with an Android Keystore AES-GCM key. */
class SecureCredentialStore(context: Context) {
    private val prefs = context.applicationContext
        .getSharedPreferences(PREFS, Context.MODE_PRIVATE)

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

    data class Credentials(val password: String, val s3SecretKey: String)

    fun loadCredentials(): Credentials {
        val json = loadSecret(PREF_CREDENTIALS)
        if (json.isNotEmpty()) {
            runCatching {
                val o = JSONObject(json)
                return Credentials(o.optString("webdavPassword"), o.optString("s3SecretKey"))
            }
        }
        // Migrate legacy two-entry layout.
        val legacy = Credentials(loadSecret(PREF_PASSWORD), loadSecret(PREF_S3_SECRET))
        if (legacy.password.isNotEmpty() || legacy.s3SecretKey.isNotEmpty()) {
            saveCredentials(legacy.password, legacy.s3SecretKey)
        }
        return legacy
    }

    fun saveCredentials(password: String, s3SecretKey: String) {
        prefs.edit().remove(PREF_PASSWORD).remove(PREF_S3_SECRET).apply()
        if (password.isEmpty() && s3SecretKey.isEmpty()) {
            prefs.edit().remove(PREF_CREDENTIALS).apply()
            return
        }
        val json = JSONObject()
            .put("webdavPassword", password)
            .put("s3SecretKey", s3SecretKey)
            .toString()
        saveSecret(PREF_CREDENTIALS, json)
    }

    data class TranslationHeaderData(val name: String, val value: String)

    data class TranslationSecretsData(
        val apiKey: String = "",
        val extraHeaders: List<TranslationHeaderData> = emptyList(),
        val syncKeyB64: String = "",
        val syncSaltB64: String = "",
    )

    fun loadTranslationSecrets(): TranslationSecretsData {
        val json = loadSecret(PREF_TRANSLATION_SECRETS)
        if (json.isEmpty()) return TranslationSecretsData()
        return runCatching {
            val o = JSONObject(json)
            val arr = o.optJSONArray("extraHeaders")
            val headers = buildList {
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val item = arr.optJSONObject(i) ?: continue
                        val name = item.optString("name")
                        val value = item.optString("value")
                        if (name.isNotEmpty()) {
                            add(TranslationHeaderData(name, value))
                        }
                    }
                }
            }
            TranslationSecretsData(
                apiKey = o.optString("apiKey"),
                extraHeaders = headers,
                syncKeyB64 = o.optString("syncKeyB64"),
                syncSaltB64 = o.optString("syncSaltB64"),
            )
        }.getOrDefault(TranslationSecretsData())
    }

    fun saveTranslationSecrets(secrets: TranslationSecretsData) {
        if (secrets.apiKey.isEmpty() &&
            secrets.extraHeaders.isEmpty() &&
            secrets.syncKeyB64.isEmpty() &&
            secrets.syncSaltB64.isEmpty()
        ) {
            prefs.edit().remove(PREF_TRANSLATION_SECRETS).apply()
            return
        }
        val headersArr = JSONArray()
        for (h in secrets.extraHeaders) {
            headersArr.put(JSONObject().put("name", h.name).put("value", h.value))
        }
        val json = JSONObject()
            .put("apiKey", secrets.apiKey)
            .put("extraHeaders", headersArr)
            .put("syncKeyB64", secrets.syncKeyB64)
            .put("syncSaltB64", secrets.syncSaltB64)
            .toString()
        saveSecret(PREF_TRANSLATION_SECRETS, json)
    }

    fun clearTranslationSecrets() {
        prefs.edit().remove(PREF_TRANSLATION_SECRETS).apply()
    }

    private fun saveSecret(prefKey: String, value: String) {
        if (value.isEmpty()) {
            prefs.edit().remove(prefKey).apply()
            return
        }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val enc = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val payload = Base64.encodeToString(cipher.iv, Base64.NO_WRAP) + ":" +
            Base64.encodeToString(enc, Base64.NO_WRAP)
        prefs.edit().putString(prefKey, payload).apply()
    }

    private fun loadSecret(prefKey: String): String {
        val payload = prefs.getString(prefKey, null) ?: return ""
        return runCatching {
            val (iv, data) = payload.split(":", limit = 2)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                key(),
                GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP)),
            )
            String(cipher.doFinal(Base64.decode(data, Base64.NO_WRAP)), Charsets.UTF_8)
        }.getOrDefault("")
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "reader_webdav_aes_key"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val PREFS = "reader_secure_prefs"
        const val PREF_CREDENTIALS = "sync_credentials"
        const val PREF_TRANSLATION_SECRETS = "translation_secrets"
        const val PREF_PASSWORD = "webdav_password"
        const val PREF_S3_SECRET = "s3_secret_key"
    }
}
