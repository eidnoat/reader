package com.eidnoat.reader

import android.app.Application
import android.content.Context
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.core.ReaderCoreHolder

class ReaderApp : Application() {
    override fun attachBaseContext(base: Context) {
        super.attachBaseContext(AppLocaleManager.wrapContext(base))
    }

    override fun onCreate() {
        super.onCreate()
        ReaderCoreHolder.initialize(
            dataDir = filesDir.resolve("reader_data").absolutePath,
            cacheDir = cacheDir.resolve("reader_cache").absolutePath,
            nativeLibDir = applicationInfo.nativeLibraryDir,
        )
        // Extract the offline dictionary from assets so SQLite can open it.
        ReaderCoreHolder.prepareDictionary(this)
    }
}
