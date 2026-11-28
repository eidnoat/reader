package com.eidnoat.reader.ui.settings

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.BuildConfig
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.reader.ViewSettingsEditor
import com.eidnoat.reader.ui.reader.ViewSettingsState
import com.eidnoat.reader.ui.reader.themePresetLabel
import com.eidnoat.reader.ui.webdav.WebDavActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.CoreHealthDto
import uniffi.reader_ffi.CustomAssetDto
import uniffi.reader_ffi.TtsCacheStatsDto
import uniffi.reader_ffi.WebDavConfigDto
import java.io.File
import java.util.UUID
import kotlin.math.roundToInt

@Composable
fun SettingsScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    health: CoreHealthDto?,
    error: String?,
    onOpenCloudSync: () -> Unit,
    onOpenDefaultReadingLayout: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val isTablet = layoutClass.isTabletLike()
    val pad = if (isTablet) 24.dp else 16.dp

    var deviceId by remember { mutableStateOf("") }
    var ttsStats by remember { mutableStateOf<TtsCacheStatsDto?>(null) }
    var fonts by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }
    var textures by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }
    var webdav by remember { mutableStateOf<WebDavConfigDto?>(null) }
    var defaultSettings by remember { mutableStateOf<ViewSettingsState?>(null) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    suspend fun reload() = withContext(Dispatchers.IO) {
        val engine = ReaderCoreHolder.engine()
        deviceId = runCatching { engine.getDeviceId() }.getOrDefault("")
        ttsStats = runCatching { engine.getTtsCacheStats() }.getOrNull()
        fonts = runCatching { engine.listCustomAssets("font") }.getOrDefault(emptyList())
        textures = runCatching { engine.listCustomAssets("texture") }.getOrDefault(emptyList())
        webdav = runCatching { WebDavActions.loadConfig(ctx) }.getOrNull()
        defaultSettings = runCatching {
            ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet, null))
        }.getOrNull()
    }

    LaunchedEffect(isTablet) { reload() }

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
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(R.string.settings_default_layout_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                val ds = defaultSettings ?: ViewSettingsState()
                val flowLabel = stringResource(
                    if (ds.readingFlow == "scrolled") R.string.settings_flow_scrolled else R.string.settings_flow_paginated,
                )
                val themeLabel = themePresetLabel(ds.themePreset)
                Text(
                    text = stringResource(
                        R.string.settings_default_layout_desc_fmt,
                        themeLabel,
                        ds.fontSizeSp.roundToInt(),
                        flowLabel,
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = onOpenDefaultReadingLayout) {
                    Text(stringResource(R.string.settings_default_layout_btn))
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(R.string.settings_cloud_sync_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                val wd = webdav
                val providerName = stringResource(R.string.sync_provider_webdav)
                Text(
                    text = when {
                        wd != null && wd.enabled && wd.serverUrl.isNotBlank() ->
                            stringResource(R.string.settings_cloud_sync_enabled_fmt, providerName, wd.serverUrl, wd.rootPath)
                        wd != null && wd.serverUrl.isNotBlank() ->
                            stringResource(R.string.settings_cloud_sync_saved_fmt, providerName, wd.serverUrl)
                        else -> stringResource(R.string.settings_cloud_sync_unconfigured)
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = onOpenCloudSync) {
                    Text(stringResource(R.string.settings_cloud_sync_btn))
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(R.string.settings_tts_cache_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                val stats = ttsStats
                Text(
                    text = if (stats != null) {
                        stringResource(
                            R.string.settings_tts_cache_stats_fmt,
                            formatFileSize(stats.totalBytes.toLong()),
                            stats.entryCount.toInt(),
                        )
                    } else {
                        stringResource(R.string.settings_tts_cache_loading)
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
                            statusMessage = ctx.getString(R.string.settings_tts_cache_cleared_fmt, removed.toInt())
                            reload()
                        }
                    },
                ) {
                    Text(stringResource(R.string.settings_tts_cache_clear))
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(R.string.settings_custom_assets_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                if (fonts.isEmpty() && textures.isEmpty()) {
                    Text(
                        stringResource(R.string.settings_custom_assets_empty),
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
                            val tag = stringResource(
                                if (asset.kind == "font") R.string.settings_asset_font_tag else R.string.settings_asset_texture_tag,
                            )
                            Text(
                                text = "[$tag] ${asset.name}",
                                style = MaterialTheme.typography.bodySmall,
                                modifier = Modifier.weight(1f),
                            )
                            IconButton(
                                onClick = {
                                    scope.launch {
                                        withContext(Dispatchers.IO) {
                                            runCatching { ReaderCoreHolder.engine().deleteCustomAsset(asset.assetId) }
                                        }
                                        statusMessage = ctx.getString(R.string.settings_asset_deleted_fmt, asset.name)
                                        reload()
                                    }
                                },
                            ) {
                                Icon(
                                    Icons.Outlined.Delete,
                                    contentDescription = stringResource(R.string.settings_asset_delete_cd),
                                )
                            }
                        }
                    }
                }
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
                        error != null -> stringResource(R.string.settings_core_err_fmt, error)
                        health != null -> stringResource(
                            R.string.settings_core_ok_fmt,
                            health.version,
                            health.schemaVersion.toInt(),
                            health.activeBooks.toInt(),
                        )
                        else -> stringResource(R.string.settings_core_initializing)
                    },
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                val deviceLabel = stringResource(
                    if (isTablet) R.string.settings_device_tablet else R.string.settings_device_phone,
                )
                Text(
                    text = stringResource(R.string.settings_device_mode_pkg_fmt, deviceLabel, BuildConfig.APPLICATION_ID),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (deviceId.isNotBlank()) {
                    Text(
                        text = stringResource(R.string.settings_device_id_fmt, deviceId),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(
                    text = stringResource(R.string.settings_about_stack),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
fun DefaultReadingLayoutScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val isTablet = layoutClass.isTabletLike()
    val globalScope = if (isTablet) "global:tablet" else "global:phone"

    var settings by remember { mutableStateOf(if (isTablet) ViewSettingsState.defaultForTablet() else ViewSettingsState()) }
    var customFonts by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }
    var customTextures by remember { mutableStateOf<List<CustomAssetDto>>(emptyList()) }

    LaunchedEffect(isTablet) {
        withContext(Dispatchers.IO) {
            val engine = ReaderCoreHolder.engine()
            runCatching { engine.getViewSettingsJson(isTablet, null) }.getOrNull()?.let { raw ->
                settings = ViewSettingsState.fromJson(raw)
            }
            customFonts = runCatching { engine.listCustomAssets("font") }.getOrDefault(emptyList())
            customTextures = runCatching { engine.listCustomAssets("texture") }.getOrDefault(emptyList())
        }
    }

    fun updateGlobal(transform: (ViewSettingsState) -> ViewSettingsState) {
        val updated = transform(settings)
        settings = updated
        scope.launch(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().saveViewSettingsJson(globalScope, updated.toJson())
            }
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        ViewSettingsEditor(
            settings = settings,
            customFonts = customFonts,
            customTextures = customTextures,
            isGlobalDefaultMode = true,
            isTablet = isTablet,
            modifier = Modifier.fillMaxSize(),
            onUpdateSettings = ::updateGlobal,
            onImportCustomAsset = { kind, uri ->
                val appCtx = ctx.applicationContext
                scope.launch {
                    val res = withContext(Dispatchers.IO) {
                        runCatching {
                            val name = resolveAssetDisplayName(appCtx, uri) ?: "custom.$kind"
                            val tmpDir = File(appCtx.cacheDir, "asset_tmp").apply { mkdirs() }
                            val tmpFile = File(tmpDir, "${UUID.randomUUID()}_$name")
                            try {
                                val input = appCtx.contentResolver.openInputStream(uri)
                                    ?: error(appCtx.getString(R.string.library_unreadable_file))
                                input.use { src -> tmpFile.outputStream().use { dst -> src.copyTo(dst) } }
                                ReaderCoreHolder.engine().importCustomAsset(kind, tmpFile.absolutePath, name)
                            } finally {
                                tmpFile.delete()
                            }
                        }
                    }
                    res.onSuccess { asset ->
                        val updatedList = withContext(Dispatchers.IO) {
                            runCatching { ReaderCoreHolder.engine().listCustomAssets(kind) }.getOrDefault(emptyList())
                        }
                        if (kind == "font") {
                            customFonts = updatedList
                            updateGlobal { it.copy(customFontId = asset.assetId) }
                            snackbarHostState.showSnackbar(ctx.getString(R.string.reader_font_imported_fmt, asset.name))
                        } else {
                            customTextures = updatedList
                            updateGlobal { it.copy(backgroundTextureId = asset.assetId) }
                            snackbarHostState.showSnackbar(ctx.getString(R.string.reader_texture_imported_fmt, asset.name))
                        }
                    }.onFailure { err ->
                        snackbarHostState.showSnackbar(
                            ctx.getString(R.string.library_import_failed_fmt, err.message.orEmpty()),
                        )
                    }
                }
            },
            onDeleteCustomAsset = { asset ->
                scope.launch {
                    withContext(Dispatchers.IO) {
                        runCatching { ReaderCoreHolder.engine().deleteCustomAsset(asset.assetId) }
                    }
                    val updatedList = withContext(Dispatchers.IO) {
                        runCatching { ReaderCoreHolder.engine().listCustomAssets(asset.kind) }.getOrDefault(emptyList())
                    }
                    if (asset.kind == "font") {
                        customFonts = updatedList
                        if (settings.customFontId == asset.assetId) {
                            updateGlobal { it.copy(customFontId = null) }
                        }
                    } else {
                        customTextures = updatedList
                        if (settings.backgroundTextureId == asset.assetId) {
                            updateGlobal { it.copy(backgroundTextureId = "none") }
                        }
                    }
                }
            },
        )
        SnackbarHost(
            hostState = snackbarHostState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(horizontal = 16.dp, vertical = 12.dp),
        )
    }
}

private fun resolveAssetDisplayName(context: Context, uri: Uri): String? {
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
        if (c.moveToFirst()) {
            val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0) return c.getString(idx)
        }
    }
    return uri.lastPathSegment
}
