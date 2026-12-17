package com.eidnoat.reader.ui.webdav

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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.R
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike

@Composable
fun WebDavScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    onLibraryChanged: () -> Unit,
    vm: WebDavViewModel = viewModel(),
) {
    val st by vm.state.collectAsState()
    val pad = if (layoutClass.isTabletLike()) 24.dp else 16.dp
    val context = LocalContext.current
    var showS3Advanced by remember { mutableStateOf(false) }
    var showDisableConfirm by remember { mutableStateOf(false) }

    // Wait for the stored configuration before showing the form; otherwise the
    // default empty config flashes and a quick edit can be overwritten by load.
    if (!st.loaded) {
        Column(modifier = modifier.fillMaxSize()) {}
        return
    }
    val cfg = st.config

    // The ViewModel survives leaving this sub-page, so drop unsaved edits when it
    // is shown again; otherwise a draft returns looking like saved settings.
    LaunchedEffect(Unit) {
        vm.reloadFromPersisted()
    }

    LaunchedEffect(st.toastEvent) {
        val event = st.toastEvent ?: return@LaunchedEffect
        Toast.makeText(context, event.second, Toast.LENGTH_SHORT).show()
        vm.consumeToast()
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .imePadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = pad, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Enable Cloud Sync card with backend selector + disabled fields & buttons when switched off
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SwitchRow(stringResource(R.string.sync_enable_cloud), cfg.enabled) { v ->
                    // Turning sync off is destructive and always asks first; the
                    // switch stays on until the user confirms.
                    if (!v) showDisableConfirm = true else vm.setCloudSyncEnabled(true)
                }
                val persisted = st.persistedConfig
                val activeCfg = persisted ?: cfg
                val backendName = stringResource(
                    if (activeCfg.backend == "s3") R.string.sync_provider_s3 else R.string.sync_provider_webdav,
                )
                val endpointHint = if (activeCfg.backend == "s3") {
                    listOf(activeCfg.s3Endpoint.trim(), activeCfg.s3Bucket.trim()).filter { it.isNotEmpty() }.joinToString(" / ")
                } else {
                    activeCfg.serverUrl.trim()
                }
                // One predicate for Save, the status line and cleanup: S3 needs
                // endpoint + access key + secret; WebDAV needs a server URL.
                val configComplete = WebDavActions.isSyncConfigured(cfg)
                val backendDetail = if (endpointHint.isNotEmpty()) "$backendName · $endpointHint" else backendName
                val isPersistedEnabled = persisted != null && persisted.enabled &&
                    WebDavActions.isSyncConfigured(persisted)
                // Only two states: active (saved, complete configuration) or off.
                val statusText = if (isPersistedEnabled) {
                    "● " + stringResource(R.string.sync_active_backend_fmt, backendDetail)
                } else {
                    "● " + stringResource(R.string.sync_status_off)
                }
                Text(
                    text = statusText,
                    style = MaterialTheme.typography.bodySmall,
                    color = if (isPersistedEnabled) Color(0xFF2E7D32) else MaterialTheme.colorScheme.onSurfaceVariant,
                    fontWeight = FontWeight.Medium,
                )
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .alpha(if (cfg.enabled) 1f else 0.45f),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        stringResource(R.string.sync_backend_title),
                        style = MaterialTheme.typography.titleSmall,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(
                            "webdav" to R.string.sync_provider_webdav,
                            "s3" to R.string.sync_provider_s3,
                        ).forEach { (key, labelRes) ->
                            val selected = (cfg.backend == "s3") == (key == "s3")
                            FilterChip(
                                selected = selected,
                                enabled = cfg.enabled,
                                onClick = { vm.updateConfig { it.copy(backend = key) } },
                                label = {
                                    Text(
                                        text = stringResource(labelRes),
                                        fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                                    )
                                },
                            )
                        }
                    }

                    if (cfg.backend == "s3") {
                        OutlinedTextField(
                            value = cfg.s3Endpoint,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3Endpoint = v) } },
                            enabled = cfg.enabled,
                            label = { Text(fieldLabel(stringResource(R.string.sync_s3_endpoint_label), required = true)) },
                            placeholder = { Text("https://<account>.r2.cloudflarestorage.com") },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3Bucket,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3Bucket = v) } },
                            enabled = cfg.enabled,
                            // The label stays the field's name; the placeholder
                            // carries the default. Swapping the label for the value
                            // made label and field read the same once filled.
                            label = { Text(stringResource(R.string.sync_s3_bucket_label)) },
                            placeholder = { Text("reader") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3AccessKey,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3AccessKey = v) } },
                            enabled = cfg.enabled,
                            label = { Text(fieldLabel(stringResource(R.string.sync_s3_access_key_label), required = true)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3SecretKey,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3SecretKey = v) } },
                            enabled = cfg.enabled,
                            label = { Text(fieldLabel(stringResource(R.string.sync_s3_secret_key_label), required = true)) },
                            singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                            modifier = Modifier.fillMaxWidth(),
                        )

                        val chevronRotation by animateFloatAsState(
                            targetValue = if (showS3Advanced) 180f else 0f,
                            label = "s3AdvancedChevron",
                        )
                        androidx.compose.material3.Surface(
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
                                        .clickable { showS3Advanced = !showS3Advanced }
                                        .padding(horizontal = 12.dp, vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                ) {
                                    Text(
                                        text = stringResource(R.string.sync_s3_advanced_title),
                                        style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.Medium,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                    Icon(
                                        imageVector = Icons.Outlined.ExpandMore,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.rotate(chevronRotation),
                                    )
                                }

                                AnimatedVisibility(
                                    visible = showS3Advanced,
                                    enter = expandVertically() + fadeIn(),
                                    exit = shrinkVertically() + fadeOut(),
                                ) {
                                    Column(
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                                        verticalArrangement = Arrangement.spacedBy(10.dp),
                                    ) {
                                        OutlinedTextField(
                                            value = cfg.s3Region,
                                            onValueChange = { v -> vm.updateConfig { it.copy(s3Region = v) } },
                                            enabled = cfg.enabled,
                                            label = { Text(stringResource(R.string.sync_s3_region_label)) },
                                            placeholder = { Text("auto") },
                                            singleLine = true,
                                            modifier = Modifier.fillMaxWidth(),
                                        )
                                        OutlinedTextField(
                                            value = cfg.rootPath,
                                            onValueChange = { v -> vm.updateConfig { it.copy(rootPath = v) } },
                                            enabled = cfg.enabled,
                                            label = { Text(stringResource(R.string.sync_root_path_label)) },
                                            placeholder = { Text("/") },
                                            singleLine = true,
                                            modifier = Modifier.fillMaxWidth(),
                                        )
                                        SwitchRow(stringResource(R.string.sync_s3_path_style_label), cfg.s3PathStyle) { v ->
                                            if (cfg.enabled) {
                                                vm.updateConfig { it.copy(s3PathStyle = v) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        OutlinedTextField(
                            value = cfg.serverUrl,
                            onValueChange = { v -> vm.updateConfig { it.copy(serverUrl = v) } },
                            enabled = cfg.enabled,
                            label = { Text(fieldLabel(stringResource(R.string.sync_server_url_label), required = true)) },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.username,
                            onValueChange = { v -> vm.updateConfig { it.copy(username = v) } },
                            enabled = cfg.enabled,
                            label = { Text(stringResource(R.string.sync_username_label)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.password,
                            onValueChange = { v -> vm.updateConfig { it.copy(password = v) } },
                            enabled = cfg.enabled,
                            label = { Text(stringResource(R.string.sync_password_label)) },
                            singleLine = true,
                            visualTransformation = PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.rootPath,
                            onValueChange = { v -> vm.updateConfig { it.copy(rootPath = v) } },
                            enabled = cfg.enabled,
                            label = { Text(stringResource(R.string.sync_root_path_label)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 4.dp),
                    ) {
                        Button(
                            onClick = { vm.save(onSynced = onLibraryChanged) },
                            enabled = cfg.enabled && configComplete && !st.busy,
                        ) {
                            Text(stringResource(R.string.action_save))
                        }
                        if (st.busy) {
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

    if (showDisableConfirm) {
        AlertDialog(
            onDismissRequest = { showDisableConfirm = false },
            title = { Text(stringResource(R.string.sync_disable_confirm_title)) },
            text = { Text(stringResource(R.string.sync_disable_confirm_body)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        showDisableConfirm = false
                        vm.disableCloudSync()
                    },
                ) {
                    Text(
                        stringResource(R.string.sync_disable_confirm_action),
                        color = MaterialTheme.colorScheme.error,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { showDisableConfirm = false }) {
                    Text(stringResource(R.string.action_cancel))
                }
            },
        )
    }
}

/**
 * A field label with the optional required marker.
 *
 * Save stays disabled until these are filled, so the marker explains why.
 */
@Composable
private fun fieldLabel(text: String, required: Boolean): String =
    if (required) "$text *" else text

@Composable
private fun SwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(label, style = MaterialTheme.typography.bodyLarge)
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

