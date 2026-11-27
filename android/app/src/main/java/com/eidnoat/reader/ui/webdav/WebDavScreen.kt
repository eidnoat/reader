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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.eidnoat.reader.ui.adaptive.DeviceLayoutClass
import com.eidnoat.reader.ui.adaptive.isTabletLike
import uniffi.reader_ffi.WebDavConfigDto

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
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SwitchRow("启用 WebDAV 同步", cfg.enabled) { v -> vm.updateConfig { it.copy(enabled = v) } }
                OutlinedTextField(
                    value = cfg.serverUrl,
                    onValueChange = { v -> vm.updateConfig { it.copy(serverUrl = v) } },
                    label = { Text("服务器地址 (https://host/dav)") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.username,
                    onValueChange = { v -> vm.updateConfig { it.copy(username = v) } },
                    label = { Text("用户名") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.password,
                    onValueChange = { v -> vm.updateConfig { it.copy(password = v) } },
                    label = { Text("密码 (Keystore 加密保存)") },
                    singleLine = true,
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = cfg.rootPath,
                    onValueChange = { v -> vm.updateConfig { it.copy(rootPath = v) } },
                    label = { Text("同步根目录 (将创建 <根目录>/Reader)") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp)) {
                Text("同步内容", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                SwitchRow("阅读进度", cfg.syncProgress) { v -> vm.updateConfig { it.copy(syncProgress = v) } }
                SwitchRow("笔记与高亮", cfg.syncNotes) { v -> vm.updateConfig { it.copy(syncNotes = v) } }
                SwitchRow("书籍文件与封面", cfg.syncBooks) { v -> vm.updateConfig { it.copy(syncBooks = v) } }
                Text("进度冲突策略", style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(top = 8.dp))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    conflictPolicies.forEach { (key, label) ->
                        FilterChip(
                            selected = cfg.conflictPolicy == key,
                            onClick = { vm.updateConfig { it.copy(conflictPolicy = key) } },
                            label = { Text(label) },
                        )
                    }
                }
            }
        }

        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = vm::save, enabled = !st.busy) { Text("保存") }
            OutlinedButton(onClick = vm::testConnection, enabled = !st.busy) { Text("测试连接") }
            Button(onClick = { vm.syncNow(); onLibraryChanged() }, enabled = !st.busy) { Text("立即同步") }
        }
        OutlinedButton(onClick = vm::openBrowser, enabled = !st.busy, modifier = Modifier.fillMaxWidth()) {
            Text("浏览远程目录并导入书籍")
        }

        if (st.logs.isNotEmpty()) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("同步日志", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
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
            title = { Text("阅读进度冲突") },
            text = {
                Text(
                    "《${c.title}》\n本机: ${percent(c.local.fraction)}\n云端: ${percent(c.remote.fraction)}",
                )
            },
            confirmButton = {
                TextButton(onClick = { vm.resolveConflict(c, true); onLibraryChanged() }) { Text("使用云端") }
            },
            dismissButton = { TextButton(onClick = { vm.resolveConflict(c, false) }) { Text("保留本机") } },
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
                }) { Text("设为同步根目录") }
            },
            dismissButton = { TextButton(onClick = vm::closeBrowser) { Text("关闭") } },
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
