package com.velox.remote.ui.navigation

import androidx.annotation.StringRes
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.windowsizeclass.WindowSizeClass
import androidx.compose.material3.windowsizeclass.WindowWidthSizeClass
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.velox.remote.AppContainer
import com.velox.remote.R
import com.velox.remote.domain.model.LocalIdentity
import com.velox.remote.domain.model.VeloxEvent
import com.velox.remote.ui.components.VeloxLogoMark
import com.velox.remote.ui.files.FileTransferScreen
import com.velox.remote.ui.lobby.DevicesScreen
import com.velox.remote.ui.lobby.LobbyScreen
import com.velox.remote.ui.lobby.LobbyViewModel
import com.velox.remote.ui.settings.SettingsScreen
import com.velox.remote.ui.stream.StreamScreen
import com.velox.remote.ui.stream.StreamViewModel
import com.velox.remote.ui.theme.VeloxRadius
import com.velox.remote.ui.theme.VeloxTheme

private enum class TopDestination(
    val route: String,
    @StringRes val labelRes: Int,
    val icon: ImageVector,
) {
    REMOTE("lobby", R.string.nav_remote, Icons.Rounded.DesktopWindows),
    DEVICES("devices", R.string.nav_devices, Icons.Rounded.Devices),
    FILES("files", R.string.nav_files, Icons.Rounded.FolderOpen),
    SETTINGS("settings", R.string.nav_settings, Icons.Rounded.Settings),
}

/**
 * Adaptive Sand Material 3 navigation shell:
 * - Compact (`< 600dp`): Bottom `NavigationBar`
 * - Medium (`600..839dp`): Collapsed Left `NavigationRail`
 * - Expanded (`>= 840dp`): Calm expanded left sidebar with single-language items & subtle host dot
 * - Full-bleed transition to [StreamScreen] while connecting or streaming.
 */
@Composable
fun VeloxNavShell(
    appContainer: AppContainer,
    windowSizeClass: WindowSizeClass,
    isInPictureInPictureMode: Boolean,
    onStreamingActiveChanged: (Boolean) -> Unit,
    onLobbyActiveChanged: (Boolean) -> Unit,
    onEnterPip: () -> Unit,
    onRequestMicPermission: (onGranted: () -> Unit) -> Unit,
) {
    val repository = appContainer.repository
    val telemetry by repository.telemetry.collectAsStateWithLifecycle()
    val identity by repository.localIdentity.collectAsStateWithLifecycle()
    val isStreaming = telemetry.connectionState.isActiveOrConnecting

    val context = LocalContext.current
    val navController = rememberNavController()
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route ?: TopDestination.REMOTE.route

    val snackbarHostState = remember { SnackbarHostState() }

    val lobbyViewModel: LobbyViewModel = viewModel(
        factory = LobbyViewModel.Factory(repository, appContainer.connectPeerUseCase),
    )
    val streamViewModel: StreamViewModel = viewModel(
        factory = StreamViewModel.Factory(repository, appContainer.configureDisplayUseCase),
    )

    LaunchedEffect(isStreaming) {
        onStreamingActiveChanged(isStreaming)
    }

    LaunchedEffect(isStreaming, currentRoute) {
        val discoveryRoute = currentRoute == TopDestination.REMOTE.route ||
            currentRoute == TopDestination.DEVICES.route
        onLobbyActiveChanged(!isStreaming && discoveryRoute)
    }

    LaunchedEffect(repository, context) {
        repository.events.collect { event ->
            val msg = when (event) {
                is VeloxEvent.Error -> event.message
                is VeloxEvent.Info -> event.message
                is VeloxEvent.FileReceived -> if (event.blake3Ok) {
                    context.getString(R.string.event_file_received_verified, event.filename)
                } else {
                    context.getString(R.string.event_file_received, event.filename)
                }
                is VeloxEvent.FileSent -> if (event.blake3Ok) {
                    context.getString(R.string.event_file_sent_verified, event.filename)
                } else {
                    context.getString(R.string.event_file_sent, event.filename)
                }
                is VeloxEvent.ClipboardReceived ->
                    context.getString(R.string.event_clipboard_updated)
                is VeloxEvent.ClipboardImageReceived ->
                    context.getString(R.string.event_clipboard_image_updated)
                is VeloxEvent.ClipboardFilesReceived ->
                    context.getString(R.string.event_clipboard_files_updated)
                is VeloxEvent.ConnectionChanged -> null
                is VeloxEvent.RumbleRequested -> null
            }
            if (!msg.isNullOrBlank()) {
                snackbarHostState.showSnackbar(
                    message = msg,
                    duration = SnackbarDuration.Short,
                )
            }
        }
    }

    if (isStreaming) {
        Box(modifier = Modifier.fillMaxSize()) {
            StreamScreen(
                viewModel = streamViewModel,
                isInPictureInPictureMode = isInPictureInPictureMode,
                onEnterPip = onEnterPip,
                onRequestMicPermission = onRequestMicPermission,
            )
            if (!isInPictureInPictureMode) {
                SnackbarHost(
                    hostState = snackbarHostState,
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .windowInsetsPadding(WindowInsets.safeDrawing)
                        .padding(bottom = 16.dp),
                ) { data ->
                    VeloxSnackbar(data.visuals.message)
                }
            }
        }
        return
    }

    val navigateTo: (String) -> Unit = { route ->
        if (route != currentRoute) {
            navController.navigate(route) {
                popUpTo(navController.graph.findStartDestination().id) {
                    saveState = true
                }
                launchSingleTop = true
                restoreState = true
            }
        }
    }

    val colors = VeloxTheme.colors
    val widthClass = windowSizeClass.widthSizeClass

    Scaffold(
        containerColor = colors.bgPrimary,
        contentWindowInsets = WindowInsets.safeDrawing,
        snackbarHost = {
            SnackbarHost(hostState = snackbarHostState) { data ->
                VeloxSnackbar(data.visuals.message)
            }
        },
        bottomBar = {
            if (widthClass == WindowWidthSizeClass.Compact) {
                Column {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(0.8.dp)
                            .background(colors.divider),
                    )
                    NavigationBar(
                        containerColor = colors.bgSidebar,
                        tonalElevation = 0.dp,
                    ) {
                        TopDestination.entries.forEach { dest ->
                            val selected = currentRoute == dest.route
                            val label = stringResource(dest.labelRes)
                            NavigationBarItem(
                                selected = selected,
                                onClick = { navigateTo(dest.route) },
                                icon = {
                                    Icon(
                                        imageVector = dest.icon,
                                        contentDescription = label,
                                    )
                                },
                                label = {
                                    Text(
                                        text = label,
                                        style = VeloxTheme.typography.captionBadge,
                                    )
                                },
                                colors = NavigationBarItemDefaults.colors(
                                    selectedIconColor = colors.textPrimary,
                                    selectedTextColor = colors.textPrimary,
                                    unselectedIconColor = colors.textSecondary,
                                    unselectedTextColor = colors.textSecondary,
                                    indicatorColor = colors.accentSoft,
                                ),
                            )
                        }
                    }
                }
            }
        },
    ) { innerPadding ->
        Row(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when (widthClass) {
                WindowWidthSizeClass.Medium -> {
                    NavigationRail(
                        containerColor = colors.bgSidebar,
                        modifier = Modifier.fillMaxHeight(),
                    ) {
                        Spacer(modifier = Modifier.height(14.dp))
                        VeloxBrandMark()
                        Spacer(modifier = Modifier.height(22.dp))
                        TopDestination.entries.forEach { dest ->
                            val selected = currentRoute == dest.route
                            val label = stringResource(dest.labelRes)
                            NavigationRailItem(
                                selected = selected,
                                onClick = { navigateTo(dest.route) },
                                icon = { Icon(dest.icon, contentDescription = label) },
                                label = {
                                    Text(
                                        text = label,
                                        style = VeloxTheme.typography.captionBadge,
                                    )
                                },
                                colors = NavigationRailItemDefaults.colors(
                                    selectedIconColor = colors.textPrimary,
                                    selectedTextColor = colors.textPrimary,
                                    unselectedIconColor = colors.textSecondary,
                                    unselectedTextColor = colors.textSecondary,
                                    indicatorColor = colors.accentSoft,
                                ),
                            )
                        }
                    }
                    VerticalDivider(thickness = 0.8.dp, color = colors.divider)
                }

                WindowWidthSizeClass.Expanded -> {
                    ExpandedNavigationSidebar(
                        currentRoute = currentRoute,
                        identity = identity,
                        onSelectRoute = navigateTo,
                    )
                    VerticalDivider(thickness = 0.8.dp, color = colors.divider)
                }

                else -> Unit
            }

            NavHost(
                navController = navController,
                startDestination = TopDestination.REMOTE.route,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            ) {
                composable(TopDestination.REMOTE.route) {
                    LobbyScreen(
                        viewModel = lobbyViewModel,
                        widthSizeClass = widthClass,
                        onNavigateToFiles = { navigateTo(TopDestination.FILES.route) },
                    )
                }
                composable(TopDestination.DEVICES.route) {
                    DevicesScreen(
                        viewModel = lobbyViewModel,
                        widthSizeClass = widthClass,
                        onNavigateToFiles = { navigateTo(TopDestination.FILES.route) },
                    )
                }
                composable(TopDestination.FILES.route) {
                    FileTransferScreen(
                        repository = repository,
                        widthSizeClass = widthClass,
                    )
                }
                composable(TopDestination.SETTINGS.route) {
                    SettingsScreen(
                        repository = repository,
                        onRequestMicPermission = onRequestMicPermission,
                    )
                }
            }
        }
    }
}

@Composable
private fun ExpandedNavigationSidebar(
    currentRoute: String,
    identity: LocalIdentity,
    onSelectRoute: (String) -> Unit,
) {
    val colors = VeloxTheme.colors
    Column(
        modifier = Modifier
            .width(216.dp)
            .fillMaxHeight()
            .background(colors.bgSidebar)
            .padding(horizontal = 14.dp, vertical = 18.dp),
        verticalArrangement = Arrangement.SpaceBetween,
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(horizontal = 8.dp, vertical = 6.dp),
            ) {
                VeloxBrandMark()
                Spacer(modifier = Modifier.width(10.dp))
                Text(
                    text = stringResource(R.string.app_name),
                    style = VeloxTheme.typography.titleSection,
                    fontWeight = FontWeight.Bold,
                    color = colors.textPrimary,
                )
            }

            Spacer(modifier = Modifier.height(12.dp))

            TopDestination.entries.forEach { dest ->
                val selected = currentRoute == dest.route
                val label = stringResource(dest.labelRes)
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(VeloxRadius.sm))
                        .background(if (selected) colors.accentSoft else Color.Transparent)
                        .clickable { onSelectRoute(dest.route) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Icon(
                        imageVector = dest.icon,
                        contentDescription = label,
                        tint = if (selected) colors.textPrimary else colors.textSecondary,
                        modifier = Modifier.size(19.dp),
                    )
                    Text(
                        text = label,
                        style = VeloxTheme.typography.bodyPrimary,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (selected) colors.textPrimary else colors.textSecondary,
                    )
                }
            }
        }

        // Minimal bottom status indicator (no cluttered port/ID box)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .clip(CircleShape)
                    .background(if (identity.hostRunning) colors.success else colors.textTertiary),
            )
            Text(
                text = stringResource(
                    if (identity.hostRunning) R.string.sidebar_host_ready else R.string.sidebar_host_standby,
                ),
                style = VeloxTheme.typography.bodySecondary,
                color = colors.textSecondary,
            )
        }
    }
}

@Composable
private fun VeloxBrandMark() {
    VeloxLogoMark(size = 32.dp, showTile = true)
}

@Composable
private fun VeloxSnackbar(message: String) {
    val colors = VeloxTheme.colors
    Snackbar(
        containerColor = colors.cardBg,
        contentColor = colors.textPrimary,
        shape = RoundedCornerShape(VeloxRadius.input),
    ) {
        Text(
            text = message,
            style = VeloxTheme.typography.bodyPrimary,
            color = colors.textPrimary,
        )
    }
}
