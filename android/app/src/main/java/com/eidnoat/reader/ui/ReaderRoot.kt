package com.eidnoat.reader.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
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
import com.eidnoat.reader.ui.adaptive.libraryGridMinCellDp
import com.eidnoat.reader.ui.adaptive.rememberDeviceLayoutClass
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
fun ReaderRoot() {
    var selectedTab by rememberSaveable { mutableStateOf(RootTab.Library) }
    var coreHealth by remember { mutableStateOf<CoreHealthDto?>(null) }
    var coreError by remember { mutableStateOf<String?>(null) }
    val layoutClass = rememberDeviceLayoutClass()

    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            runCatching { ReaderCoreHolder.healthCheck() }
                .onSuccess { coreHealth = it }
                .onFailure { coreError = it.message ?: "Rust core init failed" }
        }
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
                            Text(stringResource(selectedTab.labelRes), fontWeight = FontWeight.SemiBold)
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
                RootTab.Library -> LibraryPlaceholderScreen(
                    modifier = Modifier.padding(innerPadding),
                    layoutClass = layoutClass,
                    health = coreHealth,
                    error = coreError,
                )
                RootTab.WebDav -> PlaceholderTabScreen(
                    modifier = Modifier.padding(innerPadding),
                    title = "WebDAV 跨设备同步",
                    subtitle = "将在 M4 接入独立 WebDAV 双向增量同步与远程目录浏览器",
                )
                RootTab.Settings -> PlaceholderTabScreen(
                    modifier = Modifier.padding(innerPadding),
                    title = "Reader ${BuildConfig.VERSION_NAME}",
                    subtitle = "Rust Core v${coreHealth?.version ?: "..."} · Schema v${coreHealth?.schemaVersion ?: 0}",
                )
            }
        }
    }
}

@Composable
private fun LibraryPlaceholderScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    health: CoreHealthDto?,
    error: String?,
) {
    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = if (layoutClass.isTabletLike()) 24.dp else 16.dp),
    ) {
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(16.dp)) {
                Text(
                    text = if (error != null) "Rust 内核异常: $error" else "Rust 内核已就绪",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = if (health != null) {
                        "版本 ${health.version} · 数据库 Schema v${health.schemaVersion} · 在库书籍 ${health.activeBooks} 本"
                    } else {
                        "正在初始化 SQLite 与核心工作区..."
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Spacer(Modifier.height(16.dp))
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minSize = layoutClass.libraryGridMinCellDp().dp),
            contentPadding = PaddingValues(bottom = 24.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item {
                Card(modifier = Modifier.fillMaxWidth().height(160.dp)) {
                    Box(Modifier.fillMaxSize().padding(12.dp), contentAlignment = Alignment.Center) {
                        Text(
                            text = "空书架\n将在 M2 支持导入 TXT / EPUB / PDF",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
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
        modifier = modifier.fillMaxSize().padding(24.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Text(subtitle, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
