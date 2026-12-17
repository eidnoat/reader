package com.eidnoat.reader.ui.settings

import android.widget.Toast
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuAnchorType
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.eidnoat.reader.R
import com.eidnoat.reader.core.ReaderCoreHolder
import com.eidnoat.reader.core.SecureCredentialStore
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import com.eidnoat.reader.ui.cloudsync.CloudSyncActions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.reader_ffi.TranslationConfigDto
import uniffi.reader_ffi.TranslationHeaderDto
import uniffi.reader_ffi.TranslationSecretsDto

@OptIn(ExperimentalLayoutApi::class, ExperimentalMaterial3Api::class)
@Composable
fun TranslationSettingsScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val pad = if (layoutClass.isTabletLike()) 24.dp else 16.dp
    val isZh = java.util.Locale.getDefault().language.startsWith("zh")

    var busy by remember { mutableStateOf(false) }
    var cloudSyncEnabled by remember { mutableStateOf(false) }
    var savedConfig by remember { mutableStateOf<TranslationConfigDto?>(null) }
    var savedSecrets by remember { mutableStateOf(SecureCredentialStore.TranslationSecretsData()) }

    var enabled by remember { mutableStateOf(false) }
    var preset by remember { mutableStateOf("openai") }
    var baseUrl by remember { mutableStateOf("") }
    var model by remember { mutableStateOf("") }
    var region by remember { mutableStateOf("") }
    var apiKey by remember { mutableStateOf("") }
    var headers by remember { mutableStateOf<List<SecureCredentialStore.TranslationHeaderData>>(emptyList()) }
    var defaultTargetLang by remember { mutableStateOf("zh-Hans") }
    var testedOkForDraft by remember { mutableStateOf(false) }
    var showTestPassedBanner by remember { mutableStateOf(false) }
    var testErrorText by remember { mutableStateOf<String?>(null) }

    var showHeaders by remember { mutableStateOf(false) }
    var showLangMenu by remember { mutableStateOf(false) }

    fun headerSig(list: List<SecureCredentialStore.TranslationHeaderData>): String =
        list.joinToString("|") { "${it.name.trim()}=${it.value.trim()}" }

    suspend fun reload() {
        val (cfg, sec, cloudOn) = withContext(Dispatchers.IO) {
            val engine = ReaderCoreHolder.engine()
            val c = engine.translationLoadConfig()
            val shouldLoadSecrets = c.enabled || (c.lastTestOk && c.baseUrl.isNotBlank())
            val s = if (shouldLoadSecrets) {
                SecureCredentialStore(ctx).loadTranslationSecrets()
            } else {
                SecureCredentialStore.TranslationSecretsData()
            }
            val cloud = CloudSyncActions.isCloudSyncEnabled(ctx)
            Triple(c, s, cloud)
        }
        savedConfig = cfg
        savedSecrets = sec
        cloudSyncEnabled = cloudOn
        enabled = cfg.enabled
        preset = if (cfg.preset == "azure") "azure" else "openai"
        baseUrl = cfg.baseUrl
        model = cfg.model
        region = cfg.region
        val hasEndpoint = cfg.baseUrl.isNotBlank()
        apiKey = if (hasEndpoint) sec.apiKey else ""
        headers = if (hasEndpoint) sec.extraHeaders else emptyList()
        defaultTargetLang = cfg.defaultTargetLang.ifBlank { "zh-Hans" }
        testedOkForDraft = cfg.lastTestOk
        showTestPassedBanner = false
        testErrorText = null
    }

    // Declared as a suspend local fun placed after `reload()` so it can call it, and
    // launched from the UI through `scope` at the call site.
    suspend fun selectDefaultTargetLang(code: String) {
        if (code == defaultTargetLang) return
        defaultTargetLang = code
        val cur = savedConfig
        if (cur == null || !cur.lastTestOk) return
        withContext(Dispatchers.IO) {
            ReaderCoreHolder.engine().translationSaveConfig(
                cur.copy(
                    defaultTargetLang = code,
                    updatedAt = System.currentTimeMillis(),
                ),
            )
        }
        reload()
    }

    LaunchedEffect(Unit) { reload() }

    val connectionChanged = savedConfig?.let { saved ->
        TranslationHelpers.connectionFieldsChanged(
            saved = saved,
            savedApiKey = savedSecrets.apiKey,
            savedHeadersSignature = headerSig(savedSecrets.extraHeaders),
            draftPreset = preset,
            draftBaseUrl = baseUrl,
            draftModel = model,
            draftRegion = region,
            draftApiKey = apiKey,
            draftHeadersSignature = headerSig(headers),
        )
    } ?: true

    val canEnableSwitch = savedConfig?.lastTestOk == true || testedOkForDraft

    fun mapErrorText(err: Throwable): String {
        val code = TranslationHelpers.mapErrorCode(err)
        return when (code) {
            "auth" -> ctx.getString(R.string.translation_err_auth)
            "quota" -> ctx.getString(R.string.translation_err_quota)
            "modelNotFound" -> ctx.getString(R.string.translation_err_model)
            "badResponse" -> ctx.getString(R.string.translation_err_bad_response)
            "timeout" -> ctx.getString(R.string.translation_err_timeout)
            "badPassphrase" -> ctx.getString(R.string.translation_err_bad_passphrase)
            "notConfigured" -> ctx.getString(R.string.translation_err_not_configured)
            else -> ctx.getString(R.string.translation_err_network)
        }
    }

    fun performSave() {
        scope.launch {
            busy = true
            testErrorText = null
            showTestPassedBanner = false
            try {
                val testCfg = TranslationConfigDto(
                    enabled = true,
                    preset = preset,
                    baseUrl = baseUrl.trim(),
                    model = if (preset == "azure") "" else model.trim(),
                    region = if (preset == "azure") region.trim() else "",
                    defaultTargetLang = defaultTargetLang,
                    lastTestOk = false,
                    syncState = "localOnly",
                    updatedAt = 0L,
                    clearedAt = 0L,
                )
                val secData = SecureCredentialStore.TranslationSecretsData(
                    apiKey = apiKey,
                    extraHeaders = headers.filter { it.name.isNotBlank() },
                )
                val secDto = TranslationSecretsDto(
                    apiKey = secData.apiKey,
                    extraHeaders = secData.extraHeaders.map { TranslationHeaderDto(it.name, it.value) },
                )
                withContext(Dispatchers.IO) {
                    ReaderCoreHolder.engine().translationTest(testCfg, secDto)
                    val now = System.currentTimeMillis()
                    val dto = testCfg.copy(
                        enabled = true,
                        lastTestOk = true,
                        syncState = if (cloudSyncEnabled) "synced" else "localOnly",
                        updatedAt = now,
                    )
                    SecureCredentialStore(ctx).saveTranslationSecrets(secData)
                    ReaderCoreHolder.engine().translationSaveConfig(dto)
                    if (cloudSyncEnabled) {
                        val wd = CloudSyncActions.loadConfig(ctx)
                        runCatching {
                            ReaderCoreHolder.engine().translationSyncConfig(wd, secDto, null, null)
                        }
                    }
                }
                Toast.makeText(ctx, ctx.getString(R.string.translation_saved_toast), Toast.LENGTH_SHORT).show()
                reload()
            } catch (t: Throwable) {
                testedOkForDraft = false
                testErrorText = mapErrorText(t)
                Toast.makeText(ctx, testErrorText ?: mapErrorText(t), Toast.LENGTH_SHORT).show()
            } finally {
                busy = false
            }
        }
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = pad, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(stringResource(R.string.translation_enable_switch), style = MaterialTheme.typography.titleSmall)
                    Switch(
                        checked = enabled,
                        enabled = !busy,
                        onCheckedChange = { next ->
                            enabled = next
                            if (!next) {
                                val cur = savedConfig
                                if (cur != null && cur.enabled) {
                                    scope.launch {
                                        withContext(Dispatchers.IO) {
                                            val updated = cur.copy(
                                                enabled = false,
                                                updatedAt = System.currentTimeMillis(),
                                            )
                                            ReaderCoreHolder.engine().translationSaveConfig(updated)
                                            if (cloudSyncEnabled) {
                                                val wd = CloudSyncActions.loadConfig(ctx)
                                                val secDto = TranslationSecretsDto(
                                                    apiKey = savedSecrets.apiKey,
                                                    extraHeaders = savedSecrets.extraHeaders.map {
                                                        TranslationHeaderDto(it.name, it.value)
                                                    },
                                                )
                                                runCatching {
                                                    ReaderCoreHolder.engine().translationSyncConfig(wd, secDto, null, null)
                                                }
                                            }
                                        }
                                        reload()
                                    }
                                }
                            }
                        },
                    )
                }

                val activeProviderName = savedConfig?.let { sc ->
                    if (sc.preset == "azure") {
                        val reg = sc.region.trim()
                        val baseName = stringResource(R.string.translation_preset_azure)
                        if (reg.isNotEmpty()) "$baseName ($reg)" else baseName
                    } else {
                        val mod = sc.model.trim()
                        val baseName = stringResource(R.string.translation_preset_openai)
                        if (mod.isNotEmpty()) "$baseName · $mod" else baseName
                    }
                }
                val (statusDotColor, statusLabel) = when {
                    savedConfig?.let { TranslationHelpers.isTranslationAvailable(it, savedSecrets.apiKey) } == true ->
                        Color(0xFF2E7D32) to stringResource(R.string.translation_active_service_fmt, activeProviderName.orEmpty())
                    savedConfig?.lastTestOk == true ->
                        MaterialTheme.colorScheme.onSurfaceVariant to stringResource(R.string.translation_paused_service_fmt, activeProviderName.orEmpty())
                    else ->
                        MaterialTheme.colorScheme.onSurfaceVariant to stringResource(R.string.translation_unconfigured_status)
                }
                Text(
                    text = "● $statusLabel",
                    style = MaterialTheme.typography.bodySmall,
                    color = statusDotColor,
                    fontWeight = FontWeight.Medium,
                )

                val formEnabled = enabled
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .alpha(if (formEnabled) 1f else 0.45f),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        stringResource(R.string.translation_preset_title),
                        style = MaterialTheme.typography.titleSmall,
                    )
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(
                            "openai" to stringResource(R.string.translation_preset_openai),
                            "azure" to stringResource(R.string.translation_preset_azure),
                        ).forEach { (id, label) ->
                            FilterChip(
                                selected = preset == id,
                                enabled = formEnabled,
                                onClick = {
                                    if (preset != id) {
                                        preset = id
                                        if (id == "azure") {
                                            if (baseUrl.isBlank() || baseUrl.trim() == TranslationHelpers.OPENAI_DEFAULT_BASE_URL) {
                                                baseUrl = TranslationHelpers.AZURE_DEFAULT_BASE_URL
                                            }
                                            if (region.isBlank()) {
                                                region = "eastasia"
                                            }
                                        } else if (id == "openai" && baseUrl.trim() == TranslationHelpers.AZURE_DEFAULT_BASE_URL) {
                                            baseUrl = ""
                                        }
                                        apiKey = if (savedConfig?.preset == id && savedConfig?.baseUrl?.isNotBlank() == true) {
                                            savedSecrets.apiKey
                                        } else {
                                            ""
                                        }
                                        testedOkForDraft = false
                                        showTestPassedBanner = false
                                        testErrorText = null
                                    }
                                },
                                label = { Text(label) },
                            )
                        }
                    }

                    OutlinedTextField(
                        value = baseUrl,
                        onValueChange = {
                            baseUrl = it
                            testedOkForDraft = false
                            showTestPassedBanner = false
                            testErrorText = null
                        },
                        enabled = formEnabled,
                        label = { Text(stringResource(R.string.translation_base_url_label)) },
                        placeholder = {
                            Text(
                                if (preset == "azure") TranslationHelpers.AZURE_DEFAULT_BASE_URL
                                else TranslationHelpers.OPENAI_DEFAULT_BASE_URL,
                            )
                        },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (preset == "azure") {
                        OutlinedTextField(
                            value = region,
                            onValueChange = {
                                region = it
                                testedOkForDraft = false
                                showTestPassedBanner = false
                                testErrorText = null
                            },
                            enabled = formEnabled,
                            label = { Text(stringResource(R.string.translation_region_label)) },
                            placeholder = { Text("eastasia") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        OutlinedTextField(
                            value = model,
                            onValueChange = {
                                model = it
                                testedOkForDraft = false
                                showTestPassedBanner = false
                                testErrorText = null
                            },
                            enabled = formEnabled,
                            label = { Text(stringResource(R.string.translation_model_label)) },
                            placeholder = { Text(TranslationHelpers.OPENAI_DEFAULT_MODEL) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    OutlinedTextField(
                        value = apiKey,
                        onValueChange = {
                            apiKey = it
                            testedOkForDraft = false
                            showTestPassedBanner = false
                            testErrorText = null
                        },
                        enabled = formEnabled,
                        label = {
                            Text(
                                stringResource(
                                    if (preset == "azure") R.string.translation_azure_key_label
                                    else R.string.translation_api_key_optional_label,
                                ),
                            )
                        },
                        visualTransformation = PasswordVisualTransformation(),
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )

                    // Placed above Optional Request Headers so the target language sits directly
                    // with the primary endpoint fields.
                    ExposedDropdownMenuBox(
                        expanded = showLangMenu,
                        onExpandedChange = { if (formEnabled) showLangMenu = it },
                    ) {
                        OutlinedTextField(
                            value = TranslationHelpers.targetLangDisplayName(defaultTargetLang, isZh),
                            onValueChange = {},
                            readOnly = true,
                            enabled = formEnabled,
                            label = { Text(stringResource(R.string.translation_default_lang_title)) },
                            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = showLangMenu) },
                            singleLine = true,
                            modifier = Modifier
                                .fillMaxWidth()
                                .menuAnchor(MenuAnchorType.PrimaryNotEditable),
                        )
                        ExposedDropdownMenu(
                            expanded = showLangMenu,
                            onDismissRequest = { showLangMenu = false },
                        ) {
                            TranslationHelpers.COMMON_TARGET_LANGS.forEach { code ->
                                DropdownMenuItem(
                                    text = { Text(TranslationHelpers.targetLangDisplayName(code, isZh)) },
                                    onClick = {
                                        showLangMenu = false
                                        scope.launch { selectDefaultTargetLang(code) }
                                    },
                                )
                            }
                        }
                    }

                    val headerChevronRotation by animateFloatAsState(
                        targetValue = if (showHeaders) 180f else 0f,
                        label = "translationHeadersChevron",
                    )
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(12.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.42f),
                        border = BorderStroke(
                            0.75.dp,
                            MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.55f),
                        ),
                    ) {
                        Column(modifier = Modifier.fillMaxWidth()) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clickable(enabled = formEnabled) { showHeaders = !showHeaders }
                                    .padding(horizontal = 12.dp, vertical = 10.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    text = stringResource(R.string.translation_headers_title),
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.Medium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                                Icon(
                                    imageVector = Icons.Outlined.ExpandMore,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.rotate(headerChevronRotation),
                                )
                            }

                            AnimatedVisibility(
                                visible = showHeaders,
                                enter = expandVertically() + fadeIn(),
                                exit = shrinkVertically() + fadeOut(),
                            ) {
                                Column(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                                    verticalArrangement = Arrangement.spacedBy(8.dp),
                                ) {
                                    headers.forEachIndexed { idx, h ->
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                        ) {
                                            OutlinedTextField(
                                                value = h.name,
                                                onValueChange = { v ->
                                                    headers = headers.toMutableList().also { it[idx] = h.copy(name = v) }
                                                    testedOkForDraft = false
                                                    showTestPassedBanner = false
                                                },
                                                enabled = formEnabled,
                                                label = { Text(stringResource(R.string.translation_header_name)) },
                                                singleLine = true,
                                                modifier = Modifier.weight(1f),
                                            )
                                            OutlinedTextField(
                                                value = h.value,
                                                onValueChange = { v ->
                                                    headers = headers.toMutableList().also { it[idx] = h.copy(value = v) }
                                                    testedOkForDraft = false
                                                    showTestPassedBanner = false
                                                },
                                                enabled = formEnabled,
                                                label = { Text(stringResource(R.string.translation_header_value)) },
                                                singleLine = true,
                                                modifier = Modifier.weight(1f),
                                            )
                                            IconButton(
                                                enabled = formEnabled,
                                                onClick = {
                                                    headers = headers.toMutableList().also { it.removeAt(idx) }
                                                    testedOkForDraft = false
                                                    showTestPassedBanner = false
                                                },
                                            ) {
                                                Icon(Icons.Outlined.Delete, contentDescription = null)
                                            }
                                        }
                                    }
                                    OutlinedButton(
                                        enabled = formEnabled,
                                        onClick = {
                                            headers = headers + SecureCredentialStore.TranslationHeaderData("", "")
                                        },
                                    ) {
                                        Icon(Icons.Outlined.Add, contentDescription = null)
                                        Spacer(Modifier.width(4.dp))
                                        Text(stringResource(R.string.translation_header_add))
                                    }
                                }
                            }
                        }
                    }

                    if (testErrorText != null) {
                        Text(
                            text = testErrorText!!,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    } else if (showTestPassedBanner) {
                        Text(
                            text = stringResource(R.string.translation_test_passed),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }

                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        val saveAllowed = !busy && formEnabled && TranslationHelpers.canSaveDraft(
                            draftPreset = preset,
                            draftBaseUrl = baseUrl,
                            draftModel = model,
                            draftApiKey = apiKey,
                            testedOkForCurrentDraft = true,
                        )
                        Button(
                            enabled = saveAllowed,
                            onClick = { performSave() },
                        ) {
                            Text(stringResource(R.string.action_save))
                        }
                        if (busy) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(18.dp),
                                strokeWidth = 2.dp,
                            )
                        }
                    }
                }
            }
        }
    }
}
