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
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ExpandMore
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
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
import uniffi.reader_ffi.WebDavConfigDto

private val CONFLICT_POLICY_RES = listOf(
    "silent" to R.string.conflict_silent,
    "prompt" to R.string.conflict_prompt,
    "send" to R.string.conflict_send,
    "receive" to R.string.conflict_receive,
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun WebDavScreen(
    modifier: Modifier = Modifier,
    layoutClass: DeviceLayoutClass,
    onLibraryChanged: () -> Unit,
    vm: WebDavViewModel = viewModel(),
) {
    val st by vm.state.collectAsState()
    val cfg = st.config
    val pad = if (layoutClass.isTabletLike()) 24.dp else 16.dp
    val context = LocalContext.current
    var showS3Advanced by remember { mutableStateOf(false) }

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
        if (st.busy) LinearProgressIndicator(modifier = Modifier.fillMaxWidth())

        // Sync items & conflict resolution first
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp)) {
                Text(
                    stringResource(R.string.sync_content_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                SwitchRow(stringResource(R.string.sync_item_progress), cfg.syncProgress) { v ->
                    vm.updateAndPersistConfig { it.copy(syncProgress = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_bookmarks), cfg.syncBookmarks) { v ->
                    vm.updateAndPersistConfig { it.copy(syncBookmarks = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_notes), cfg.syncNotes) { v ->
                    vm.updateAndPersistConfig { it.copy(syncNotes = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_shelf), cfg.syncShelf) { v ->
                    vm.updateAndPersistConfig { it.copy(syncShelf = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_books), cfg.syncBooks) { v ->
                    vm.updateAndPersistConfig { it.copy(syncBooks = v) }
                }
                Text(
                    stringResource(R.string.sync_conflict_policy_title),
                    style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.padding(top = 8.dp),
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CONFLICT_POLICY_RES.forEach { (key, labelRes) ->
                        FilterChip(
                            selected = cfg.conflictPolicy == key,
                            onClick = { vm.updateAndPersistConfig { it.copy(conflictPolicy = key) } },
                            label = {
                                Text(
                                    text = stringResource(labelRes),
                                    fontWeight = if (cfg.conflictPolicy == key) FontWeight.Bold else FontWeight.Normal,
                                )
                            },
                        )
                    }
                }
            }
        }

        // Enable Cloud Sync card with backend selector + disabled fields & buttons when switched off
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SwitchRow(stringResource(R.string.sync_enable_cloud), cfg.enabled) { v ->
                    vm.updateAndPersistConfig { it.copy(enabled = v) }
                }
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
                                onClick = { vm.updateAndPersistConfig { it.copy(backend = key) } },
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
                            label = { Text(stringResource(R.string.sync_s3_endpoint_label)) },
                            placeholder = { Text("https://<account>.r2.cloudflarestorage.com") },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3Bucket,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3Bucket = v) } },
                            enabled = cfg.enabled,
                            label = {
                                Text(
                                    if (cfg.s3Bucket.isBlank()) {
                                        "${stringResource(R.string.sync_s3_bucket_label)} (reader)"
                                    } else {
                                        stringResource(R.string.sync_s3_bucket_label)
                                    },
                                )
                            },
                            placeholder = { Text("reader") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3AccessKey,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3AccessKey = v) } },
                            enabled = cfg.enabled,
                            label = { Text(stringResource(R.string.sync_s3_access_key_label)) },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = cfg.s3SecretKey,
                            onValueChange = { v -> vm.updateConfig { it.copy(s3SecretKey = v) } },
                            enabled = cfg.enabled,
                            label = { Text(stringResource(R.string.sync_s3_secret_key_label)) },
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
                                            placeholder = { Text("/Reader") },
                                            singleLine = true,
                                            modifier = Modifier.fillMaxWidth(),
                                        )
                                        SwitchRow(stringResource(R.string.sync_s3_path_style_label), cfg.s3PathStyle) { v ->
                                            if (cfg.enabled) {
                                                vm.updateAndPersistConfig { it.copy(s3PathStyle = v) }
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
                            label = { Text(stringResource(R.string.sync_server_url_label)) },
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
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(top = 4.dp),
                    ) {
                        OutlinedButton(onClick = vm::save, enabled = cfg.enabled && !st.busy) {
                            Text(stringResource(R.string.action_save))
                        }
                        OutlinedButton(onClick = vm::testConnection, enabled = cfg.enabled && !st.busy) {
                            Text(stringResource(R.string.sync_test_btn))
                        }
                        Button(
                            onClick = { vm.syncNow(onSynced = onLibraryChanged) },
                            enabled = cfg.enabled && !st.busy,
                        ) {
                            Text(stringResource(R.string.sync_now_btn))
                        }
                    }
                }
            }
        }
    }

    st.conflicts.firstOrNull()?.let { c ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(stringResource(R.string.sync_conflict_dialog_title)) },
            text = {
                Text(
                    stringResource(
                        R.string.sync_conflict_dialog_body_fmt,
                        c.title,
                        percent(c.local.fraction),
                        percent(c.remote.fraction),
                    ),
                )
            },
            confirmButton = {
                TextButton(onClick = { vm.resolveConflict(c, true, onResolved = onLibraryChanged) }) {
                    Text(stringResource(R.string.sync_use_cloud))
                }
            },
            dismissButton = {
                TextButton(onClick = { vm.resolveConflict(c, false) }) {
                    Text(stringResource(R.string.sync_keep_local))
                }
            },
        )
    }
}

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

private fun percent(f: Double): String = "${(f * 100).toInt()}%"

@Suppress("unused")
private fun WebDavConfigDto.isConfigured() = serverUrl.isNotBlank()
