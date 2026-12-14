package com.eidnoat.reader.core

import android.content.Context
import java.io.File
import uniffi.reader_ffi.CoreHealthDto
import uniffi.reader_ffi.ReaderEngine

object ReaderCoreHolder {
    @Volatile
    private var dataDirPath: String = ""

    @Volatile
    private var cacheDirPath: String = ""

    @Volatile
    private var nativeLibDirPath: String? = null

    /** Absolute path to the extracted dictionary, or null when unavailable. */
    @Volatile
    private var dictPath: String? = null

    private val lock = Any()

    @Volatile
    private var engineInstance: ReaderEngine? = null

    fun initialize(dataDir: String, cacheDir: String, nativeLibDir: String? = null) {
        dataDirPath = dataDir
        cacheDirPath = cacheDir
        nativeLibDirPath = nativeLibDir
    }

    /**
     * Extracts `assets/dict.sqlite` to [dataDir] and records its path.
     *
     * SQLite cannot open a file inside the APK, so the asset has to live on the
     * filesystem. The copy is skipped when the version file already matches.
     * A missing asset simply leaves [dictPath] null, which disables the
     * vocabulary book instead of failing startup.
     */
    fun prepareDictionary(context: Context) {
        dictPath = extractAsset(context, "dict.sqlite", "dict.version")
    }

    private fun extractAsset(context: Context, assetName: String, versionName: String): String? {
        val target = File(dataDirPath.ifEmpty { context.filesDir.absolutePath }, assetName)
        val versionFile = File(target.parentFile, "$assetName.version")
        val wantedVersion = runCatching {
            context.assets.open(versionName).bufferedReader().use { it.readText().trim() }
        }.getOrNull()

        val upToDate = target.exists() &&
            (wantedVersion == null || versionFile.takeIf { it.exists() }?.readText()?.trim() == wantedVersion)
        if (upToDate) return target.absolutePath

        return runCatching {
            target.parentFile?.mkdirs()
            context.assets.open(assetName).use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            if (wantedVersion != null) versionFile.writeText(wantedVersion)
            target.absolutePath
        }.getOrElse {
            // No dictionary shipped (or a corrupt asset): degrade gracefully.
            null
        }
    }

    fun engine(): ReaderEngine {
        engineInstance?.let { return it }
        synchronized(lock) {
            engineInstance?.let { return it }
            check(dataDirPath.isNotEmpty() && cacheDirPath.isNotEmpty()) {
                "ReaderCoreHolder.initialize() must be called before engine()"
            }
            return ReaderEngine.openWithDict(
                dataDirPath,
                cacheDirPath,
                nativeLibDirPath,
                dictPath,
            ).also { engineInstance = it }
        }
    }

    fun healthCheck(): CoreHealthDto = engine().healthCheck()
}
