package com.eidnoat.reader.ui

import android.net.Uri
import android.view.KeyEvent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.CloudSync
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Card
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.BuildConfig
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import com.eidnoat.reader.ui.library.LibraryScreen
import com.eidnoat.reader.ui.reader.ReaderScreen
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.BookSummaryDto
import uniffi.reader_ffi.CoreHealthDto

enum class RootTab(
    val labelRes: Int,
    val icon: ImageVector,
) {
    Library(R.string.nav_library, Icons.Outlined.AutoStories),
    WebDav(R.string.nav_webdav, Icons.Outlined.CloudSync),
    Settings(R.string.nav_settings, Icons.Outlined.Settings),
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReaderRoot(
    incomingUri: Uri? = null,
    onIncomingUriConsumed: () -> Unit = {},
    onRegisterVolumeKeyHandler: ((KeyEvent) -> Boolean) -> Unit = {},
) {
    var selectedTab by rememberSaveable { mutableStateOf(RootTab.Library) }
    var activeBook by remember { mutableStateOf<BookSummaryDto?>(null) }
    var libraryRefreshSignal by remember { mutableIntStateOf(0) }
    var coreHealth by remember { mutableStateOf<CoreHealthDto?>(null) }
    var coreError by remember { mutableStateOf<String?>(null) }
    val layoutClass = rememberDeviceLayoutClass()

    LaunchedEffect(selectedTab, activeBook) {
        if (activeBook == null) {
            withContext(Dispatchers.IO) {
                runCatching { ReaderCoreHolder.healthCheck() }
                    .onSuccess {
                        coreHealth = it
                        coreError = null
                    }
                    .onFailure { coreError = it.message ?: "Rust core init failed" }
            }
        }
    }

    LaunchedEffect(incomingUri) {
        if (incomingUri != null) {
            activeBook = null
            selectedTab = RootTab.Library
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
            },
        )
        return
    }

    NavigationSuiteScaffold(
        navigationSuiteItems = {
            RootTab.entries.forEach { tab ->
                item(
                    selected = selectedTab == tab,
                    onClick = { selectedTab = tab },
                    icon = { Icon(tab.icon, contentDescription = stringResource(tab.labelRes)) },
                    label = { Text(stringResource(tab.labelRes)) },
                )
            }
        },
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                stringResource(selectedTab.labelRes),
                                fontWeight = FontWeight.SemiBold,
                            )
                            Text(
                                text = if (layoutClass.isTabletLike()) "平板模式" else "手机模式",
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    },
                )
            },
        ) { innerPadding ->
            when (selectedTab) {
                RootTab.Library -> LibraryScreen(
                    modifier = Modifier.padding(innerPadding),
                    layoutClass = layoutClass,
                    incomingUri = incomingUri,
                    onIncomingUriConsumed = onIncomingUriConsumed,
                    onOpenBook = { activeBook = it },
                    refreshSignal = libraryRefreshSignal,
                )
                RootTab.WebDav -> PlaceholderTabScreen(
                    modifier = Modifier.padding(innerPadding),
                    title = "WebDAV 跨设备同步",
                    subtitle = "将在 M4 接入独立 WebDAV 双向增量同步与远程目录浏览器",
                )
                RootTab.Settings -> SettingsStatusScreen(
                    modifier = Modifier.padding(innerPadding),
                    layoutClass = layoutClass,
                    health = coreHealth,
                    error = coreError,
                )
            }
        }
    }
}

@Composable
private fun SettingsStatusScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    health: CoreHealthDto?,
    error: String?,
) {
    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = if (layoutClass.isTabletLike()) 24.dp else 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(16.dp)) {
                Text(
                    text = "Reader ${BuildConfig.VERSION_NAME}",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = if (error != null) {
                        "Rust 内核异常: $error"
                    } else if (health != null) {
                        "Rust Core v${health.version} · Schema v${health.schemaVersion} · 在库书籍 ${health.activeBooks} 本"
                    } else {
                        "正在初始化核心工作区..."
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
private fun PlaceholderTabScreen(
    modifier: Modifier = Modifier,
    title: String,
    subtitle: String,
) {
    Box(
        modifier = modifier
            .fillMaxSize()
            .padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(text = title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
