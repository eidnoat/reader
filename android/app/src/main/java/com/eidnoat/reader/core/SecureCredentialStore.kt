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

    private fun loadUnifiedJson(): JSONObject? {
        val json = loadSecret(PREF_CREDENTIALS)
        if (json.isEmpty()) return null
        return runCatching { JSONObject(json) }.getOrNull()
    }

    private fun saveUnifiedJson(obj: JSONObject) {
        val pwd = obj.optString("webdavPassword")
        val s3 = obj.optString("s3SecretKey")
        val tr = obj.optJSONObject("translationSecrets")
        if (pwd.isEmpty() && s3.isEmpty() && tr == null) {
            prefs.edit().remove(PREF_CREDENTIALS).apply()
            return
        }
        saveSecret(PREF_CREDENTIALS, obj.toString())
    }

    fun loadCredentials(): Credentials {
        loadUnifiedJson()?.let { o ->
            return Credentials(o.optString("webdavPassword"), o.optString("s3SecretKey"))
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
        val obj = loadUnifiedJson() ?: JSONObject()
        obj.put("webdavPassword", password)
        obj.put("s3SecretKey", s3SecretKey)
        saveUnifiedJson(obj)
    }

    data class TranslationHeaderData(val name: String, val value: String)

    data class TranslationSecretsData(
        val apiKey: String = "",
        val extraHeaders: List<TranslationHeaderData> = emptyList(),
        val syncKeyB64: String = "",
        val syncSaltB64: String = "",
    )

    private fun parseTranslationSecrets(o: JSONObject): TranslationSecretsData {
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
        return TranslationSecretsData(
            apiKey = o.optString("apiKey"),
            extraHeaders = headers,
            syncKeyB64 = o.optString("syncKeyB64"),
            syncSaltB64 = o.optString("syncSaltB64"),
        )
    }

    fun loadTranslationSecrets(): TranslationSecretsData {
        loadUnifiedJson()?.optJSONObject("translationSecrets")?.let { trObj ->
            return parseTranslationSecrets(trObj)
        }
        // Migrate legacy separate translation_secrets entry into unified JSON.
        val legacyJson = loadSecret(PREF_TRANSLATION_SECRETS)
        if (legacyJson.isEmpty()) return TranslationSecretsData()
        val decoded = runCatching { parseTranslationSecrets(JSONObject(legacyJson)) }
            .getOrDefault(TranslationSecretsData())
        saveTranslationSecrets(decoded)
        prefs.edit().remove(PREF_TRANSLATION_SECRETS).apply()
        return decoded
    }

    fun saveTranslationSecrets(secrets: TranslationSecretsData) {
        prefs.edit().remove(PREF_TRANSLATION_SECRETS).apply()
        val obj = loadUnifiedJson() ?: JSONObject().apply {
            val legacyPwd = loadSecret(PREF_PASSWORD)
            val legacyS3 = loadSecret(PREF_S3_SECRET)
            if (legacyPwd.isNotEmpty() || legacyS3.isNotEmpty()) {
                put("webdavPassword", legacyPwd)
                put("s3SecretKey", legacyS3)
                prefs.edit().remove(PREF_PASSWORD).remove(PREF_S3_SECRET).apply()
            }
        }
        val isEmpty = secrets.apiKey.isEmpty() &&
            secrets.extraHeaders.isEmpty() &&
            secrets.syncKeyB64.isEmpty() &&
            secrets.syncSaltB64.isEmpty()
        if (isEmpty) {
            obj.remove("translationSecrets")
        } else {
            val headersArr = JSONArray()
            for (h in secrets.extraHeaders) {
                headersArr.put(JSONObject().put("name", h.name).put("value", h.value))
            }
            val trObj = JSONObject()
                .put("apiKey", secrets.apiKey)
                .put("extraHeaders", headersArr)
                .put("syncKeyB64", secrets.syncKeyB64)
                .put("syncSaltB64", secrets.syncSaltB64)
            obj.put("translationSecrets", trObj)
        }
        saveUnifiedJson(obj)
    }

    fun clearTranslationSecrets() {
        prefs.edit().remove(PREF_TRANSLATION_SECRETS).apply()
        val obj = loadUnifiedJson() ?: return
        obj.remove("translationSecrets")
        saveUnifiedJson(obj)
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
