package com.velox.remote.ui.lobby

import android.content.ClipData
import android.content.ClipboardManager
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Computer
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.LaptopMac
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PhoneAndroid
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.R
import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.PeerDevice
import com.velox.remote.domain.model.PeerOs
import com.velox.remote.domain.model.RouteType
import com.velox.remote.ui.components.VeloxBadgeTone
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxEmptyStateCard
import com.velox.remote.ui.components.VeloxPrimaryCapsuleButton
import com.velox.remote.ui.components.VeloxSandCard
import com.velox.remote.ui.components.VeloxSegmentControl
import com.velox.remote.ui.components.VeloxSegmentItem
import com.velox.remote.ui.components.VeloxStatusBadge
import com.velox.remote.ui.theme.VeloxMotion
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme

/**
 * Screen 2: Devices (`设备列表` / `Devices`) matching `docs/DESIGN_SYSTEM.md` §4.3.
 *
 * - Filterable via `VeloxSegmentControl` (`All` / `Local` / `Trusted`).
 * - Responsive `VeloxSandCard` grid displaying at most 1 restrained soft `VeloxStatusBadge`
 *   and plain-text capability metadata (zero rainbow badge clutter).
 */
@Composable
fun DevicesScreen(
    viewModel: LobbyViewModel,
    widthSizeClass: WindowWidthSizeClass,
    onNavigateToFiles: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()
    val devices by viewModel.devices.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val colors = VeloxTheme.colors
    val wolSentMsg = stringResource(R.string.device_menu_wol_sent)
    val isCompact = widthSizeClass == WindowWidthSizeClass.Compact

    var selectedFilter by remember { mutableStateOf("all") }

    val allLabel = stringResource(R.string.devices_filter_all)
    val lanLabel = stringResource(R.string.devices_filter_lan)
    val trustedLabel = stringResource(R.string.devices_filter_trusted)
    val filterItems = remember(allLabel, lanLabel, trustedLabel) {
        listOf(
            VeloxSegmentItem("all", allLabel),
            VeloxSegmentItem("lan", lanLabel),
            VeloxSegmentItem("trusted", trustedLabel),
        )
    }

    val filteredDevices = remember(devices, selectedFilter) {
        when (selectedFilter) {
            "lan" -> devices.filter { it.routeHint == RouteType.LAN }
            "trusted" -> devices.filter { it.trusted }
            else -> devices
        }
    }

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
        item(span = { GridItemSpan(maxLineSpan) }, key = "devices_page_header") {
            Text(
                text = stringResource(R.string.nav_devices),
                style = VeloxTheme.typography.titlePage,
                color = colors.textPrimary,
            )
        }

        item(span = { GridItemSpan(maxLineSpan) }, key = "devices_filter_bar") {
            VeloxSegmentControl(
                items = filterItems,
                selectedId = selectedFilter,
                onSelect = { selectedFilter = it },
            )
        }

        if (filteredDevices.isEmpty()) {
            item(span = { GridItemSpan(maxLineSpan) }, key = "devices_list_empty") {
                VeloxEmptyStateCard(
                    icon = Icons.Rounded.Devices,
                    title = stringResource(R.string.lobby_empty_title),
                    subtitle = stringResource(R.string.lobby_empty_subtitle),
                )
            }
        } else {
            items(
                items = filteredDevices,
                key = { it.deviceId.ifBlank { it.primaryAddress } },
            ) { peer ->
                DeviceListSandCard(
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

    PeerPasscodeDialog(
        uiState = uiState,
        onPinChanged = viewModel::onPendingPeerPinChanged,
        onConfirm = viewModel::onConfirmPeerPinConnect,
        onDismiss = viewModel::onDismissPeerPinSheet,
    )

    PeerWolDialog(
        uiState = uiState,
        onMacChanged = viewModel::onWolMacInputChanged,
        onConfirm = { viewModel.onConfirmWolSend(wolSentMsg) },
        onDismiss = viewModel::onDismissWolDialog,
    )
}

@Composable
private fun DeviceListSandCard(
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

    val capabilityHint = remember(peer.capabilities) {
        val cap = peer.capabilities
        val res = when {
            cap.maxWidth >= 3840 -> "4K"
            cap.maxWidth >= 2560 -> "2K"
            else -> "1080P"
        }
        "$res · ${cap.maxHz}Hz"
    }

    val (badgeText, badgeTone) = when {
        peer.trusted -> stringResource(R.string.lobby_badge_trusted) to VeloxBadgeTone.INFO
        peer.routeHint == RouteType.LAN -> stringResource(R.string.devices_badge_lan) to VeloxBadgeTone.SUCCESS
        peer.routeHint == RouteType.IPV6 -> stringResource(R.string.devices_badge_ipv6) to VeloxBadgeTone.INFO
        peer.routeHint == RouteType.P2P -> stringResource(R.string.devices_badge_p2p) to VeloxBadgeTone.NEUTRAL
        else -> stringResource(R.string.devices_badge_relay) to VeloxBadgeTone.WARNING
    }

    VeloxSandCard(
        onClick = onConnect,
        contentPadding = PaddingValues(16.dp),
        modifier = modifier,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(RoundedCornerShape(VeloxRadius.input))
                        .background(colors.inputBg),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = deviceOsIcon(peer.os),
                        contentDescription = peer.os.displayLabel,
                        tint = colors.textPrimary,
                        modifier = Modifier.size(19.dp),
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
                        text = "${peer.formattedId}  ·  $capabilityHint",
                        style = VeloxTheme.typography.bodySecondaryTabular,
                        color = colors.textSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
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
                    height = 36.dp,
                    modifier = Modifier.weight(1f),
                )
                VeloxCircleIconButton(
                    icon = Icons.Rounded.FolderOpen,
                    contentDescription = stringResource(R.string.lobby_action_files),
                    onClick = onOpenFiles,
                    size = 36.dp,
                )
                Box {
                    VeloxCircleIconButton(
                        icon = Icons.Rounded.MoreHoriz,
                        contentDescription = stringResource(R.string.lobby_action_more),
                        onClick = { menuExpanded = true },
                        size = 36.dp,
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

private fun deviceOsIcon(os: PeerOs): ImageVector = when (os) {
    PeerOs.MACOS -> Icons.Rounded.LaptopMac
    PeerOs.WINDOWS -> Icons.Rounded.DesktopWindows
    PeerOs.ANDROID, PeerOs.HARMONYOS -> Icons.Rounded.PhoneAndroid
    PeerOs.LINUX, PeerOs.UNKNOWN -> Icons.Rounded.Computer
}
