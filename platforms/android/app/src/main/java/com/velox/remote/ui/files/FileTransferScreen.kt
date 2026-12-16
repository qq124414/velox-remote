package com.velox.remote.ui.files

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.Description
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.North
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.R
import com.velox.remote.data.VeloxRepository
import com.velox.remote.domain.model.FileTransferItem
import com.velox.remote.domain.model.RemoteFsEntry
import com.velox.remote.domain.model.TransferControlAction
import com.velox.remote.domain.model.TransferStatus
import com.velox.remote.ui.components.VeloxBadgeTone
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxEmptyStateCard
import com.velox.remote.ui.components.VeloxInputField
import com.velox.remote.ui.components.VeloxPrimaryCapsuleButton
import com.velox.remote.ui.components.VeloxSandCard
import com.velox.remote.ui.components.VeloxSecondaryCapsuleButton
import com.velox.remote.ui.components.VeloxSegmentControl
import com.velox.remote.ui.components.VeloxSegmentItem
import com.velox.remote.ui.components.VeloxStatusBadge
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme
import java.io.File
import java.util.Locale
import kotlinx.coroutines.launch

/**
 * Screen 3: Bidirectional Remote File Explorer (`docs/DESIGN_SYSTEM.md` §7.1).
 *
 * - Compact / Medium: single `VeloxSandCard` switched via `VeloxSegmentControl` (`Local` | `Remote`).
 * - Expanded: dual-pane `Local Files` | `Remote Files` side-by-side.
 * - Supports clickable breadcrumbs, single-file & recursive folder upload (`vx_sync_push_path`)
 *   and download (`vx_sync_pull_path`), Android SAF `OpenDocument` picking, and a collapsible
 *   bottom Transfer Queue drawer with Pause / Resume / Cancel (`vx_sync_control_transfer`).
 */
@Composable
fun FileTransferScreen(
    repository: VeloxRepository,
    widthSizeClass: WindowWidthSizeClass = WindowWidthSizeClass.Compact,
    modifier: Modifier = Modifier,
) {
    val transfers by repository.fileTransfers.collectAsStateWithLifecycle()
    val telemetry by repository.telemetry.collectAsStateWithLifecycle()
    val remoteListing by repository.remoteListing.collectAsStateWithLifecycle()
    val diagnostics by repository.diagnostics.collectAsStateWithLifecycle()

    val colors = VeloxTheme.colors
    val scope = rememberCoroutineScope()
    val isExpandedLayout = widthSizeClass == WindowWidthSizeClass.Expanded

    val receivePath = diagnostics.receiveDirPath.ifBlank { repository.getReceiveDirectoryPath() }
    var activePane by remember { mutableStateOf("local") }
    var localCurrentDir by remember(receivePath) { mutableStateOf(receivePath) }
    var localRefreshTick by remember { mutableIntStateOf(0) }
    var queueExpanded by remember { mutableStateOf(false) }
    var showReceiveDirDialog by remember { mutableStateOf(false) }
    var receiveDirDraft by remember { mutableStateOf("") }

    val openDocumentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            repository.sendDocumentUri(
                uri = uri,
                remoteSaveDir = remoteListing.path.takeIf { it.isNotBlank() },
            )
            queueExpanded = true
        }
    }

    LaunchedEffect(telemetry.connectionState.isConnected) {
        if (telemetry.connectionState.isConnected && remoteListing.entries.isEmpty()) {
            repository.requestRemoteListDir("")
        }
    }

    val localEntries = remember(localCurrentDir, localRefreshTick) {
        listLocalDirectory(localCurrentDir)
    }

    val localShortLabel = stringResource(R.string.files_pane_local_short)
    val remoteShortLabel = stringResource(R.string.files_pane_remote_short)
    val paneItems = remember(localShortLabel, remoteShortLabel) {
        listOf(
            VeloxSegmentItem("local", localShortLabel),
            VeloxSegmentItem("remote", remoteShortLabel),
        )
    }

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(colors.bgPrimary)
            .padding(horizontal = if (isExpandedLayout) 24.dp else 16.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Header + Receive Directory + SAF Pick File shortcut
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = stringResource(R.string.files_title),
                style = VeloxTheme.typography.titlePage,
                color = colors.textPrimary,
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                VeloxSecondaryCapsuleButton(
                    text = stringResource(R.string.files_change_folder),
                    onClick = {
                        receiveDirDraft = receivePath
                        showReceiveDirDialog = true
                    },
                    height = 34.dp,
                )
                VeloxPrimaryCapsuleButton(
                    text = stringResource(R.string.files_action_pick_saf),
                    leadingIcon = Icons.Rounded.UploadFile,
                    onClick = { openDocumentLauncher.launch(arrayOf("*/*")) },
                    height = 34.dp,
                )
            }
        }

        if (!isExpandedLayout) {
            VeloxSegmentControl(
                items = paneItems,
                selectedId = activePane,
                onSelect = { next ->
                    activePane = next
                    if (next == "remote" && telemetry.connectionState.isConnected) {
                        repository.requestRemoteListDir(remoteListing.path)
                    }
                },
            )
        }

        // Main File Browser Area (Dual Pane on Expanded, Single Segmented Card on Mobile/Tablet)
        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
            if (isExpandedLayout) {
                Row(
                    modifier = Modifier.fillMaxSize(),
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    FileBrowserPane(
                        title = stringResource(R.string.files_pane_local),
                        currentPath = localCurrentDir,
                        entries = localEntries,
                        isRemote = false,
                        connected = true,
                        onNavigateUp = {
                            File(localCurrentDir).parent?.let { localCurrentDir = it }
                        },
                        onNavigateToPath = { localCurrentDir = it },
                        onRefresh = { localRefreshTick++ },
                        onTransferEntry = { entry ->
                            repository.pushLocalPath(
                                localPath = entry.path,
                                remoteSaveDir = remoteListing.path.takeIf { it.isNotBlank() },
                            )
                            queueExpanded = true
                        },
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    )
                    FileBrowserPane(
                        title = stringResource(R.string.files_pane_remote),
                        currentPath = remoteListing.path,
                        entries = remoteListing.entries,
                        error = remoteListing.error,
                        isRemote = true,
                        connected = telemetry.connectionState.isConnected,
                        onNavigateUp = {
                            repository.requestRemoteListDir(remoteListing.parent.orEmpty())
                        },
                        onNavigateToPath = { path -> repository.requestRemoteListDir(path) },
                        onRefresh = { repository.requestRemoteListDir(remoteListing.path) },
                        onTransferEntry = { entry ->
                            repository.pullRemotePath(entry.path, receivePath)
                            queueExpanded = true
                        },
                        modifier = Modifier.weight(1f).fillMaxHeight(),
                    )
                }
            } else {
                if (activePane == "local") {
                    FileBrowserPane(
                        title = null,
                        currentPath = localCurrentDir,
                        entries = localEntries,
                        isRemote = false,
                        connected = true,
                        onNavigateUp = {
                            File(localCurrentDir).parent?.let { localCurrentDir = it }
                        },
                        onNavigateToPath = { localCurrentDir = it },
                        onRefresh = { localRefreshTick++ },
                        onTransferEntry = { entry ->
                            repository.pushLocalPath(
                                localPath = entry.path,
                                remoteSaveDir = remoteListing.path.takeIf { it.isNotBlank() },
                            )
                            queueExpanded = true
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    FileBrowserPane(
                        title = null,
                        currentPath = remoteListing.path,
                        entries = remoteListing.entries,
                        error = remoteListing.error,
                        isRemote = true,
                        connected = telemetry.connectionState.isConnected,
                        onNavigateUp = {
                            repository.requestRemoteListDir(remoteListing.parent.orEmpty())
                        },
                        onNavigateToPath = { path -> repository.requestRemoteListDir(path) },
                        onRefresh = { repository.requestRemoteListDir(remoteListing.path) },
                        onTransferEntry = { entry ->
                            repository.pullRemotePath(entry.path, receivePath)
                            queueExpanded = true
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }

        // Collapsible Compact Transfer Queue Drawer anchored cleanly at bottom (§7.1)
        TransferQueueDrawer(
            transfers = transfers,
            expanded = queueExpanded,
            onToggleExpanded = { queueExpanded = !queueExpanded },
            onControlTransfer = { id, action -> repository.controlTransfer(id, action) },
        )
    }

    if (showReceiveDirDialog) {
        AlertDialog(
            onDismissRequest = { showReceiveDirDialog = false },
            containerColor = colors.cardBg,
            titleContentColor = colors.textPrimary,
            textContentColor = colors.textSecondary,
            title = {
                Text(
                    text = stringResource(R.string.files_dialog_folder_title),
                    style = VeloxTheme.typography.titleSection,
                )
            },
            text = {
                VeloxInputField(
                    value = receiveDirDraft,
                    onValueChange = { receiveDirDraft = it },
                    placeholder = stringResource(R.string.files_dialog_folder_label),
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                VeloxPrimaryCapsuleButton(
                    text = stringResource(R.string.common_save),
                    onClick = {
                        val next = receiveDirDraft.trim()
                        if (next.isNotEmpty()) {
                            scope.launch { repository.updateReceiveDirectory(next) }
                        }
                        showReceiveDirDialog = false
                    },
                    height = 38.dp,
                )
            },
            dismissButton = {
                TextButton(onClick = { showReceiveDirDialog = false }) {
                    Text(stringResource(R.string.common_cancel), color = colors.textSecondary)
                }
            },
        )
    }
}

@Composable
private fun FileBrowserPane(
    title: String?,
    currentPath: String,
    entries: List<RemoteFsEntry>,
    isRemote: Boolean,
    connected: Boolean,
    onNavigateUp: () -> Unit,
    onNavigateToPath: (String) -> Unit,
    onRefresh: () -> Unit,
    onTransferEntry: (RemoteFsEntry) -> Unit,
    modifier: Modifier = Modifier,
    error: String? = null,
) {
    val colors = VeloxTheme.colors
    val rootLabel = stringResource(R.string.files_root_label)

    VeloxSandCard(
        contentPadding = PaddingValues(14.dp),
        modifier = modifier,
    ) {
        Column(
            modifier = Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            if (!title.isNullOrBlank()) {
                Text(
                    text = title,
                    style = VeloxTheme.typography.titleSection,
                    color = colors.textPrimary,
                )
            }

            if (isRemote && !connected) {
                Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center,
                ) {
                    VeloxEmptyStateCard(
                        icon = Icons.Rounded.CloudOff,
                        title = stringResource(R.string.files_remote_empty_title),
                        subtitle = stringResource(R.string.files_remote_empty_subtitle),
                    )
                }
                return@Column
            }

            // Breadcrumb Bar (§7.1: 36dp inputBg strip + Up + Refresh)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(38.dp)
                    .clip(RoundedCornerShape(VeloxRadius.sm))
                    .background(colors.inputBg)
                    .padding(horizontal = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                VeloxCircleIconButton(
                    icon = Icons.Rounded.North,
                    contentDescription = stringResource(R.string.files_action_parent),
                    onClick = onNavigateUp,
                    size = 30.dp,
                    iconSize = 15.dp,
                )

                val segments = remember(currentPath) { buildBreadcrumbSegments(currentPath) }
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState())
                        .padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(
                        text = rootLabel,
                        style = VeloxTheme.typography.bodySecondary,
                        color = if (segments.isEmpty()) colors.textPrimary else colors.textSecondary,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .clickable { onNavigateToPath("") }
                            .padding(horizontal = 4.dp, vertical = 2.dp),
                    )
                    segments.forEachIndexed { idx, (label, fullPath) ->
                        Text(
                            text = "/",
                            style = VeloxTheme.typography.bodySecondary,
                            color = colors.textTertiary,
                        )
                        val isLast = idx == segments.lastIndex
                        Text(
                            text = label,
                            style = VeloxTheme.typography.bodySecondary,
                            fontWeight = if (isLast) FontWeight.SemiBold else FontWeight.Normal,
                            color = if (isLast) colors.textPrimary else colors.textSecondary,
                            maxLines = 1,
                            modifier = Modifier
                                .clip(RoundedCornerShape(6.dp))
                                .clickable { onNavigateToPath(fullPath) }
                                .padding(horizontal = 4.dp, vertical = 2.dp),
                        )
                    }
                }

                VeloxCircleIconButton(
                    icon = Icons.Rounded.Refresh,
                    contentDescription = stringResource(R.string.common_refresh),
                    onClick = onRefresh,
                    size = 30.dp,
                    iconSize = 15.dp,
                )
            }

            if (!error.isNullOrBlank()) {
                Text(
                    text = error,
                    style = VeloxTheme.typography.bodySecondary,
                    color = colors.danger,
                )
            }

            if (entries.isEmpty()) {
                Box(
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    contentAlignment = Alignment.Center,
                ) {
                    VeloxEmptyStateCard(
                        icon = Icons.Rounded.FolderOpen,
                        title = stringResource(R.string.files_local_empty_title),
                        subtitle = stringResource(R.string.files_local_empty_subtitle),
                    )
                }
            } else {
                LazyColumn(
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                ) {
                    items(items = entries, key = { it.path }) { entry ->
                        FileEntryRow(
                            entry = entry,
                            isRemote = isRemote,
                            onRowClick = {
                                if (entry.isDir) onNavigateToPath(entry.path)
                            },
                            onTransferClick = { onTransferEntry(entry) },
                        )
                        HorizontalDivider(thickness = 0.8.dp, color = colors.divider)
                    }
                }
            }
        }
    }
}

@Composable
private fun FileEntryRow(
    entry: RemoteFsEntry,
    isRemote: Boolean,
    onRowClick: () -> Unit,
    onTransferClick: () -> Unit,
) {
    val colors = VeloxTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(46.dp)
            .clickable(enabled = entry.isDir, onClick = onRowClick)
            .padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = if (entry.isDir) Icons.Rounded.Folder else Icons.Rounded.Description,
            contentDescription = null,
            tint = if (entry.isDir) colors.blueAccent else colors.textSecondary,
            modifier = Modifier.size(20.dp),
        )
        Text(
            text = entry.name,
            style = VeloxTheme.typography.bodyPrimary,
            color = colors.textPrimary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (!entry.isDir && entry.sizeBytes > 0L) {
            Text(
                text = entry.formattedSize,
                style = VeloxTheme.typography.bodySecondaryTabular,
                color = colors.textTertiary,
                maxLines = 1,
            )
        }
        VeloxCircleIconButton(
            icon = if (isRemote) Icons.Rounded.ArrowDownward else Icons.Rounded.ArrowUpward,
            contentDescription = stringResource(
                if (isRemote) R.string.files_action_download else R.string.files_action_upload,
            ),
            onClick = onTransferClick,
            size = 32.dp,
            iconSize = 15.dp,
        )
    }
}

@Composable
private fun TransferQueueDrawer(
    transfers: List<FileTransferItem>,
    expanded: Boolean,
    onToggleExpanded: () -> Unit,
    onControlTransfer: (Long, TransferControlAction) -> Unit,
) {
    val colors = VeloxTheme.colors
    val activeTransfers = transfers.filter { it.status.isActive }
    val totalSpeedMbps = activeTransfers.sumOf { it.speedMbps.toDouble() }.toFloat()

    VeloxSandCard(contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(28.dp)
                    .clickable(onClick = onToggleExpanded),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = stringResource(R.string.files_queue_title),
                        style = VeloxTheme.typography.titleSection,
                        color = colors.textPrimary,
                    )
                    if (activeTransfers.isNotEmpty()) {
                        VeloxStatusBadge(
                            text = stringResource(R.string.files_queue_active_summary, activeTransfers.size),
                            tone = VeloxBadgeTone.INFO,
                            compact = true,
                        )
                    } else if (transfers.isNotEmpty()) {
                        VeloxStatusBadge(
                            text = "${transfers.size}",
                            tone = VeloxBadgeTone.NEUTRAL,
                            compact = true,
                        )
                    }
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    if (totalSpeedMbps > 0f) {
                        Text(
                            text = String.format(Locale.US, "%.1f MB/s", totalSpeedMbps),
                            style = VeloxTheme.typography.monoTelemetry,
                            color = colors.blueAccent,
                        )
                    }
                    Icon(
                        imageVector = if (expanded) Icons.Rounded.ExpandMore else Icons.Rounded.ExpandLess,
                        contentDescription = null,
                        tint = colors.textSecondary,
                        modifier = Modifier.size(20.dp),
                    )
                }
            }

            AnimatedVisibility(
                visible = expanded,
                enter = expandVertically(animationSpec = VeloxMotion.drawer()),
                exit = shrinkVertically(animationSpec = VeloxMotion.drawer()),
            ) {
                if (transfers.isEmpty()) {
                    Text(
                        text = stringResource(R.string.files_empty_subtitle),
                        style = VeloxTheme.typography.bodySecondary,
                        color = colors.textSecondary,
                        modifier = Modifier.padding(top = 10.dp, bottom = 4.dp),
                    )
                } else {
                    LazyColumn(
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(max = 220.dp)
                            .padding(top = 10.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        items(items = transfers, key = { it.id }) { item ->
                            TransferQueueRow(
                                item = item,
                                onPause = { onControlTransfer(item.transferId, TransferControlAction.PAUSE) },
                                onResume = { onControlTransfer(item.transferId, TransferControlAction.RESUME) },
                                onCancel = { onControlTransfer(item.transferId, TransferControlAction.CANCEL) },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun TransferQueueRow(
    item: FileTransferItem,
    onPause: () -> Unit,
    onResume: () -> Unit,
    onCancel: () -> Unit,
) {
    val colors = VeloxTheme.colors
    val animatedProgress by animateFloatAsState(
        targetValue = item.progress.coerceIn(0f, 1f),
        animationSpec = VeloxMotion.telemetryTick(),
        label = "queueProgress",
    )

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(
                imageVector = if (item.isUpload) Icons.Rounded.ArrowUpward else Icons.Rounded.ArrowDownward,
                contentDescription = null,
                tint = colors.textSecondary,
                modifier = Modifier.size(16.dp),
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = item.filename,
                    style = VeloxTheme.typography.bodyPrimary,
                    color = colors.textPrimary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                val meta = if (item.isDir && item.totalFiles > 0) {
                    "${item.filesDone}/${item.totalFiles} · ${item.formattedSize}"
                } else {
                    item.formattedSize
                }
                Text(
                    text = meta,
                    style = VeloxTheme.typography.bodySecondaryTabular,
                    color = colors.textTertiary,
                )
            }

            when (item.status) {
                TransferStatus.COMPLETED -> {
                    VeloxStatusBadge(
                        text = stringResource(R.string.files_badge_verified),
                        tone = VeloxBadgeTone.SUCCESS,
                        leadingIcon = Icons.Rounded.VerifiedUser,
                        compact = true,
                    )
                }

                TransferStatus.FAILED -> {
                    VeloxStatusBadge(
                        text = stringResource(R.string.files_badge_failed),
                        tone = VeloxBadgeTone.DANGER,
                        leadingIcon = Icons.Rounded.ErrorOutline,
                        compact = true,
                    )
                }

                TransferStatus.CANCELLED -> {
                    VeloxStatusBadge(
                        text = stringResource(R.string.files_queue_cancelled),
                        tone = VeloxBadgeTone.NEUTRAL,
                        compact = true,
                    )
                }

                TransferStatus.PAUSED -> {
                    if (item.transferId > 0L) {
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.PlayArrow,
                            contentDescription = stringResource(R.string.files_queue_resume),
                            onClick = onResume,
                            size = 30.dp,
                            iconSize = 15.dp,
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Close,
                            contentDescription = stringResource(R.string.files_queue_cancel),
                            onClick = onCancel,
                            size = 30.dp,
                            iconSize = 15.dp,
                            iconTint = colors.danger,
                        )
                    }
                }

                TransferStatus.QUEUED, TransferStatus.RUNNING -> {
                    Text(
                        text = String.format(Locale.US, "%.1f MB/s", item.speedMbps),
                        style = VeloxTheme.typography.monoTelemetry,
                        color = colors.blueAccent,
                    )
                    if (item.transferId > 0L) {
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Pause,
                            contentDescription = stringResource(R.string.files_queue_pause),
                            onClick = onPause,
                            size = 30.dp,
                            iconSize = 15.dp,
                        )
                        VeloxCircleIconButton(
                            icon = Icons.Rounded.Close,
                            contentDescription = stringResource(R.string.files_queue_cancel),
                            onClick = onCancel,
                            size = 30.dp,
                            iconSize = 15.dp,
                            iconTint = colors.danger,
                        )
                    }
                }
            }
        }

        if (item.status != TransferStatus.COMPLETED && item.status != TransferStatus.CANCELLED) {
            LinearProgressIndicator(
                progress = { animatedProgress },
                color = if (item.status == TransferStatus.FAILED) colors.danger else colors.blueAccent,
                trackColor = colors.inputBg,
                strokeCap = StrokeCap.Round,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(3.dp)
                    .clip(RoundedCornerShape(VeloxRadius.pill)),
            )
        }
    }
}

private fun listLocalDirectory(dirPath: String): List<RemoteFsEntry> {
    val dir = File(dirPath)
    if (!dir.exists() || !dir.isDirectory) return emptyList()
    val children = dir.listFiles() ?: return emptyList()
    return children
        .map { f ->
            RemoteFsEntry(
                name = f.name,
                path = f.absolutePath,
                isDir = f.isDirectory,
                sizeBytes = if (f.isDirectory) 0L else f.length(),
                modifiedUnixMs = f.lastModified(),
            )
        }
        .sortedWith(compareByDescending<RemoteFsEntry> { it.isDir }.thenBy { it.name.lowercase() })
}

private fun buildBreadcrumbSegments(path: String): List<Pair<String, String>> {
    val clean = path.trim()
    if (clean.isEmpty()) return emptyList()
    val sep = if (clean.contains('\\') && !clean.contains('/')) '\\' else '/'
    val parts = clean.split(sep).filter { it.isNotEmpty() }
    val acc = StringBuilder()
    val startsWithSlash = clean.startsWith("/")
    return parts.map { part ->
        if (acc.isEmpty()) {
            if (startsWithSlash) acc.append('/')
            acc.append(part)
        } else {
            acc.append(sep).append(part)
        }
        part to acc.toString()
    }
}
