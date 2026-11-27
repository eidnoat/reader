package com.eidnoat.reader.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.BuildConfig
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.webdav.WebDavActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.CoreHealthDto
import uniffi.reader_ffi.CustomAssetDto
import uniffi.reader_ffi.TtsCacheStatsDto
import uniffi.reader_ffi.WebDavConfigDto

@Composable
fun SettingsScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    health: CoreHealthDto?,
    error: String?,
    onOpenWebDav: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val pad = if (layoutClass.isTabletLike()) 24.dp else 16.dp

    var deviceId by remember { mutableStateOf("") }
    var ttsStats by remember { mutableStateOf<TtsCacheStatsDto?>(null) }
    var fonts by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }
    var textures by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }
    var webdav by remember { mutableStateOf<WebDavConfigDto?>(null) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    suspend fun reload() = withContext(Dispatchers.IO) {
        val engine = ReaderCoreHolder.engine()
        deviceId = runCatching { engine.getDeviceId() }.getOrDefault("")
        ttsStats = runCatching { engine.getTtsCacheStats() }.getOrNull()
        fonts = runCatching { engine.listCustomAssets("font") }.getOrDefault(emptyList())
        textures = runCatching { engine.listCustomAssets("texture") }.getOrDefault(emptyList())
        webdav = runCatching { WebDavActions.loadConfig(ctx) }.getOrNull()
    }

    LaunchedEffect(Unit) { reload() }

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = pad, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        statusMessage?.let { msg ->
            Card(modifier = Modifier.fillMaxWidth()) {
                Text(msg, modifier = Modifier.padding(12.dp), style = MaterialTheme.typography.bodySmall)
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "Reader ${BuildConfig.VERSION_NAME}",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = when {
                        error != null -> "Rust 内核异常: $error"
                        health != null -> "Rust Core v${health.version} · Schema v${health.schemaVersion} · 在库 ${health.activeBooks} 本"
                        else -> "正在初始化核心工作区…"
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = "设备模式: ${if (layoutClass.isTabletLike()) "平板 / 折叠屏" else "手机"} · 包名: ${BuildConfig.APPLICATION_ID}",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (deviceId.isNotBlank()) {
                    Text(
                        text = "设备标识: $deviceId",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("TTS 语音缓存", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                val stats = ttsStats
                Text(
                    text = if (stats != null) {
                        "已使用 ${formatFileSize(stats.totalBytes.toLong())} / 300.0 MB（共 ${stats.entryCount} 条合成音频）"
                    } else {
                        "正在读取缓存统计…"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedButton(
                    enabled = (stats?.entryCount ?: 0u) > 0u,
                    onClick = {
                        scope.launch {
                            val removed = withContext(Dispatchers.IO) {
                                runCatching { ReaderCoreHolder.engine().clearTtsCache() }.getOrDefault(0u)
                            }
                            statusMessage = "已清理 $removed 个 TTS 缓存文件"
                            reload()
                        }
                    },
                ) {
                    Text("清理 TTS 缓存")
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("自定义字体与纸张纹理", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                if (fonts.isEmpty() && textures.isEmpty()) {
                    Text(
                        "暂无导入字体或背景纹理，可在阅读设置面板中随时导入。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                } else {
                    (fonts + textures).forEach { asset ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text(
                                text = "[${if (asset.kind == "font") "字体" else "纹理"}] ${asset.name}",
                                style = MaterialTheme.typography.bodySmall,
                                modifier = Modifier.weight(1f),
                            )
                            IconButton(
                                onClick = {
                                    scope.launch {
                                        withContext(Dispatchers.IO) {
                                            runCatching { ReaderCoreHolder.engine().deleteCustomAsset(asset.assetId) }
                                        }
                                        statusMessage = "已删除资源: ${asset.name}"
                                        reload()
                                    }
                                },
                            ) {
                                Icon(Icons.Outlined.Delete, contentDescription = "删除资源")
                            }
                        }
                    }
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("WebDAV 跨设备同步", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                val wd = webdav
                Text(
                    text = when {
                        wd == null -> "未配置"
                        wd.enabled && wd.serverUrl.isNotBlank() -> "已启用 · ${wd.serverUrl} (${wd.rootPath})"
                        wd.serverUrl.isNotBlank() -> "已保存（未启用） · ${wd.serverUrl}"
                        else -> "尚未配置 WebDAV 服务器"
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = onOpenWebDav) {
                    Text("管理 WebDAV 同步")
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("关于与技术栈", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                Text(
                    text = "Rust Core (SQLite FTS5 / EPUB / TXT / WebDAV / Edge TTS) + PDFium + UniFFI + Jetpack Compose + Media3 ExoPlayer",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = "正式发布请配置固定签名密钥库（./scripts/init-keystore.sh --print-ci-env），避免覆盖安装签名冲突。",
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}
