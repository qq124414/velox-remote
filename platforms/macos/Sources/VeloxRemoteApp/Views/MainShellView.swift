import SwiftUI

struct MainShellView: View {
    @Bindable var controller: VeloxEngineController

    private var s: VeloxStrings { controller.strings }

    var body: some View {
        ZStack {
            if controller.isStreamingPresented {
                StreamWindowView(controller: controller)
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            } else {
                HStack(spacing: 0) {
                    sidebarContent
                        .frame(width: 210)

                    Rectangle()
                        .fill(VeloxColors.divider)
                        .frame(width: 0.8)
                        .ignoresSafeArea()

                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(VeloxColors.bgPrimary)
                }
                .background(VeloxColors.bgPrimary)
                .transition(.opacity)
            }

            if let toast = controller.toast {
                VStack {
                    Spacer()
                    toastBanner(toast)
                        .padding(.bottom, VeloxSpacing.xxl)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(99)
            }
        }
        .animation(VeloxMotion.drawer, value: controller.isStreamingPresented)
        .animation(VeloxMotion.snappy, value: controller.toast)
        .preferredColorScheme(controller.themeMode.preferredColorScheme)
    }

    // MARK: - Clean Single-Label Left Navigation Rail (RokBot Sand)

    private var sidebarContent: some View {
        VStack(alignment: .leading, spacing: VeloxSpacing.xl) {
            // Minimal monochrome brand header using unified Velox vector mark
            HStack(spacing: 10) {
                VeloxLogoMark(size: 28, showTile: true)
                Text("Velox")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(VeloxColors.textPrimary)
            }
            .padding(.horizontal, VeloxSpacing.lg)
            .padding(.top, VeloxSpacing.xl)

            // Four clean single-line destinations
            VStack(spacing: 4) {
                ForEach(VeloxNavigationTab.allCases) { tab in
                    sidebarTabButton(tab)
                }
            }
            .padding(.horizontal, VeloxSpacing.md)

            Spacer()

            // Minimal bottom status dot only (zero cluttered port/ID widget)
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                Rectangle()
                    .fill(VeloxColors.divider)
                    .frame(height: 0.8)

                HStack(spacing: VeloxSpacing.sm) {
                    Circle()
                        .fill(controller.isHostRunning ? VeloxColors.success : VeloxColors.textTertiary)
                        .frame(width: 8, height: 8)
                    Text(controller.isHostRunning ? s.hostReady : s.hostPaused)
                        .font(VeloxTypography.bodySecondary.weight(.medium))
                        .foregroundStyle(controller.isHostRunning ? VeloxColors.textPrimary : VeloxColors.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, VeloxSpacing.xs)
            }
            .padding(.horizontal, VeloxSpacing.lg)
            .padding(.bottom, VeloxSpacing.lg)
        }
        .background(VeloxColors.bgSidebar)
    }

    private func sidebarTabButton(_ tab: VeloxNavigationTab) -> some View {
        let selected = controller.selectedTab == tab
        return Button {
            withAnimation(VeloxMotion.snappy) {
                controller.selectedTab = tab
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.iconName)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? VeloxColors.textPrimary : VeloxColors.textSecondary)
                    .frame(width: 20)

                Text(tab.title(using: s))
                    .font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? VeloxColors.textPrimary : VeloxColors.textSecondary)

                Spacer()

                if tab == .devices && !controller.visibleDiscoveredDevices.isEmpty {
                    Text("\(controller.visibleDiscoveredDevices.count)")
                        .font(.system(size: 11, weight: .semibold))
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textSecondary)
                } else if tab == .files && controller.activeTransferCount > 0 {
                    Text("\(controller.activeTransferCount)")
                        .font(.system(size: 11, weight: .semibold))
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.blueAccent)
                }
            }
            .padding(.horizontal, VeloxSpacing.md)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .fill(selected ? VeloxColors.accentSoft : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch controller.selectedTab {
        case .remote:
            LobbyView(controller: controller)
        case .devices:
            DevicesView(controller: controller)
        case .files:
            FileTransferView(controller: controller)
        case .settings:
            SettingsView(controller: controller)
        }
    }

    private func toastBanner(_ toast: VeloxToastMessage) -> some View {
        HStack(spacing: VeloxSpacing.sm) {
            Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(toast.isError ? VeloxColors.danger : VeloxColors.success)
            Text(toast.message)
                .font(VeloxTypography.bodySecondary.weight(.medium))
                .foregroundStyle(VeloxColors.textPrimary)
        }
        .padding(.horizontal, VeloxSpacing.lg)
        .padding(.vertical, 10)
        .veloxLiquidGlass(in: Capsule())
    }
}
