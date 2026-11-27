package com.eidnoat.reader

import android.app.Application
import com.eidnoat.reader.core.ReaderCoreHolder

class ReaderApp : Application() {
    override fun onCreate() {
        super.onCreate()
        ReaderCoreHolder.initialize(
            dataDir = filesDir.resolve("reader_data").absolutePath,
            cacheDir = cacheDir.resolve("reader_cache").absolutePath,
            nativeLibDir = applicationInfo.nativeLibraryDir,
        )
    }
}
