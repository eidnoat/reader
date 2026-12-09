package com.eidnoat.reader

import com.eidnoat.reader.core.SecretBackend
import com.eidnoat.reader.core.SecretCipher
import com.eidnoat.reader.core.SecureCredentialCore
import com.eidnoat.reader.core.SecureCredentialCore.Companion.KEY_CREDENTIALS
import com.eidnoat.reader.core.SecureCredentialCore.Companion.KEY_LEGACY_PASSWORD
import com.eidnoat.reader.core.SecureCredentialCore.Companion.KEY_LEGACY_S3_SECRET
import com.eidnoat.reader.core.SecureCredentialCore.Secrets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SecureCredentialCoreTest {
    private class FakeBackend(initial: Map<String, String> = emptyMap()) : SecretBackend {
        val items = initial.toMutableMap()
        val reads = mutableListOf<String>()

        override fun read(key: String): String? {
            reads.add(key)
            return items[key]
        }

        override fun write(key: String, value: String) {
            items[key] = value
        }

        override fun remove(key: String) {
            items.remove(key)
        }
    }

    /** Reversible, prefix-tagged stand-in for the Keystore cipher. */
    private class FakeCipher : SecretCipher {
        override fun encrypt(plaintext: String): String = PREFIX + plaintext

        override fun decrypt(payload: String): String? =
            if (payload.startsWith(PREFIX)) payload.removePrefix(PREFIX) else null

        companion object {
            const val PREFIX = "enc:"
        }
    }

    private fun core(backend: FakeBackend) = SecureCredentialCore(backend, FakeCipher())

    private fun legacy(value: String) = FakeCipher.PREFIX + value

    // Fresh install

    @Test
    fun emptyBackendLoadsEmptySecrets() {
        val backend = FakeBackend()

        assertEquals(Secrets(), core(backend).load())
        assertTrue("Empty load must not create an entry", backend.items.isEmpty())
    }

    @Test
    fun saveAndLoadRoundTrip() {
        val backend = FakeBackend()
        val secrets = Secrets(password = "pw", s3SecretKey = "sk")

        core(backend).save(secrets)

        assertEquals(secrets, core(backend).load())
    }

    @Test
    fun storedCombinedEntryIsEncrypted() {
        val backend = FakeBackend()

        core(backend).save(Secrets(password = "secret-password", s3SecretKey = "secret-s3"))

        val stored = backend.items.getValue(KEY_CREDENTIALS)
        assertTrue(stored.startsWith(FakeCipher.PREFIX))
        assertTrue(
            "Combined payload must be ciphertext, not plain JSON",
            !stored.contains("secret-password") && !stored.contains("\"password\""),
        )
    }

    // Upgrade from legacy layout

    @Test
    fun migratesLegacyPasswordIntoCombinedEntry() {
        val backend = FakeBackend(mapOf(KEY_LEGACY_PASSWORD to legacy("old-password")))

        val loaded = core(backend).load()

        assertEquals(Secrets(password = "old-password", s3SecretKey = ""), loaded)
        assertNull("Legacy entry must be removed", backend.items[KEY_LEGACY_PASSWORD])
        assertTrue(backend.items.containsKey(KEY_CREDENTIALS))
    }

    @Test
    fun migratesLegacyS3SecretIntoCombinedEntry() {
        val backend = FakeBackend(mapOf(KEY_LEGACY_S3_SECRET to legacy("old-s3")))

        val loaded = core(backend).load()

        assertEquals(Secrets(password = "", s3SecretKey = "old-s3"), loaded)
        assertNull(backend.items[KEY_LEGACY_S3_SECRET])
    }

    @Test
    fun migratesBothLegacyEntries() {
        val backend = FakeBackend(
            mapOf(
                KEY_LEGACY_PASSWORD to legacy("old-password"),
                KEY_LEGACY_S3_SECRET to legacy("old-s3"),
            ),
        )

        val loaded = core(backend).load()

        assertEquals(Secrets(password = "old-password", s3SecretKey = "old-s3"), loaded)
        assertEquals(setOf(KEY_CREDENTIALS), backend.items.keys)
    }

    @Test
    fun migrationRunsOnlyOnFirstLoad() {
        val backend = FakeBackend(mapOf(KEY_LEGACY_PASSWORD to legacy("old-password")))
        val sut = core(backend)

        sut.load()
        backend.reads.clear()
        sut.load()

        assertEquals(
            "After migration a load must touch the combined entry only",
            listOf(KEY_CREDENTIALS),
            backend.reads,
        )
    }

    // Corrupt / partial data

    @Test
    fun undecryptableCombinedEntryFallsBackToLegacyData() {
        val backend = FakeBackend(
            mapOf(
                KEY_CREDENTIALS to "garbage",
                KEY_LEGACY_PASSWORD to legacy("old-password"),
                KEY_LEGACY_S3_SECRET to legacy("old-s3"),
            ),
        )

        val loaded = core(backend).load()

        assertEquals(Secrets(password = "old-password", s3SecretKey = "old-s3"), loaded)
    }

    @Test
    fun corruptCombinedEntryWithoutLegacyDataYieldsEmptySecrets() {
        val backend = FakeBackend(mapOf(KEY_CREDENTIALS to legacy("not json")))

        assertEquals(Secrets(), core(backend).load())
    }

    // Overwrite / clear

    @Test
    fun saveReplacesLegacyEntries() {
        val backend = FakeBackend(
            mapOf(
                KEY_LEGACY_PASSWORD to legacy("old-password"),
                KEY_LEGACY_S3_SECRET to legacy("old-s3"),
            ),
        )
        val fresh = Secrets(password = "new", s3SecretKey = "new-s3")

        core(backend).save(fresh)

        assertEquals(setOf(KEY_CREDENTIALS), backend.items.keys)
        assertEquals(fresh, core(backend).load())
    }

    @Test
    fun saveEmptySecretsClearsEverything() {
        val backend = FakeBackend()
        core(backend).save(Secrets(password = "pw", s3SecretKey = "sk"))
        backend.items[KEY_LEGACY_PASSWORD] = legacy("stale")

        core(backend).save(Secrets())

        assertTrue(backend.items.isEmpty())
    }

    @Test
    fun clearRemovesCombinedAndLegacyEntries() {
        val backend = FakeBackend()
        core(backend).save(Secrets(password = "pw", s3SecretKey = "sk"))
        backend.items[KEY_LEGACY_PASSWORD] = legacy("stale")

        core(backend).clear()

        assertTrue(backend.items.isEmpty())
    }
}
