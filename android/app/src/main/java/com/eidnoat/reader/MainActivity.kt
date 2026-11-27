package com.eidnoat.reader

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.eidnoat.reader.ui.ReaderRoot
import com.eidnoat.reader.ui.theme.ReaderTheme

class MainActivity : ComponentActivity() {
    private var incomingUri by mutableStateOf<Uri?>(null)
    private var volumeKeyHandler: (KeyEvent) -> Boolean = { false }

    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        incomingUri = extractViewUri(intent)
        setContent {
            ReaderTheme {
                ReaderRoot(
                    incomingUri = incomingUri,
                    onIncomingUriConsumed = { incomingUri = null },
                    onRegisterVolumeKeyHandler = { volumeKeyHandler = it },
                )
            }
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
