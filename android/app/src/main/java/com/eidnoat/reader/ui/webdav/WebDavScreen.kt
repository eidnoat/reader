package com.eidnoat.reader.ui.webdav

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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

    Column(
        modifier = modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = pad, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (st.busy) LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
        st.message?.let {
            Card(modifier = Modifier.fillMaxWidth().clickable { vm.dismissMessage() }) {
                Text(it, modifier = Modifier.padding(12.dp), style = MaterialTheme.typography.bodyMedium)
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    stringResource(R.string.sync_provider_label),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(
                        selected = true,
                        onClick = {},
                        label = { Text(stringResource(R.string.sync_provider_webdav)) },
                    )
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SwitchRow(stringResource(R.string.sync_enable_webdav), cfg.enabled) { v ->
                    vm.updateConfig { it.copy(enabled = v) }
                }
                OutlinedTextField(
                    value = cfg.serverUrl,
                    onValueChange = { v -> vm.updateConfig { it.copy(serverUrl = v) } },
                    label = { Text(stringResource(R.string.sync_server_url_label)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.username,
                    onValueChange = { v -> vm.updateConfig { it.copy(username = v) } },
                    label = { Text(stringResource(R.string.sync_username_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.password,
                    onValueChange = { v -> vm.updateConfig { it.copy(password = v) } },
                    label = { Text(stringResource(R.string.sync_password_label)) },
                    singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.rootPath,
                    onValueChange = { v -> vm.updateConfig { it.copy(rootPath = v) } },
                    label = { Text(stringResource(R.string.sync_root_path_label)) },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp)) {
                Text(
                    stringResource(R.string.sync_content_title),
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                )
                SwitchRow(stringResource(R.string.sync_item_progress), cfg.syncProgress) { v ->
                    vm.updateConfig { it.copy(syncProgress = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_notes), cfg.syncNotes) { v ->
                    vm.updateConfig { it.copy(syncNotes = v) }
                }
                SwitchRow(stringResource(R.string.sync_item_books), cfg.syncBooks) { v ->
                    vm.updateConfig { it.copy(syncBooks = v) }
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
                            onClick = { vm.updateConfig { it.copy(conflictPolicy = key) } },
                            label = { Text(stringResource(labelRes)) },
                        )
                    }
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = vm::save, enabled = !st.busy) {
                Text(stringResource(R.string.action_save))
            }
            OutlinedButton(onClick = vm::testConnection, enabled = !st.busy) {
                Text(stringResource(R.string.sync_test_btn))
            }
            Button(onClick = { vm.syncNow(); onLibraryChanged() }, enabled = !st.busy) {
                Text(stringResource(R.string.sync_now_btn))
            }
        }
        OutlinedButton(onClick = vm::openBrowser, enabled = !st.busy, modifier = Modifier.fillMaxWidth()) {
            Text(stringResource(R.string.sync_browse_btn))
        }

        if (st.logs.isNotEmpty()) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        stringResource(R.string.sync_logs_title),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    st.logs.take(10).forEach {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                TextButton(onClick = { vm.resolveConflict(c, true); onLibraryChanged() }) {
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

    st.browser?.let { b ->
        AlertDialog(
            onDismissRequest = vm::closeBrowser,
            title = { Text(b.path, style = MaterialTheme.typography.titleSmall) },
            text = {
                Column {
                    if (b.loading || b.importing) LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    b.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                    LazyColumn(modifier = Modifier.heightIn(max = 360.dp)) {
                        if (b.path != "/") {
                            item {
                                ListItem(
                                    headlineContent = { Text("..") },
                                    leadingContent = { Icon(Icons.Outlined.Folder, null) },
                                    modifier = Modifier.clickable { vm.browse(parentRemoteDir(b.path)) },
                                )
                            }
                        }
                        items(b.entries, key = { it.path }) { e ->
                            val importable = !e.isDirectory && isImportableName(e.name)
                            ListItem(
                                headlineContent = { Text(e.name) },
                                supportingContent = if (!e.isDirectory) ({ Text(formatBytes(e.size)) }) else null,
                                leadingContent = {
                                    Icon(
                                        if (e.isDirectory) Icons.Outlined.Folder else Icons.AutoMirrored.Outlined.InsertDriveFile,
                                        null,
                                    )
                                },
                                modifier = Modifier.clickable(enabled = e.isDirectory || importable) {
                                    if (e.isDirectory) vm.browse(e.path) else vm.importRemote(e, onLibraryChanged)
                                },
                            )
                            HorizontalDivider()
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    vm.updateConfig { it.copy(rootPath = b.path) }
                    vm.closeBrowser()
                }) { Text(stringResource(R.string.sync_set_root_dir)) }
            },
            dismissButton = {
                TextButton(onClick = vm::closeBrowser) { Text(stringResource(R.string.action_close)) }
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
