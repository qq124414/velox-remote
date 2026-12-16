package com.velox.remote.data

import android.content.Context
import android.os.Build
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.velox.remote.domain.model.AppThemeMode
import com.velox.remote.domain.model.DisplayPreset
import com.velox.remote.domain.model.PreferredCodec
import com.velox.remote.domain.model.TouchPhysicsConfig
import com.velox.remote.domain.model.UserPreferences
import java.io.IOException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.map

private val Context.veloxDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "velox_remote_prefs",
)

/**
 * AndroidX DataStore Preferences persistence for appearance, video/codec defaults,
 * network/relay endpoints, and mobile touch physics configuration.
 */
class PreferencesStore(
    private val context: Context,
) {
    private object Keys {
        val DEVICE_NAME = stringPreferencesKey("device_name")
        val AUTO_HIDE_PIN = booleanPreferencesKey("auto_hide_pin")
        val THEME_MODE = stringPreferencesKey("theme_mode")
        val PIN_MINI_TELEMETRY = booleanPreferencesKey("pin_mini_telemetry")
        val HUD_IDLE_OPACITY = floatPreferencesKey("hud_idle_opacity")
        val PREFERRED_CODEC = stringPreferencesKey("preferred_codec")
        val DEFAULT_PRESET = stringPreferencesKey("default_preset")
        val MAX_BITRATE_MBPS = intPreferencesKey("max_bitrate_mbps")
        val DEFAULT_YUV444 = booleanPreferencesKey("default_yuv444")
        val DEFAULT_HDR = booleanPreferencesKey("default_hdr")
        val HOST_LISTEN_PORT = intPreferencesKey("host_listen_port")
        val RELAY_SERVER_URL = stringPreferencesKey("relay_server_url")
        val PREFER_IPV6_DIRECT = booleanPreferencesKey("prefer_ipv6_direct")
        val ENABLE_MDNS_DISCOVERY = booleanPreferencesKey("enable_mdns_discovery")
        val AUTO_SWAP_CMD_CTRL = booleanPreferencesKey("auto_swap_cmd_ctrl")
        val AUTO_MATCH_RESOLUTION = booleanPreferencesKey("auto_match_resolution")
        val AUTO_RECONNECT = booleanPreferencesKey("auto_reconnect")
        val AUTO_POINTER_LOCK = booleanPreferencesKey("auto_pointer_lock")
        val TOUCH_SENSITIVITY = floatPreferencesKey("touch_sensitivity")
        val TOUCH_SCROLL_SPEED = floatPreferencesKey("touch_scroll_speed")
        val TOUCH_INERTIA_DECAY = floatPreferencesKey("touch_inertia_decay")
        val TOUCH_NATURAL_SCROLL = booleanPreferencesKey("touch_natural_scroll")
        val TOUCH_TAP_TO_CLICK = booleanPreferencesKey("touch_tap_to_click")
        val RECEIVE_DIR_PATH = stringPreferencesKey("receive_dir_path")
    }

    private val defaultDeviceName: String
        get() {
            val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
            val model = Build.MODEL?.trim().orEmpty()
            return when {
                model.isBlank() -> "Android Device"
                manufacturer.isNotBlank() && !model.startsWith(manufacturer, ignoreCase = true) ->
                    "${manufacturer.replaceFirstChar { it.uppercaseChar() }} $model"
                else -> model
            }
        }

    val preferencesFlow: Flow<UserPreferences> = context.veloxDataStore.data
        .catch { cause ->
            if (cause is IOException) {
                emit(emptyPreferences())
            } else {
                throw cause
            }
        }
        .map { prefs ->
            UserPreferences(
                deviceName = prefs[Keys.DEVICE_NAME]?.takeIf { it.isNotBlank() } ?: defaultDeviceName,
                autoHidePin = prefs[Keys.AUTO_HIDE_PIN] ?: false,
                themeMode = AppThemeMode.fromWire(prefs[Keys.THEME_MODE]),
                pinMiniTelemetryByDefault = prefs[Keys.PIN_MINI_TELEMETRY] ?: false,
                hudIdleOpacity = (prefs[Keys.HUD_IDLE_OPACITY] ?: 0.55f).coerceIn(0.25f, 1.0f),
                preferredCodec = PreferredCodec.fromWire(prefs[Keys.PREFERRED_CODEC]),
                defaultPreset = DisplayPreset.fromId(prefs[Keys.DEFAULT_PRESET]),
                maxBitrateMbps = (prefs[Keys.MAX_BITRATE_MBPS] ?: 120).coerceIn(10, 500),
                defaultYuv444 = prefs[Keys.DEFAULT_YUV444] ?: false,
                defaultHdr = prefs[Keys.DEFAULT_HDR] ?: false,
                hostListenPort = (prefs[Keys.HOST_LISTEN_PORT] ?: 47989).coerceIn(1024, 65535),
                relayServerUrl = prefs[Keys.RELAY_SERVER_URL].orEmpty(),
                preferIpv6Direct = prefs[Keys.PREFER_IPV6_DIRECT] ?: true,
                enableMdnsDiscovery = prefs[Keys.ENABLE_MDNS_DISCOVERY] ?: true,
                autoSwapCmdCtrl = prefs[Keys.AUTO_SWAP_CMD_CTRL] ?: true,
                autoMatchResolution = prefs[Keys.AUTO_MATCH_RESOLUTION] ?: false,
                autoReconnect = prefs[Keys.AUTO_RECONNECT] ?: true,
                autoPointerLock = prefs[Keys.AUTO_POINTER_LOCK] ?: true,
                touchPhysics = TouchPhysicsConfig(
                    sensitivity = (prefs[Keys.TOUCH_SENSITIVITY] ?: 1.0f).coerceIn(0.5f, 3.0f),
                    scrollSpeed = (prefs[Keys.TOUCH_SCROLL_SPEED] ?: 1.0f).coerceIn(0.5f, 3.0f),
                    inertiaDecay = (prefs[Keys.TOUCH_INERTIA_DECAY] ?: 0.93f).coerceIn(0.85f, 0.98f),
                    naturalScroll = prefs[Keys.TOUCH_NATURAL_SCROLL] ?: true,
                    tapToClick = prefs[Keys.TOUCH_TAP_TO_CLICK] ?: true,
                ),
            )
        }

    val receiveDirFlow: Flow<String?> = context.veloxDataStore.data
        .catch { cause ->
            if (cause is IOException) emit(emptyPreferences()) else throw cause
        }
        .map { it[Keys.RECEIVE_DIR_PATH] }

    suspend fun setDeviceName(name: String) {
        context.veloxDataStore.edit { it[Keys.DEVICE_NAME] = name.trim() }
    }

    suspend fun setAutoHidePin(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.AUTO_HIDE_PIN] = enabled }
    }

    suspend fun setThemeMode(mode: AppThemeMode) {
        context.veloxDataStore.edit { it[Keys.THEME_MODE] = mode.wireValue }
    }

    suspend fun setPinMiniTelemetry(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.PIN_MINI_TELEMETRY] = enabled }
    }

    suspend fun setHudIdleOpacity(opacity: Float) {
        context.veloxDataStore.edit { it[Keys.HUD_IDLE_OPACITY] = opacity.coerceIn(0.25f, 1.0f) }
    }

    suspend fun setPreferredCodec(codec: PreferredCodec) {
        context.veloxDataStore.edit { it[Keys.PREFERRED_CODEC] = codec.wireValue }
    }

    suspend fun setDefaultPreset(preset: DisplayPreset) {
        context.veloxDataStore.edit { it[Keys.DEFAULT_PRESET] = preset.id }
    }

    suspend fun setMaxBitrateMbps(mbps: Int) {
        context.veloxDataStore.edit { it[Keys.MAX_BITRATE_MBPS] = mbps.coerceIn(10, 500) }
    }

    suspend fun setDefaultYuv444(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.DEFAULT_YUV444] = enabled }
    }

    suspend fun setDefaultHdr(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.DEFAULT_HDR] = enabled }
    }

    suspend fun setHostListenPort(port: Int) {
        context.veloxDataStore.edit { it[Keys.HOST_LISTEN_PORT] = port.coerceIn(1024, 65535) }
    }

    suspend fun setRelayServerUrl(url: String) {
        context.veloxDataStore.edit { it[Keys.RELAY_SERVER_URL] = url.trim() }
    }

    suspend fun setPreferIpv6Direct(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.PREFER_IPV6_DIRECT] = enabled }
    }

    suspend fun setEnableMdnsDiscovery(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.ENABLE_MDNS_DISCOVERY] = enabled }
    }

    suspend fun setAutoSwapCmdCtrl(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.AUTO_SWAP_CMD_CTRL] = enabled }
    }

    suspend fun setAutoMatchResolution(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.AUTO_MATCH_RESOLUTION] = enabled }
    }

    suspend fun setAutoReconnect(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.AUTO_RECONNECT] = enabled }
    }

    suspend fun setAutoPointerLock(enabled: Boolean) {
        context.veloxDataStore.edit { it[Keys.AUTO_POINTER_LOCK] = enabled }
    }

    suspend fun setTouchPhysics(config: TouchPhysicsConfig) {
        context.veloxDataStore.edit { prefs ->
            prefs[Keys.TOUCH_SENSITIVITY] = config.sensitivity.coerceIn(0.5f, 3.0f)
            prefs[Keys.TOUCH_SCROLL_SPEED] = config.scrollSpeed.coerceIn(0.5f, 3.0f)
            prefs[Keys.TOUCH_INERTIA_DECAY] = config.inertiaDecay.coerceIn(0.85f, 0.98f)
            prefs[Keys.TOUCH_NATURAL_SCROLL] = config.naturalScroll
            prefs[Keys.TOUCH_TAP_TO_CLICK] = config.tapToClick
        }
    }

    suspend fun setReceiveDirPath(path: String) {
        context.veloxDataStore.edit { it[Keys.RECEIVE_DIR_PATH] = path }
    }
}
