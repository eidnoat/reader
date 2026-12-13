package com.eidnoat.reader.ui.settings

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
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
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import com.eidnoat.reader.R
import com.eidnoat.reader.core.AppLanguage
import com.eidnoat.reader.core.AppLocaleManager
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.library.formatFileSize
import com.eidnoat.reader.ui.library.sanitizeAssetImportName
import com.eidnoat.reader.ui.reader.ViewSettingsEditor
import com.eidnoat.reader.ui.reader.BUILTIN_THEME_PRESETS
import com.eidnoat.reader.ui.reader.ViewSettingsState
import com.eidnoat.reader.ui.reader.resolveReaderPalette
import com.eidnoat.reader.ui.reader.themePresetLabel
import com.eidnoat.reader.ui.webdav.WebDavActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TranslationCacheStatsDto
import uniffi.reader_ffi.TranslationConfigDto
import uniffi.reader_ffi.TtsCacheStatsDto
import uniffi.reader_ffi.WebDavConfigDto
import kotlin.math.roundToInt

private data class SettingsMainSnapshot(
    val ttsStats: TtsCacheStatsDto? = null,
    val translationStats: TranslationCacheStatsDto? = null,
    val translationConfig: TranslationConfigDto? = null,
    val translationApiKey: String = "",
    val webdav: WebDavConfigDto? = null,
    val defaultSettings: ViewSettingsState? = null,
)

private data class DefaultLayoutSnapshot(
    val settings: ViewSettingsState,
)

private object SettingsScreenCache {
    @Volatile
    var main: SettingsMainSnapshot? = null

    @Volatile
    var defaultLayoutPhone: DefaultLayoutSnapshot? = null

    @Volatile
    var defaultLayoutTablet: DefaultLayoutSnapshot? = null
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    onOpenCloudSync: () -> Unit,
    onOpenDefaultReadingLayout: () -> Unit,
    onOpenTranslation: () -> Unit,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val isTablet = layoutClass.isTabletLike()
    val pad = if (isTablet) 24.dp else 16.dp

    var snapshot by remember { mutableStateOf(SettingsScreenCache.main ?: SettingsMainSnapshot()) }
    var statusMessage by remember { mutableStateOf<String?>(null) }

    val ttsStats = snapshot.ttsStats
    val translationStats = snapshot.translationStats
    val translationConfig = snapshot.translationConfig
    val webdav = snapshot.webdav
    val defaultSettings = snapshot.defaultSettings

    suspend fun reload() {
        val fresh = withContext(Dispatchers.IO) {
            val engine = ReaderCoreHolder.engine()
            val sec = SecureCredentialStore(ctx).loadTranslationSecrets()
            SettingsMainSnapshot(
                ttsStats = runCatching { engine.getTtsCacheStats() }.getOrNull(),
                translationStats = runCatching { engine.getTranslationCacheStats() }.getOrNull(),
                translationConfig = runCatching { engine.translationLoadConfig() }.getOrNull(),
                translationApiKey = sec.apiKey,
                webdav = runCatching { WebDavActions.loadConfig(ctx) }.getOrNull(),
                defaultSettings = runCatching {
                    ViewSettingsState.fromJson(engine.getViewSettingsJson(isTablet, null))
                }.getOrNull(),
            )
        }
        SettingsScreenCache.main = fresh
        snapshot = fresh
    }

    LaunchedEffect(isTablet) { reload() }

    LaunchedEffect(statusMessage) {
        val msg = statusMessage ?: return@LaunchedEffect
        kotlinx.coroutines.delay(3500L)
        if (statusMessage == msg) {
            statusMessage = null
        }
    }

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

        val selectedLang by AppLocaleManager.languageFlow.collectAsState()
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    stringResource(R.string.settings_language_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(
                        AppLanguage.SYSTEM to R.string.settings_language_system,
                        AppLanguage.ZH to R.string.settings_language_zh,
                        AppLanguage.EN to R.string.settings_language_en,
                    ).forEach { (lang, labelRes) ->
                        FilterChip(
                            selected = selectedLang == lang,
                            onClick = {
                                if (selectedLang != lang) {
                                    AppLocaleManager.setLanguage(ctx, lang)
                                }
                            },
                            label = { Text(stringResource(labelRes)) },
                        )
                    }
                }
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
                val flowLabel = stringResource(R.string.settings_flow_paginated)
                val resolved = resolveReaderPalette(ds, isSystemDark = androidx.compose.foundation.isSystemInDarkTheme())
                val themeLabel = if (BUILTIN_THEME_PRESETS.any { it.id == resolved.id }) {
                    themePresetLabel(resolved.id)
                } else {
                    resolved.name
                }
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
                val isS3 = wd?.backend == "s3"
                val providerName = stringResource(if (isS3) R.string.sync_provider_s3 else R.string.sync_provider_webdav)
                val hasTarget = wd != null && if (isS3) {
                    wd.s3Endpoint.isNotBlank()
                } else {
                    wd.serverUrl.isNotBlank()
                }
                Text(
                    text = when {
                        wd != null && wd.enabled && hasTarget ->
                            stringResource(
                                R.string.settings_cloud_sync_enabled_fmt,
                                providerName,
                                com.eidnoat.reader.ui.webdav.WebDavActions.syncTargetLabel(wd),
                                wd.rootPath,
                            )
                        wd != null && hasTarget ->
                            stringResource(
                                R.string.settings_cloud_sync_saved_fmt,
                                providerName,
                                com.eidnoat.reader.ui.webdav.WebDavActions.syncTargetLabel(wd),
                            )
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
                    stringResource(R.string.settings_translation_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                val tr = translationConfig
                val isZh = java.util.Locale.getDefault().language.startsWith("zh")
                val summary = when {
                    tr == null || (tr.baseUrl.isBlank() && tr.syncState != "needsPassphraseUnlock") ->
                        stringResource(R.string.settings_translation_unconfigured)
                    tr.syncState == "needsPassphraseUnlock" ->
                        stringResource(R.string.settings_translation_needs_unlock)
                    tr.enabled && tr.lastTestOk && tr.syncState == "needsPassphraseSetup" ->
                        stringResource(R.string.settings_translation_needs_passphrase)
                    tr.enabled && TranslationHelpers.isTranslationAvailable(tr, snapshot.translationApiKey) ->
                        stringResource(
                            R.string.settings_translation_enabled_fmt,
                            tr.model,
                            TranslationHelpers.targetLangDisplayName(tr.defaultTargetLang, isZh),
                        )
                    else -> stringResource(R.string.settings_translation_saved_disabled)
                }
                Text(
                    text = summary,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Button(onClick = onOpenTranslation) {
                    Text(stringResource(R.string.settings_translation_btn))
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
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

                HorizontalDivider(
                    modifier = Modifier.padding(vertical = 4.dp),
                    color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.6f),
                )

                Text(
                    stringResource(R.string.settings_translation_cache_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                val tStats = translationStats
                Text(
                    text = if (tStats != null) {
                        stringResource(
                            R.string.settings_translation_cache_stats_fmt,
                            formatFileSize(tStats.totalBytes.toLong()),
                            tStats.entryCount.toInt(),
                        )
                    } else {
                        stringResource(R.string.settings_translation_cache_loading)
                    },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedButton(
                    enabled = (tStats?.entryCount ?: 0u) > 0u,
                    onClick = {
                        scope.launch {
                            val removed = withContext(Dispatchers.IO) {
                                runCatching { ReaderCoreHolder.engine().clearTranslationCache() }.getOrDefault(0u)
                            }
                            statusMessage = ctx.getString(R.string.settings_translation_cache_cleared_fmt, removed.toInt())
                            reload()
                        }
                    },
                ) {
                    Text(stringResource(R.string.settings_translation_cache_clear))
                }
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

    val cachedLayout = remember(isTablet) {
        if (isTablet) SettingsScreenCache.defaultLayoutTablet else SettingsScreenCache.defaultLayoutPhone
    }
    var settings by remember(isTablet) {
        mutableStateOf(
            cachedLayout?.settings
                ?: if (isTablet) ViewSettingsState.defaultForTablet() else ViewSettingsState(),
        )
    }

    LaunchedEffect(isTablet) {
        val loaded = withContext(Dispatchers.IO) {
            val engine = ReaderCoreHolder.engine()
            val parsedSettings = runCatching { engine.getViewSettingsJson(isTablet, null) }.getOrNull()?.let { raw ->
                ViewSettingsState.fromJson(raw)
            } ?: if (isTablet) ViewSettingsState.defaultForTablet() else ViewSettingsState()
            DefaultLayoutSnapshot(settings = parsedSettings)
        }
        if (isTablet) {
            SettingsScreenCache.defaultLayoutTablet = loaded
        } else {
            SettingsScreenCache.defaultLayoutPhone = loaded
        }
        settings = loaded.settings
    }

    fun updateGlobal(transform: (ViewSettingsState) -> ViewSettingsState) {
        val updated = transform(settings)
        settings = updated
        val snap = DefaultLayoutSnapshot(updated)
        if (isTablet) {
            SettingsScreenCache.defaultLayoutTablet = snap
        } else {
            SettingsScreenCache.defaultLayoutPhone = snap
        }
        SettingsScreenCache.main = SettingsScreenCache.main?.copy(defaultSettings = updated)
        scope.launch(Dispatchers.IO) {
            runCatching {
                ReaderCoreHolder.engine().saveViewSettingsJson(globalScope, updated.toJson())
            }
        }
    }

    Box(modifier = modifier.fillMaxSize()) {
        ViewSettingsEditor(
            settings = settings,
            isGlobalDefaultMode = true,
            isTablet = isTablet,
            modifier = Modifier.fillMaxSize(),
            onUpdateSettings = ::updateGlobal,
        )
        SnackbarHost(
            hostState = snackbarHostState,
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(horizontal = 16.dp, vertical = 12.dp),
        )
    }
}
