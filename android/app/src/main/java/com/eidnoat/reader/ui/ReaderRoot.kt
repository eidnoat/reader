package com.eidnoat.reader.ui

import android.net.Uri
import android.view.KeyEvent
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.adaptive.navigationsuite.NavigationSuiteScaffold
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import com.eidnoat.reader.ui.library.LibraryScreen
import com.eidnoat.reader.ui.reader.ReaderScreen
import com.eidnoat.reader.ui.settings.DefaultReadingLayoutScreen
import com.eidnoat.reader.ui.settings.SettingsScreen
import com.eidnoat.reader.ui.webdav.WebDavActions
import com.eidnoat.reader.ui.webdav.WebDavScreen
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.CoreHealthDto

enum class RootTab(
    val labelRes: Int,
    val icon: ImageVector,
) {
    Library(R.string.nav_library, Icons.Outlined.AutoStories),
    Settings(R.string.nav_settings, Icons.Outlined.Settings),
}

enum class SettingsSubPage {
    Main,
    CloudSync,
    DefaultReadingSettings,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderRoot(
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onRegisterVolumeKeyHandler: ((KeyEvent) -> Boolean) -> Unit = {},
) {
    var selectedTab by rememberSaveable { mutableStateOf(RootTab.Library) }
    var settingsSubPage by rememberSaveable { mutableStateOf(SettingsSubPage.Main) }
    var activeBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var libraryRefreshSignal by remember { mutableIntStateOf(0) }
    var coreHealth by remember { mutableStateOf<CoreHealthDto?>(null) }
    var coreError by remember { mutableStateOf<String?>(null) }
    val layoutClass = rememberDeviceLayoutClass()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    LaunchedEffect(selectedTab, activeBook, settingsSubPage) {
        if (activeBook == null) {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.healthCheck() }
                    .onSuccess {
                        coreHealth = it
                        coreError = null
                    }
                    .onFailure { coreError = it.message ?: context.getString(R.string.rust_core_init_failed) }
            }
        }
    }

    LaunchedEffect(incomingUri) {
        if (incomingUri != null) {
            activeBook = null
            selectedTab = RootTab.Library
            settingsSubPage = SettingsSubPage.Main
        }
    }

    val openingBook = activeBook
    if (openingBook != null) {
        ReaderScreen(
            book = openingBook,
            layoutClass = layoutClass,
            onRegisterVolumeKeyHandler = onRegisterVolumeKeyHandler,
            onBack = {
                activeBook = null
                libraryRefreshSignal += 1
                scope.launch {
                    delay(800)
                    WebDavActions.syncIfEnabled(context)
                    libraryRefreshSignal += 1
                }
            },
        )
        return
    }

    if (selectedTab == RootTab.Settings && settingsSubPage != SettingsSubPage.Main) {
        BackHandler {
            settingsSubPage = SettingsSubPage.Main
        }
    }

    NavigationSuiteScaffold(
        navigationSuiteItems = {
            RootTab.entries.forEach { tab ->
                val isSelected = selectedTab == tab
                item(
                    selected = isSelected,
                    onClick = {
                        if (isSelected && tab == RootTab.Settings) {
                            settingsSubPage = SettingsSubPage.Main
                        }
                        selectedTab = tab
                    },
                    icon = { Icon(tab.icon, contentDescription = stringResource(tab.labelRes)) },
                    label = {
                        Text(
                            text = stringResource(tab.labelRes),
                            fontWeight = if (isSelected) FontWeight.Bold else FontWeight.Normal,
                        )
                    },
                )
            }
        },
    ) {
        Scaffold(
            topBar = {
                if (selectedTab != RootTab.Library) {
                    val titleRes = when (settingsSubPage) {
                        SettingsSubPage.CloudSync -> R.string.cloud_sync_title
                        SettingsSubPage.DefaultReadingSettings -> R.string.default_reading_settings_title
                        SettingsSubPage.Main -> selectedTab.labelRes
                    }
                    TopAppBar(
                        navigationIcon = {
                            if (settingsSubPage != SettingsSubPage.Main) {
                                IconButton(onClick = { settingsSubPage = SettingsSubPage.Main }) {
                                    Icon(
                                        Icons.AutoMirrored.Outlined.ArrowBack,
                                        contentDescription = stringResource(R.string.action_back),
                                    )
                                }
                            }
                        },
                        title = {
                            Text(
                                stringResource(titleRes),
                                fontWeight = FontWeight.SemiBold,
                            )
                        },
                    )
                }
            },
        ) { innerPadding ->
            when (selectedTab) {
                RootTab.Library -> LibraryScreen(
                    modifier = Modifier.padding(innerPadding),
                    layoutClass = layoutClass,
                    incomingUri = incomingUri,
                    onIncomingUriConsumed = onIncomingUriConsumed,
                    onOpenBook = { b ->
                        if (b.hasLocalFile) {
                            activeBook = b
                        } else if (b.hasFileOnRemote) {
                            scope.launch {
                                Toast.makeText(
                                    context,
                                    context.getString(R.string.downloading_from_cloud),
                                    Toast.LENGTH_SHORT,
                                ).show()
                                runCatching { WebDavActions.downloadBook(context, b.bookId) }
                                    .onSuccess {
                                        libraryRefreshSignal += 1
                                        activeBook = it
                                    }
                                    .onFailure {
                                        Toast.makeText(
                                            context,
                                            context.getString(R.string.download_failed_fmt, it.message.orEmpty()),
                                            Toast.LENGTH_LONG,
                                        ).show()
                                    }
                            }
                        }
                    },
                    refreshSignal = libraryRefreshSignal,
                )
                RootTab.Settings -> when (settingsSubPage) {
                    SettingsSubPage.Main -> SettingsScreen(
                        modifier = Modifier.padding(innerPadding),
                        layoutClass = layoutClass,
                        health = coreHealth,
                        error = coreError,
                        onOpenCloudSync = { settingsSubPage = SettingsSubPage.CloudSync },
                        onOpenDefaultReadingLayout = { settingsSubPage = SettingsSubPage.DefaultReadingSettings },
                    )
                    SettingsSubPage.CloudSync -> WebDavScreen(
                        modifier = Modifier.padding(innerPadding),
                        layoutClass = layoutClass,
                        onLibraryChanged = { libraryRefreshSignal += 1 },
                    )
                    SettingsSubPage.DefaultReadingSettings -> DefaultReadingLayoutScreen(
                        modifier = Modifier.padding(innerPadding),
                        layoutClass = layoutClass,
                    )
                }
            }
        }
    }
}
