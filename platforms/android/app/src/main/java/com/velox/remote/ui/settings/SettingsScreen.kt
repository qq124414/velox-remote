package com.velox.remote.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.velox.remote.R
import com.velox.remote.data.VeloxRepository
import com.velox.remote.domain.model.AppThemeMode
import com.velox.remote.domain.model.DeviceIdFormatter
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.LocalIdentity
import com.velox.remote.domain.model.PreferredCodec
import com.velox.remote.domain.model.RuntimeDiagnostics
import com.velox.remote.ui.components.VeloxCircleIconButton
import com.velox.remote.ui.components.VeloxInputField
import com.velox.remote.ui.components.VeloxSandCard
import com.velox.remote.ui.components.VeloxSecondaryCapsuleButton
import com.velox.remote.ui.components.VeloxSegmentControl
import com.velox.remote.ui.components.VeloxSegmentItem
import com.velox.remote.ui.theme.VeloxTheme
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

/**
 * Screen 4: Settings Tab built on RokBot Sand grouped cards & `VeloxSegmentControl`.
 *
 * Houses all protocol, port, IPv4/IPv6, `AMediaCodec`, `AAudio`, and `MulticastLock`
 * diagnostics cleanly away from the Lobby home screen.
 */
@Composable
fun SettingsScreen(
    repository: VeloxRepository,
    onRequestMicPermission: (onGranted: () -> Unit) -> Unit,
    modifier: Modifier = Modifier,
) {
    val prefs by repository.preferences.collectAsStateWithLifecycle()
    val identity by repository.localIdentity.collectAsStateWithLifecycle()
    val devices by repository.devices.collectAsStateWithLifecycle()
    val diagnostics by repository.diagnostics.collectAsStateWithLifecycle()

    val colors = VeloxTheme.colors
    val scope = rememberCoroutineScope()

    var deviceNameDraft by remember(prefs.deviceName) { mutableStateOf(prefs.deviceName) }
    var customPinDraft by remember(identity.verifyPin) { mutableStateOf(identity.verifyPin) }
    var relayDraft by remember(prefs.relayServerUrl) { mutableStateOf(prefs.relayServerUrl) }
    var portDraft by remember(prefs.hostListenPort) { mutableStateOf(prefs.hostListenPort.toString()) }

    val themeSystemLabel = stringResource(R.string.settings_theme_system)
    val themeLightLabel = stringResource(R.string.settings_theme_light)
    val themeDarkLabel = stringResource(R.string.settings_theme_dark)
    val themeItems = remember(themeSystemLabel, themeLightLabel, themeDarkLabel) {
        listOf(
            VeloxSegmentItem(AppThemeMode.SYSTEM.wireValue, themeSystemLabel),
            VeloxSegmentItem(AppThemeMode.LIGHT.wireValue, themeLightLabel),
            VeloxSegmentItem(AppThemeMode.DARK.wireValue, themeDarkLabel),
        )
    }

    val autoCodecLabel = stringResource(R.string.settings_codec_auto)
    val codecItems = remember(autoCodecLabel) {
        PreferredCodec.entries.map { codec ->
            VeloxSegmentItem(
                id = codec.wireValue,
                label = if (codec == PreferredCodec.AUTO) autoCodecLabel else codec.label,
            )
        }
    }

    val nativePresetLabel = stringResource(R.string.hud_preset_native)
    val presetItems = remember(nativePresetLabel) {
        DisplayPreset.entries.map { preset ->
            VeloxSegmentItem(
                id = preset.id,
                label = if (preset == DisplayPreset.NATIVE) nativePresetLabel else preset.label,
            )
        }
    }

    LaunchedEffect(Unit) {
        repository.refreshDiagnostics()
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.bgPrimary),
        contentAlignment = Alignment.TopCenter,
    ) {
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 760.dp),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            item(key = "settings_header") {
                Text(
                    text = stringResource(R.string.settings_title),
                    style = VeloxTheme.typography.titlePage,
                    color = colors.textPrimary,
                )
            }

            // 1. Identity & Security
            item(key = "sec_identity") {
                SettingsGroupCard(title = stringResource(R.string.settings_section_identity)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VeloxInputField(
                            value = deviceNameDraft,
                            onValueChange = { deviceNameDraft = it },
                            placeholder = stringResource(R.string.settings_device_name_label),
                            modifier = Modifier.weight(1f),
                        )
                        VeloxSecondaryCapsuleButton(
                            text = stringResource(R.string.common_save),
                            onClick = { scope.launch { repository.updateDeviceName(deviceNameDraft) } },
                            height = 42.dp,
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VeloxInputField(
                            value = customPinDraft,
                            onValueChange = { customPinDraft = DeviceIdFormatter.normalizePin(it) },
                            placeholder = stringResource(R.string.settings_custom_pin_label),
                            textStyle = VeloxTheme.typography.monoInput,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            modifier = Modifier.weight(1f),
                        )
                        VeloxSecondaryCapsuleButton(
                            text = stringResource(R.string.common_apply),
                            onClick = {
                                if (customPinDraft.length == DeviceIdFormatter.VERIFY_PIN_LENGTH) {
                                    scope.launch { repository.setCustomVerifyPin(customPinDraft) }
                                }
                            },
                            height = 42.dp,
                        )
                    }

                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_auto_hide_pin_title),
                        subtitle = stringResource(R.string.settings_auto_hide_pin_desc),
                        checked = prefs.autoHidePin,
                        onCheckedChange = { scope.launch { repository.updateAutoHidePin(it) } },
                    )

                    val trustedPeers = devices.filter { it.trusted }
                    if (trustedPeers.isNotEmpty()) {
                        HorizontalDivider(thickness = 0.8.dp, color = colors.divider)
                        Text(
                            text = stringResource(R.string.settings_trusted_devices_label),
                            style = VeloxTheme.typography.captionBadge,
                            color = colors.textSecondary,
                        )
                        trustedPeers.forEach { peer ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        text = peer.name,
                                        style = VeloxTheme.typography.bodyPrimary,
                                        color = colors.textPrimary,
                                    )
                                    Text(
                                        text = peer.formattedId,
                                        style = VeloxTheme.typography.bodySecondaryTabular,
                                        color = colors.textSecondary,
                                    )
                                }
                                VeloxCircleIconButton(
                                    icon = Icons.Rounded.DeleteOutline,
                                    contentDescription = stringResource(R.string.settings_revoke_trust),
                                    onClick = {
                                        scope.launch {
                                            repository.setDeviceTrusted(peer.deviceId, false)
                                        }
                                    },
                                    iconTint = colors.danger,
                                    size = 34.dp,
                                    iconSize = 16.dp,
                                )
                            }
                        }
                    }
                }
            }

            // 2. Appearance (System / Light / Dark SegmentControl)
            item(key = "sec_appearance") {
                SettingsGroupCard(title = stringResource(R.string.settings_section_appearance)) {
                    Text(
                        text = stringResource(R.string.settings_theme_label),
                        style = VeloxTheme.typography.bodySecondary,
                        color = colors.textSecondary,
                    )
                    VeloxSegmentControl(
                        items = themeItems,
                        selectedId = prefs.themeMode.wireValue,
                        onSelect = { wire ->
                            scope.launch {
                                repository.updateThemeMode(AppThemeMode.fromWire(wire))
                            }
                        },
                    )

                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_pin_telemetry_title),
                        subtitle = stringResource(R.string.settings_pin_telemetry_desc),
                        checked = prefs.pinMiniTelemetryByDefault,
                        onCheckedChange = { scope.launch { repository.updatePinMiniTelemetry(it) } },
                    )

                    SettingsSliderRow(
                        title = stringResource(R.string.settings_hud_opacity_title),
                        valueLabel = "${(prefs.hudIdleOpacity * 100f).roundToInt()}%",
                        value = prefs.hudIdleOpacity,
                        valueRange = 0.25f..1.0f,
                        onValueChange = { scope.launch { repository.updateHudIdleOpacity(it) } },
                    )
                }
            }

            // 3. Video & Decoding
            item(key = "sec_video") {
                SettingsGroupCard(title = stringResource(R.string.settings_section_video)) {
                    Text(
                        text = stringResource(R.string.settings_codec_label),
                        style = VeloxTheme.typography.bodySecondary,
                        color = colors.textSecondary,
                    )
                    VeloxSegmentControl(
                        items = codecItems,
                        selectedId = prefs.preferredCodec.wireValue,
                        onSelect = { wire ->
                            scope.launch {
                                repository.updatePreferredCodec(PreferredCodec.fromWire(wire))
                            }
                        },
                    )

                    Text(
                        text = stringResource(R.string.settings_default_preset_label),
                        style = VeloxTheme.typography.bodySecondary,
                        color = colors.textSecondary,
                    )
                    VeloxSegmentControl(
                        items = presetItems,
                        selectedId = prefs.defaultPreset.id,
                        onSelect = { id ->
                            scope.launch {
                                repository.updateDefaultPreset(DisplayPreset.fromId(id))
                            }
                        },
                    )

                    SettingsSliderRow(
                        title = stringResource(R.string.settings_max_bitrate_title),
                        valueLabel = "${prefs.maxBitrateMbps} Mbps",
                        value = prefs.maxBitrateMbps.toFloat(),
                        valueRange = 10f..500f,
                        onValueChange = {
                            scope.launch { repository.updateMaxBitrateMbps(it.roundToInt()) }
                        },
                    )

                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_default_444_title),
                        subtitle = stringResource(R.string.settings_default_444_desc),
                        checked = prefs.defaultYuv444,
                        onCheckedChange = { scope.launch { repository.updateDefaultYuv444(it) } },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_default_hdr_title),
                        subtitle = stringResource(R.string.settings_default_hdr_desc),
                        checked = prefs.defaultHdr,
                        onCheckedChange = { scope.launch { repository.updateDefaultHdr(it) } },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_auto_match_res_title),
                        subtitle = stringResource(R.string.settings_auto_match_res_desc),
                        checked = prefs.autoMatchResolution,
                        onCheckedChange = { scope.launch { repository.updateAutoMatchResolution(it) } },
                    )
                }
            }

            // 4. Network & Relay
            item(key = "sec_network") {
                SettingsGroupCard(title = stringResource(R.string.settings_section_network)) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VeloxInputField(
                            value = relayDraft,
                            onValueChange = { relayDraft = it },
                            placeholder = stringResource(R.string.settings_relay_hint),
                            modifier = Modifier.weight(1f),
                        )
                        VeloxSecondaryCapsuleButton(
                            text = stringResource(R.string.common_save),
                            onClick = { scope.launch { repository.updateRelayServerUrl(relayDraft) } },
                            height = 42.dp,
                        )
                    }

                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        VeloxInputField(
                            value = portDraft,
                            onValueChange = { portDraft = it.filter { ch -> ch in '0'..'9' }.take(5) },
                            placeholder = stringResource(R.string.settings_port_label),
                            textStyle = VeloxTheme.typography.monoInput,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            modifier = Modifier.weight(1f),
                        )
                        VeloxSecondaryCapsuleButton(
                            text = stringResource(R.string.common_apply),
                            onClick = {
                                portDraft.toIntOrNull()?.let { port ->
                                    scope.launch { repository.updateHostListenPort(port) }
                                }
                            },
                            height = 42.dp,
                        )
                    }

                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_ipv6_title),
                        subtitle = stringResource(R.string.settings_ipv6_desc),
                        checked = prefs.preferIpv6Direct,
                        onCheckedChange = { scope.launch { repository.updatePreferIpv6Direct(it) } },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_mdns_title),
                        subtitle = stringResource(R.string.settings_mdns_desc),
                        checked = prefs.enableMdnsDiscovery,
                        onCheckedChange = { scope.launch { repository.updateEnableMdnsDiscovery(it) } },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_auto_reconnect_title),
                        subtitle = stringResource(R.string.settings_auto_reconnect_desc),
                        checked = prefs.autoReconnect,
                        onCheckedChange = { scope.launch { repository.updateAutoReconnect(it) } },
                    )
                }
            }

            // 5. Touch & Trackpad Physics (live wired to vx_client_set_touch_config)
            item(key = "sec_touch_physics") {
                val tp = prefs.touchPhysics
                SettingsGroupCard(title = stringResource(R.string.settings_section_touch)) {
                    SettingsSliderRow(
                        title = stringResource(R.string.settings_touch_sensitivity),
                        valueLabel = String.format(Locale.US, "%.2fx", tp.sensitivity),
                        value = tp.sensitivity,
                        valueRange = 0.5f..3.0f,
                        onValueChange = { next ->
                            scope.launch {
                                repository.updateTouchPhysics(tp.copy(sensitivity = next))
                            }
                        },
                    )
                    SettingsSliderRow(
                        title = stringResource(R.string.settings_touch_scroll_speed),
                        valueLabel = String.format(Locale.US, "%.2fx", tp.scrollSpeed),
                        value = tp.scrollSpeed,
                        valueRange = 0.5f..3.0f,
                        onValueChange = { next ->
                            scope.launch {
                                repository.updateTouchPhysics(tp.copy(scrollSpeed = next))
                            }
                        },
                    )
                    SettingsSliderRow(
                        title = stringResource(R.string.settings_touch_inertia),
                        valueLabel = String.format(Locale.US, "%.2f", tp.inertiaDecay),
                        value = tp.inertiaDecay,
                        valueRange = 0.85f..0.98f,
                        onValueChange = { next ->
                            scope.launch {
                                repository.updateTouchPhysics(tp.copy(inertiaDecay = next))
                            }
                        },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_touch_natural_title),
                        subtitle = stringResource(R.string.settings_touch_natural_desc),
                        checked = tp.naturalScroll,
                        onCheckedChange = { next ->
                            scope.launch {
                                repository.updateTouchPhysics(tp.copy(naturalScroll = next))
                            }
                        },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_touch_tap_title),
                        subtitle = stringResource(R.string.settings_touch_tap_desc),
                        checked = tp.tapToClick,
                        onCheckedChange = { next ->
                            scope.launch {
                                repository.updateTouchPhysics(tp.copy(tapToClick = next))
                            }
                        },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_swap_cmd_ctrl_title),
                        subtitle = stringResource(R.string.settings_swap_cmd_ctrl_desc),
                        checked = prefs.autoSwapCmdCtrl,
                        onCheckedChange = { scope.launch { repository.updateAutoSwapCmdCtrl(it) } },
                    )
                    SettingsSwitchRow(
                        title = stringResource(R.string.settings_auto_pointer_lock_title),
                        subtitle = stringResource(R.string.settings_auto_pointer_lock_desc),
                        checked = prefs.autoPointerLock,
                        onCheckedChange = { scope.launch { repository.updateAutoPointerLock(it) } },
                    )
                }
            }

            // 6. System & Network Diagnostics (All technical/IP/port/NDK details live here)
            item(key = "sec_diagnostics") {
                DiagnosticsCard(
                    identity = identity,
                    diagnostics = diagnostics,
                    onRefresh = repository::refreshDiagnostics,
                    onRequestMicPermission = {
                        onRequestMicPermission { repository.refreshDiagnostics() }
                    },
                )
            }
        }
    }
}

@Composable
private fun DiagnosticsCard(
    identity: LocalIdentity,
    diagnostics: RuntimeDiagnostics,
    onRefresh: () -> Unit,
    onRequestMicPermission: () -> Unit,
) {
    val colors = VeloxTheme.colors
    VeloxSandCard {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = stringResource(R.string.settings_section_diagnostics),
                    style = VeloxTheme.typography.titleSection,
                    color = colors.textPrimary,
                )
                VeloxCircleIconButton(
                    icon = Icons.Rounded.Refresh,
                    contentDescription = stringResource(R.string.common_refresh),
                    onClick = onRefresh,
                    size = 34.dp,
                    iconSize = 16.dp,
                )
            }

            DiagnosticRow(
                label = stringResource(R.string.settings_diag_engine),
                value = stringResource(
                    if (diagnostics.nativeLibraryLoaded) R.string.settings_diag_loaded else R.string.settings_diag_unavailable,
                ),
                ok = diagnostics.nativeLibraryLoaded,
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_network),
                value = buildString {
                    append("UDP :${identity.listenPort}")
                    if (identity.localIpv4.isNotBlank()) append(" · ${identity.localIpv4}")
                    if (identity.localIpv6.isNotBlank()) append(" · IPv6")
                },
                ok = identity.localIpv4.isNotBlank() || identity.localIpv6.isNotBlank(),
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_decoder),
                value = diagnostics.activeDecoderName +
                    buildString {
                        if (diagnostics.lowLatencyDecoderSupported) append(" · Low-Latency")
                        if (diagnostics.vendorLowLatencyActive) append(" · Vendor LL")
                    },
                ok = diagnostics.lowLatencyDecoderSupported || diagnostics.hevcSupported,
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_codecs),
                value = "HEVC:${if (diagnostics.hevcSupported) "Yes" else "No"} · " +
                    "AV1:${if (diagnostics.av1Supported) "Yes" else "No"} · " +
                    "${diagnostics.decodedFrames}f (${diagnostics.droppedFrames} drop)",
                ok = diagnostics.hevcSupported || diagnostics.av1Supported,
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_display),
                value = "${diagnostics.displayMaxHz} Hz" +
                    if (diagnostics.displaySupportsSeamlessRefresh) " · Seamless" else "",
                ok = diagnostics.displayMaxHz >= 60,
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_audio),
                value = diagnostics.aaudioStatus +
                    if (diagnostics.aaudioUnderruns > 0) " · ${diagnostics.aaudioUnderruns} underruns" else "",
                ok = diagnostics.aaudioLowLatencyCapable || diagnostics.aaudioPerformanceMode == "LOW_LATENCY",
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_multicast),
                value = stringResource(
                    if (diagnostics.multicastLockHeld) R.string.settings_diag_acquired else R.string.settings_diag_released,
                ),
                ok = diagnostics.multicastLockHeld,
            )
            DiagnosticRow(
                label = stringResource(R.string.settings_diag_pip),
                value = stringResource(
                    if (diagnostics.pipSupported) R.string.settings_diag_supported else R.string.settings_diag_unsupported,
                ),
                ok = diagnostics.pipSupported,
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                DiagnosticRow(
                    label = stringResource(R.string.settings_diag_mic),
                    value = stringResource(
                        if (diagnostics.micPermissionGranted) R.string.settings_diag_granted else R.string.settings_diag_not_granted,
                    ),
                    ok = diagnostics.micPermissionGranted,
                    modifier = Modifier.weight(1f),
                )
                if (!diagnostics.micPermissionGranted) {
                    Spacer(modifier = Modifier.width(8.dp))
                    VeloxSecondaryCapsuleButton(
                        text = stringResource(R.string.common_grant),
                        onClick = onRequestMicPermission,
                        height = 32.dp,
                    )
                }
            }
        }
    }
}

@Composable
private fun DiagnosticRow(
    label: String,
    value: String,
    ok: Boolean,
    modifier: Modifier = Modifier,
) {
    val colors = VeloxTheme.colors
    Row(
        modifier = modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = if (ok) Icons.Rounded.CheckCircle else Icons.Rounded.WarningAmber,
            contentDescription = null,
            tint = if (ok) colors.success else colors.warning,
            modifier = Modifier.size(16.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = label,
                style = VeloxTheme.typography.bodySecondary,
                color = colors.textSecondary,
            )
            Text(
                text = value,
                style = VeloxTheme.typography.monoTelemetry,
                color = colors.textPrimary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun SettingsGroupCard(
    title: String,
    content: @Composable () -> Unit,
) {
    val colors = VeloxTheme.colors
    VeloxSandCard {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(
                text = title,
                style = VeloxTheme.typography.titleSection,
                color = colors.textPrimary,
            )
            content()
        }
    }
}

@Composable
private fun SettingsSwitchRow(
    title: String,
    subtitle: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val colors = VeloxTheme.colors
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .padding(end = 12.dp),
        ) {
            Text(
                text = title,
                style = VeloxTheme.typography.bodyPrimary,
                color = colors.textPrimary,
            )
            Text(
                text = subtitle,
                style = VeloxTheme.typography.bodySecondary,
                color = colors.textSecondary,
            )
        }
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = Color.White,
                checkedTrackColor = colors.blueAccent,
                uncheckedThumbColor = colors.textSecondary,
                uncheckedTrackColor = colors.inputBg,
                uncheckedBorderColor = colors.cardBorder,
            ),
        )
    }
}

@Composable
private fun SettingsSliderRow(
    title: String,
    valueLabel: String,
    value: Float,
    valueRange: ClosedFloatingPointRange<Float>,
    onValueChange: (Float) -> Unit,
) {
    val colors = VeloxTheme.colors
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = title,
                style = VeloxTheme.typography.bodyPrimary,
                color = colors.textPrimary,
            )
            Text(
                text = valueLabel,
                style = VeloxTheme.typography.monoTelemetry,
                color = colors.textSecondary,
            )
        }
        Slider(
            value = value.coerceIn(valueRange.start, valueRange.endInclusive),
            onValueChange = onValueChange,
            valueRange = valueRange,
            colors = SliderDefaults.colors(
                thumbColor = colors.accent,
                activeTrackColor = colors.blueAccent,
                inactiveTrackColor = colors.inputBg,
            ),
        )
    }
}
