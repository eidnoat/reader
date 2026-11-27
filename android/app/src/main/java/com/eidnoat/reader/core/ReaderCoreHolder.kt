package com.eidnoat.reader.core

import uniffi.reader_ffi.CoreHealthDto
import uniffi.reader_ffi.ReaderEngine

object ReaderCoreHolder {
    @Volatile
    private var dataDirPath: String = ""

    @Volatile
    private var cacheDirPath: String = ""

    @Volatile
    private var nativeLibDirPath: String? = null

    private val lock = Any()

    @Volatile
    private var engineInstance: ReaderEngine? = null

    fun initialize(dataDir: String, cacheDir: String, nativeLibDir: String? = null) {
        dataDirPath = dataDir
        cacheDirPath = cacheDir
        nativeLibDirPath = nativeLibDir
    }

    fun engine(): ReaderEngine {
        engineInstance?.let { return it }
        synchronized(lock) {
            engineInstance?.let { return it }
            check(dataDirPath.isNotEmpty() && cacheDirPath.isNotEmpty()) {
                "ReaderCoreHolder.initialize() must be called before engine()"
            }
            return ReaderEngine.open(dataDirPath, cacheDirPath, nativeLibDirPath)
                .also { engineInstance = it }
        }
    }

    fun healthCheck(): CoreHealthDto = engine().healthCheck()
}
