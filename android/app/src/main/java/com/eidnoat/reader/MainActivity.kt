package com.eidnoat.reader

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.Display
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.ui.ReaderRoot
import com.eidnoat.reader.ui.theme.ReaderTheme

class MainActivity : ComponentActivity() {
    private var incomingUri by mutableStateOf<Uri?>(null)
    private var volumeKeyHandler: (KeyEvent) -> Boolean = { false }

    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(AppLocaleManager.wrapContext(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
        AppLocaleManager.init(this)
        enableEdgeToEdge()
        enableHighRefreshRate()
        incomingUri = extractViewUri(intent)
        setContent {
            val currentLanguage by AppLocaleManager.languageFlow.collectAsState()
            val baseConfig = LocalConfiguration.current
            val localizedContext = remember(currentLanguage, baseConfig) {
                AppLocaleManager.wrapActivityContext(this@MainActivity, baseConfig, currentLanguage)
            }
            val localizedConfig = remember(localizedContext) {
                Configuration(localizedContext.resources.configuration)
            }
            CompositionLocalProvider(
                LocalContext provides localizedContext,
                LocalConfiguration provides localizedConfig,
            ) {
                ReaderTheme {
                    ReaderRoot(
                        incomingUri = incomingUri,
                        onIncomingUriConsumed = { incomingUri = null },
                        onRegisterVolumeKeyHandler = { volumeKeyHandler = it },
                    )
                }
            }
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        enableHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        enableHighRefreshRate()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        AppLocaleManager.syncFromSystem(this)
        enableHighRefreshRate()
    }

    private fun enableHighRefreshRate() {
        val currentDisplay: Display = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display ?: @Suppress("DEPRECATION") windowManager.defaultDisplay
        } else {
            @Suppress("DEPRECATION") windowManager.defaultDisplay
        } ?: return
        val activeMode = currentDisplay.mode ?: return
        val bestMode = currentDisplay.supportedModes
            .filter {
                it.physicalWidth == activeMode.physicalWidth &&
                    it.physicalHeight == activeMode.physicalHeight
            }
            .maxByOrNull { it.refreshRate }
            ?: return
        val lp = window.attributes
        if (lp.preferredDisplayModeId != bestMode.modeId || lp.preferredRefreshRate != bestMode.refreshRate) {
            lp.preferredDisplayModeId = bestMode.modeId
            lp.preferredRefreshRate = bestMode.refreshRate
            window.attributes = lp
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractViewUri(intent)?.let { incomingUri = it }
    }

    @SuppressLint("RestrictedApi")
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if ((event.keyCode == KeyEvent.KEYCODE_VOLUME_UP || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) &&
            volumeKeyHandler(event)
        ) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun extractViewUri(intent: Intent?): Uri? {
        if (intent?.action != Intent.ACTION_VIEW) return null
        return intent.data
    }
}
