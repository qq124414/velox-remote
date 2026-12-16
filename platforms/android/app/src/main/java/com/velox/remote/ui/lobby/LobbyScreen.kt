package com.velox.remote.ui.lobby

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.R
import com.velox.remote.domain.model.ConnectionState
import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.LocalIdentity
import com.velox.remote.domain.model.PeerDevice
import com.velox.remote.domain.model.PeerOs
import com.velox.remote.ui.components.VeloxBadgeTone
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxEmptyStateCard
import com.velox.remote.ui.components.VeloxInputField
import com.velox.remote.ui.components.VeloxLogoMark
import com.velox.remote.ui.components.VeloxPrimaryCapsuleButton
import com.velox.remote.ui.components.VeloxSandCard
import com.velox.remote.ui.components.VeloxSecondaryCapsuleButton
import com.velox.remote.ui.components.VeloxStatusBadge
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme

/**
 * Screen 1: Clean UU远程-structured Remote Control Lobby built on the RokBot Sand system.
 *
 * - Strictly single-language via Android resources (`res/values/strings.xml` + `values-zh-rCN`).
 * - Zero protocol/port/IPv6 badge salad or neon glow on the home cards.
 * - Strictly collects flows via `collectAsStateWithLifecycle()` (Gate F1).
 */
@Composable
fun LobbyScreen(
    viewModel: LobbyViewModel,
    widthSizeClass: WindowWidthSizeClass,
    onNavigateToFiles: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val identity by viewModel.localIdentity.collectAsStateWithLifecycle()
    val devices by viewModel.devices.collectAsStateWithLifecycle()
    val telemetry by viewModel.telemetry.collectAsStateWithLifecycle()
    val preferences by viewModel.preferences.collectAsStateWithLifecycle()

    val context = LocalContext.current
    val colors = VeloxTheme.colors
    val wolSentMsg = stringResource(R.string.device_menu_wol_sent)
    val isCompact = widthSizeClass == WindowWidthSizeClass.Compact
    val isPinVisible = uiState.pinVisibleOverride ?: !preferences.autoHidePin

    val copyDeviceId: (String) -> Unit = { rawId ->
        val clean = DeviceIdFormatter.normalizeDeviceId(rawId)
        val cm = context.getSystemService(ClipboardManager::class.java)
        cm?.setPrimaryClip(ClipData.newPlainText("Velox Device ID", clean))
        viewModel.onCopyDeviceIdFeedback()
    }

    val columns = when (widthSizeClass) {
        WindowWidthSizeClass.Compact -> GridCells.Fixed(1)
        WindowWidthSizeClass.Medium -> GridCells.Fixed(2)
        else -> GridCells.Adaptive(minSize = 288.dp)
    }

    LazyVerticalGrid(
        columns = columns,
        modifier = modifier
            .fillMaxSize()
            .background(colors.bgPrimary),
        contentPadding = PaddingValues(
            horizontal = if (isCompact) 16.dp else 28.dp,
            vertical = if (isCompact) 16.dp else 24.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        // Clean Page Title (paired with compact brand mark on phone layout)
        item(span = { GridItemSpan(maxLineSpan) }, key = "lobby_header") {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.padding(bottom = 2.dp),
            ) {
                if (isCompact) {
                    VeloxLogoMark(size = 28.dp, showTile = true)
                }
                Text(
                    text = stringResource(R.string.lobby_title),
                    style = VeloxTheme.typography.titlePage,
                    color = colors.textPrimary,
                )
            }
        }

        // Section 1: Allow Control of This Device (Local Device ID & Passcode)
        item(span = { GridItemSpan(maxLineSpan) }, key = "allow_control_card") {
            LocalIdentitySandCard(
                identity = identity,
                isPinVisible = isPinVisible,
                pinRefreshSpinCount = uiState.pinRefreshSpinCount,
                idCopiedRecently = uiState.idCopiedRecently,
                isCompact = isCompact,
                onCopyId = { copyDeviceId(identity.deviceId) },
                onToggleHostReady = viewModel::onToggleHostReady,
                onTogglePinVisibility = { viewModel.onTogglePinVisibility(isPinVisible) },
                onRefreshPin = viewModel::onRefreshPin,
                onEditCustomPin = viewModel::onOpenCustomPinDialog,
            )
        }

        // Section 2: Control a Remote Device (Quick Connect Bar)
        item(span = { GridItemSpan(maxLineSpan) }, key = "remote_connect_card") {
            RemoteConnectSandCard(
                targetInput = uiState.targetInput,
                pinInput = uiState.pinInput,
                isConnecting = uiState.isConnecting || telemetry.connectionState == ConnectionState.CONNECTING,
                validationError = uiState.validationError,
                isCompact = isCompact,
                onTargetChanged = viewModel::onTargetChanged,
                onPinChanged = viewModel::onPinChanged,
                onConnectClick = viewModel::onQuickConnect,
                onLoopbackClick = viewModel::onStartLoopback,
            )
        }

        // Section 3: Nearby & Saved Devices
        item(span = { GridItemSpan(maxLineSpan) }, key = "devices_header") {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = stringResource(R.string.lobby_section_devices),
                    style = VeloxTheme.typography.titleSection,
                    color = colors.textPrimary,
                )
                if (devices.isNotEmpty()) {
                    VeloxStatusBadge(
                        text = "${devices.size}",
                        tone = VeloxBadgeTone.NEUTRAL,
                        compact = true,
                    )
                }
            }
        }

        if (devices.isEmpty()) {
            item(span = { GridItemSpan(maxLineSpan) }, key = "devices_empty") {
                VeloxEmptyStateCard(
                    icon = Icons.Rounded.Devices,
                    title = stringResource(R.string.lobby_empty_title),
                    subtitle = stringResource(R.string.lobby_empty_subtitle),
                )
            }
        } else {
            items(
                items = devices,
                key = { it.deviceId.ifBlank { it.primaryAddress } },
            ) { peer ->
                DiscoveredDeviceCard(
                    peer = peer,
                    onConnect = { viewModel.onConnectDiscoveredPeer(peer) },
                    onWake = { viewModel.onRequestWakePeer(peer, wolSentMsg) },
                    onOpenFiles = onNavigateToFiles,
                    onToggleTrust = { viewModel.onToggleTrust(peer) },
                    onCopyId = { copyDeviceId(peer.deviceId) },
                    onRemove = { viewModel.onRemovePeer(peer) },
                    modifier = Modifier.animateItem(placementSpec = VeloxMotion.snappy()),
                )
            }
        }
    }

    // Inline Passcode Prompt for Untrusted Peer
    PeerPasscodeDialog(
        uiState = uiState,
        onPinChanged = viewModel::onPendingPeerPinChanged,
        onConfirm = viewModel::onConfirmPeerPinConnect,
        onDismiss = viewModel::onDismissPeerPinSheet,
    )

    // Wake-on-LAN MAC prompt when saved peer has no cached MAC address
    PeerWolDialog(
        uiState = uiState,
        onMacChanged = viewModel::onWolMacInputChanged,
        onConfirm = { viewModel.onConfirmWolSend(wolSentMsg) },
        onDismiss = viewModel::onDismissWolDialog,
    )

    // Custom 6-Digit Passcode Dialog
    if (uiState.showCustomPinDialog) {
        AlertDialog(
            onDismissRequest = viewModel::onDismissCustomPinDialog,
            containerColor = colors.cardBg,
            titleContentColor = colors.textPrimary,
            textContentColor = colors.textSecondary,
            title = {
                Text(
                    text = stringResource(R.string.lobby_dialog_custom_pin_title),
                    style = VeloxTheme.typography.titleSection,
                )
            },
            text = {
                VeloxInputField(
                    value = uiState.customPinInput,
                    onValueChange = viewModel::onCustomPinInputChanged,
                    placeholder = stringResource(R.string.lobby_dialog_custom_pin_label),
                    textStyle = VeloxTheme.typography.monoInput,
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Number,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { viewModel.onSaveCustomPin() }),
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                VeloxPrimaryCapsuleButton(
                    text = stringResource(R.string.common_save),
                    onClick = viewModel::onSaveCustomPin,
                    enabled = uiState.customPinInput.length == DeviceIdFormatter.VERIFY_PIN_LENGTH,
                    height = 38.dp,
                )
            },
            dismissButton = {
                TextButton(onClick = viewModel::onDismissCustomPinDialog) {
                    Text(
                        text = stringResource(R.string.common_cancel),
                        color = colors.textSecondary,
                    )
                }
            },
        )
    }
}

@Composable
private fun LocalIdentitySandCard(
    identity: LocalIdentity,
    isPinVisible: Boolean,
    pinRefreshSpinCount: Int,
    idCopiedRecently: Boolean,
    isCompact: Boolean,
    onCopyId: () -> Unit,
    onToggleHostReady: (Boolean) -> Unit,
    onTogglePinVisibility: () -> Unit,
    onRefreshPin: () -> Unit,
    onEditCustomPin: () -> Unit,
) {
    val colors = VeloxTheme.colors
    val refreshRotation by animateFloatAsState(
        targetValue = pinRefreshSpinCount * 360f,
        animationSpec = VeloxMotion.snappy(),
        label = "pinRefreshSpin",
    )

    VeloxSandCard {
        Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.lobby_section_allow_control),
                        style = VeloxTheme.typography.titleSection,
                        color = colors.textPrimary,
                    )
                    if (identity.deviceName.isNotBlank()) {
                        Spacer(modifier = Modifier.height(2.dp))
                        Text(
                            text = identity.deviceName,
                            style = VeloxTheme.typography.bodySecondary,
                            color = colors.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = stringResource(
                            if (identity.hostRunning) R.string.lobby_host_on else R.string.lobby_host_off,
                        ),
                        style = VeloxTheme.typography.bodySecondary,
                        color = if (identity.hostRunning) colors.success else colors.textTertiary,
                    )
                    Switch(
                        checked = identity.hostRunning,
                        onCheckedChange = onToggleHostReady,
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = Color.White,
                            checkedTrackColor = colors.success,
                            uncheckedThumbColor = colors.textSecondary,
                            uncheckedTrackColor = colors.inputBg,
                            uncheckedBorderColor = colors.cardBorder,
                        ),
                    )
                }
            }

            HorizontalDivider(thickness = 0.8.dp, color = colors.divider)

            if (isCompact) {
                Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    DeviceIdColumn(
                        formattedId = identity.formattedDeviceId,
                        copied = idCopiedRecently,
                        onCopy = onCopyId,
                    )
                    PasscodeColumn(
                        formattedPin = identity.formattedPin,
                        visible = isPinVisible,
                        refreshRotation = refreshRotation,
                        onToggleVisibility = onTogglePinVisibility,
                        onRefresh = onRefreshPin,
                        onEdit = onEditCustomPin,
                    )
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(24.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    DeviceIdColumn(
                        formattedId = identity.formattedDeviceId,
                        copied = idCopiedRecently,
                        onCopy = onCopyId,
                        modifier = Modifier.weight(1.25f),
                    )
                    PasscodeColumn(
                        formattedPin = identity.formattedPin,
                        visible = isPinVisible,
                        refreshRotation = refreshRotation,
                        onToggleVisibility = onTogglePinVisibility,
                        onRefresh = onRefreshPin,
                        onEdit = onEditCustomPin,
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }
    }
}

@Composable
private fun DeviceIdColumn(
    formattedId: String,
    copied: Boolean,
    onCopy: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            text = stringResource(R.string.lobby_device_id_label),
            style = VeloxTheme.typography.bodySecondary,
            color = colors.textSecondary,
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = formattedId,
                style = VeloxTheme.typography.displayDeviceId,
                color = colors.textPrimary,
                maxLines = 1,
            )
            VeloxCircleIconButton(
                icon = if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy,
                contentDescription = stringResource(R.string.lobby_action_copy_id),
                onClick = onCopy,
                highlighted = copied,
                iconTint = if (copied) colors.success else colors.textPrimary,
            )
        }
    }
}

@Composable
private fun PasscodeColumn(
    formattedPin: String,
    visible: Boolean,
    refreshRotation: Float,
    onToggleVisibility: () -> Unit,
    onRefresh: () -> Unit,
    onEdit: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            text = stringResource(R.string.lobby_passcode_label),
            style = VeloxTheme.typography.bodySecondary,
            color = colors.textSecondary,
        )
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = if (visible) formattedPin else "••• •••",
                style = VeloxTheme.typography.displayPin,
                color = colors.textPrimary,
                maxLines = 1,
            )
            Spacer(modifier = Modifier.width(2.dp))
            VeloxCircleIconButton(
                icon = if (visible) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                contentDescription = stringResource(R.string.lobby_action_toggle_pin),
                onClick = onToggleVisibility,
                size = 34.dp,
                iconSize = 16.dp,
            )
            VeloxCircleIconButton(
                icon = Icons.Rounded.Refresh,
                contentDescription = stringResource(R.string.lobby_action_refresh_pin),
                onClick = onRefresh,
                size = 34.dp,
                iconSize = 16.dp,
                iconRotationDegrees = refreshRotation,
            )
            VeloxCircleIconButton(
                icon = Icons.Rounded.Edit,
                contentDescription = stringResource(R.string.lobby_action_edit_pin),
                onClick = onEdit,
                size = 34.dp,
                iconSize = 15.dp,
            )
        }
    }
}

@Composable
private fun RemoteConnectSandCard(
    targetInput: String,
    pinInput: String,
    isConnecting: Boolean,
    validationError: String?,
    isCompact: Boolean,
    onTargetChanged: (String) -> Unit,
    onPinChanged: (String) -> Unit,
    onConnectClick: () -> Unit,
    onLoopbackClick: () -> Unit,
) {
    val colors = VeloxTheme.colors
    VeloxSandCard {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = stringResource(R.string.lobby_section_control_remote),
                    style = VeloxTheme.typography.titleSection,
                    color = colors.textPrimary,
                )
                VeloxSecondaryCapsuleButton(
                    text = stringResource(R.string.lobby_action_loopback),
                    onClick = onLoopbackClick,
                    height = 32.dp,
                )
            }

            if (isCompact) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    VeloxInputField(
                        value = targetInput,
                        onValueChange = onTargetChanged,
                        placeholder = stringResource(R.string.lobby_input_target_hint),
                        textStyle = VeloxTheme.typography.monoInput,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VeloxInputField(
                            value = pinInput,
                            onValueChange = onPinChanged,
                            placeholder = stringResource(R.string.lobby_input_pin_hint),
                            textStyle = VeloxTheme.typography.monoInput,
                            keyboardOptions = KeyboardOptions(
                                keyboardType = KeyboardType.Number,
                                imeAction = ImeAction.Go,
                            ),
                            keyboardActions = KeyboardActions(onGo = { onConnectClick() }),
                            modifier = Modifier.weight(1f),
                        )
                        VeloxPrimaryCapsuleButton(
                            text = stringResource(R.string.lobby_action_connect),
                            loading = isConnecting,
                            loadingText = stringResource(R.string.lobby_action_connecting),
                            onClick = onConnectClick,
                            height = 52.dp,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    VeloxInputField(
                        value = targetInput,
                        onValueChange = onTargetChanged,
                        placeholder = stringResource(R.string.lobby_input_target_hint),
                        textStyle = VeloxTheme.typography.monoInput,
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
                        modifier = Modifier.weight(2f),
                    )
                    VeloxInputField(
                        value = pinInput,
                        onValueChange = onPinChanged,
                        placeholder = stringResource(R.string.lobby_input_pin_hint),
                        textStyle = VeloxTheme.typography.monoInput,
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Number,
                            imeAction = ImeAction.Go,
                        ),
                        keyboardActions = KeyboardActions(onGo = { onConnectClick() }),
                        modifier = Modifier.weight(1.1f),
                    )
                    VeloxPrimaryCapsuleButton(
                        text = stringResource(R.string.lobby_action_connect),
                        loading = isConnecting,
                        loadingText = stringResource(R.string.lobby_action_connecting),
                        onClick = onConnectClick,
                        height = 52.dp,
                        modifier = Modifier.width(148.dp),
                    )
                }
            }

            AnimatedVisibility(visible = !validationError.isNullOrBlank()) {
                Text(
                    text = validationError.orEmpty(),
                    style = VeloxTheme.typography.bodySecondary,
                    color = colors.danger,
                )
            }
        }
    }
}

@Composable
private fun DiscoveredDeviceCard(
    peer: PeerDevice,
    onConnect: () -> Unit,
    onWake: () -> Unit,
    onOpenFiles: () -> Unit,
    onToggleTrust: () -> Unit,
    onCopyId: () -> Unit,
    onRemove: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    var menuExpanded by remember { mutableStateOf(false) }

    VeloxSandCard(
        onClick = onConnect,
        contentPadding = PaddingValues(16.dp),
        modifier = modifier,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(RoundedCornerShape(VeloxRadius.input))
                        .background(colors.inputBg),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = peerOsIcon(peer.os),
                        contentDescription = peer.os.displayLabel,
                        tint = colors.textPrimary,
                        modifier = Modifier.size(20.dp),
                    )
                }
                Spacer(modifier = Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(7.dp)
                                .clip(CircleShape)
                                .background(if (peer.online) colors.success else colors.textTertiary),
                        )
                        Text(
                            text = peer.name,
                            style = VeloxTheme.typography.titleSection,
                            color = colors.textPrimary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Spacer(modifier = Modifier.height(2.dp))
                    Text(
                        text = peer.formattedId,
                        style = VeloxTheme.typography.bodySecondaryTabular,
                        color = colors.textSecondary,
                        maxLines = 1,
                    )
                }

                // Restrained single status badge (max 1 badge per device card — zero rainbow clutter)
                val badgeText = when {
                    peer.trusted -> stringResource(R.string.lobby_badge_trusted)
                    peer.online -> stringResource(R.string.lobby_badge_online)
                    else -> stringResource(R.string.lobby_badge_offline)
                }
                val badgeTone = when {
                    peer.trusted -> VeloxBadgeTone.INFO
                    peer.online -> VeloxBadgeTone.SUCCESS
                    else -> VeloxBadgeTone.NEUTRAL
                }
                VeloxStatusBadge(text = badgeText, tone = badgeTone, compact = true)
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                VeloxPrimaryCapsuleButton(
                    text = stringResource(
                        if (peer.trusted) R.string.lobby_action_instant_connect else R.string.lobby_action_connect,
                    ),
                    onClick = onConnect,
                    height = 38.dp,
                    modifier = Modifier.weight(1f),
                )
                VeloxCircleIconButton(
                    icon = Icons.Rounded.FolderOpen,
                    contentDescription = stringResource(R.string.lobby_action_files),
                    onClick = onOpenFiles,
                    size = 38.dp,
                )
                Box {
                    VeloxCircleIconButton(
                        icon = Icons.Rounded.MoreHoriz,
                        contentDescription = stringResource(R.string.lobby_action_more),
                        onClick = { menuExpanded = true },
                        size = 38.dp,
                    )
                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false },
                        containerColor = colors.cardBg,
                    ) {
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = stringResource(R.string.device_menu_wol),
                                    color = colors.textPrimary,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onWake()
                            },
                        )
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = stringResource(
                                        if (peer.trusted) R.string.device_menu_untrust else R.string.device_menu_trust,
                                    ),
                                    color = colors.textPrimary,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onToggleTrust()
                            },
                        )
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = stringResource(R.string.lobby_action_files),
                                    color = colors.textPrimary,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onOpenFiles()
                            },
                        )
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = stringResource(R.string.lobby_action_copy_id),
                                    color = colors.textPrimary,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onCopyId()
                            },
                        )
                        HorizontalDivider(thickness = 0.8.dp, color = colors.divider)
                        DropdownMenuItem(
                            text = {
                                Text(
                                    text = stringResource(R.string.device_menu_remove),
                                    color = colors.danger,
                                )
                            },
                            onClick = {
                                menuExpanded = false
                                onRemove()
                            },
                        )
                    }
                }
            }
        }
    }
}

private fun peerOsIcon(os: PeerOs): ImageVector = when (os) {
    PeerOs.MACOS -> Icons.Rounded.LaptopMac
    PeerOs.WINDOWS -> Icons.Rounded.DesktopWindows
    PeerOs.ANDROID, PeerOs.HARMONYOS -> Icons.Rounded.PhoneAndroid
    PeerOs.LINUX, PeerOs.UNKNOWN -> Icons.Rounded.Computer
}

@Composable
internal fun PeerPasscodeDialog(
    uiState: LobbyUiState,
    onPinChanged: (String) -> Unit,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val pendingPeer = uiState.pendingPinPeer ?: return
    val colors = VeloxTheme.colors
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.cardBg,
        titleContentColor = colors.textPrimary,
        textContentColor = colors.textSecondary,
        title = {
            Text(
                text = stringResource(R.string.lobby_dialog_peer_pin_title, pendingPeer.name),
                style = VeloxTheme.typography.titleSection,
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    text = stringResource(
                        R.string.lobby_dialog_peer_pin_desc,
                        pendingPeer.formattedId,
                    ),
                    style = VeloxTheme.typography.bodySecondaryTabular,
                    color = colors.textSecondary,
                )
                VeloxInputField(
                    value = uiState.pendingPeerPinInput,
                    onValueChange = onPinChanged,
                    placeholder = stringResource(R.string.lobby_dialog_pin_field_label),
                    textStyle = VeloxTheme.typography.monoInput,
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Number,
                        imeAction = ImeAction.Done,
                    ),
                    keyboardActions = KeyboardActions(onDone = { onConfirm() }),
                    modifier = Modifier.fillMaxWidth(),
                )
                if (uiState.validationError != null) {
                    Text(
                        text = uiState.validationError.orEmpty(),
                        style = VeloxTheme.typography.bodySecondary,
                        color = colors.danger,
                    )
                }
            }
        },
        confirmButton = {
            VeloxPrimaryCapsuleButton(
                text = stringResource(R.string.lobby_action_connect),
                onClick = onConfirm,
                height = 38.dp,
            )
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(
                    text = stringResource(R.string.common_cancel),
                    color = colors.textSecondary,
                )
            }
        },
    )
}

@Composable
internal fun PeerWolDialog(
    uiState: LobbyUiState,
    onMacChanged: (String) -> Unit,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    val peer = uiState.pendingWolPeer ?: return
    val colors = VeloxTheme.colors
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.cardBg,
        titleContentColor = colors.textPrimary,
        textContentColor = colors.textSecondary,
        title = {
            Text(
                text = "${stringResource(R.string.device_menu_wol_dialog_title)} · ${peer.name}",
                style = VeloxTheme.typography.titleSection,
            )
        },
        text = {
            VeloxInputField(
                value = uiState.wolMacInput,
                onValueChange = onMacChanged,
                placeholder = stringResource(R.string.device_menu_wol_mac_hint),
                textStyle = VeloxTheme.typography.monoInput,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { onConfirm() }),
                modifier = Modifier.fillMaxWidth(),
            )
        },
        confirmButton = {
            VeloxPrimaryCapsuleButton(
                text = stringResource(R.string.device_menu_wol),
                enabled = uiState.wolMacInput.trim().length >= 12,
                onClick = onConfirm,
                height = 38.dp,
            )
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(
                    text = stringResource(R.string.common_cancel),
                    color = colors.textSecondary,
                )
            }
        },
    )
}
