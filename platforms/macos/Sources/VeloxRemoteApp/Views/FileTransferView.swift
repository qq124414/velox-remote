import CVeloxCore
import SwiftUI
import UniformTypeIdentifiers

/// Screen 4: Bidirectional Dual-Pane Remote File Manager (`文件传输`, `DESIGN_SYSTEM.md §7.1`).
/// Side-by-side SandCards (`本机文件` | `远程文件`) with clickable breadcrumbs, single-file & recursive folder
/// upload/download (`vx_sync_push_path` / `vx_sync_pull_path`), and collapsible bottom Transfer Queue drawer.
struct FileTransferView: View {
    @Bindable var controller: VeloxEngineController

    @ViewState private var localCurrentPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    @ViewState private var localEntries: [VeloxFileEntry] = []
    @ViewState private var isRemoteDropTargeted = false
    @ViewState private var isQueueExpanded = false

    private var s: VeloxStrings { controller.strings }

    private var activeTransfersCount: Int {
        controller.transfers.filter { $0.state.isActive }.count
    }

    private var aggregateThroughputMbps: Float {
        controller.transfers
            .filter { $0.state == .running }
            .reduce(0) { $0 + $1.mbps }
    }

    var body: some View {
        VStack(spacing: VeloxSpacing.lg) {
            // Top Page Header
            HStack(alignment: .center) {
                Text(s.navFiles)
                    .font(VeloxTypography.titlePage.weight(.bold))
                    .foregroundStyle(VeloxColors.textPrimary)

                Spacer()

                if controller.telemetry.connectionState.isConnected {
                    VeloxStatusBadge(
                        text: "\(s.connectedSession) · \(controller.activePeerName)",
                        tone: .success
                    )
                } else {
                    VeloxStatusBadge(text: s.connectHintBadge, tone: .neutral)
                }
            }

            // Dual-Pane Sand Browser (`本机文件` | `远程文件`)
            HStack(alignment: .top, spacing: VeloxSpacing.lg) {
                localFilesPane
                remoteFilesPane
            }
            .frame(maxHeight: .infinity)

            // Collapsible Bottom Transfer Queue Drawer (`vx_sync_poll_transfers_json`)
            transferQueueDrawer
        }
        .padding(.horizontal, VeloxSpacing.xxl)
        .padding(.vertical, VeloxSpacing.xl)
        .background(VeloxColors.bgPrimary)
        .onAppear {
            reloadLocalDirectory()
            if controller.telemetry.connectionState.isConnected {
                controller.requestRemoteDirectory(controller.remoteListing.path)
            }
        }
        .onChange(of: controller.telemetry.connectionState.isConnected) { _, connected in
            if connected {
                controller.requestRemoteDirectory("")
            }
        }
        .onChange(of: activeTransfersCount) { oldCount, newCount in
            if newCount > oldCount && !isQueueExpanded {
                withAnimation(VeloxMotion.drawer) {
                    isQueueExpanded = true
                }
            }
        }
    }

    // MARK: - Left Pane: Local Files (`本机文件`)

    private var localFilesPane: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.lg) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                HStack(spacing: VeloxSpacing.sm) {
                    Text(s.filesPaneLocal)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)

                    Spacer()

                    Button(s.chooseFilesButton) {
                        controller.pickAndSendFiles(remoteSaveDir: controller.remoteListing.path)
                    }
                    .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                }

                // Breadcrumb bar
                breadcrumbBar(
                    path: localCurrentPath,
                    canGoUp: localCurrentPath != "/",
                    onParent: {
                        let parent = (localCurrentPath as NSString).deletingLastPathComponent
                        localCurrentPath = parent.isEmpty ? "/" : parent
                        reloadLocalDirectory()
                    },
                    onSelectPath: { selected in
                        localCurrentPath = selected
                        reloadLocalDirectory()
                    },
                    onRefresh: {
                        reloadLocalDirectory()
                    }
                )

                // Hairline file & folder rows
                if localEntries.isEmpty {
                    emptyFolderView
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(localEntries.enumerated()), id: \.element.id) { index, entry in
                                fileRow(
                                    entry: entry,
                                    actionIcon: "arrow.up",
                                    actionHelp: s.filesActionUpload,
                                    actionDisabled: !controller.telemetry.connectionState.isConnected,
                                    onTapRow: {
                                        if entry.isDir {
                                            localCurrentPath = entry.path
                                            reloadLocalDirectory()
                                        }
                                    },
                                    onAction: {
                                        controller.pushLocalPath(
                                            entry.path,
                                            remoteSaveDir: controller.remoteListing.path
                                        )
                                    }
                                )
                                if index < localEntries.count - 1 {
                                    Rectangle()
                                        .fill(VeloxColors.divider)
                                        .frame(height: 0.8)
                                        .padding(.leading, 36)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Pane: Remote Files (`远程文件`)

    private var remoteFilesPane: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: VeloxSpacing.lg) {
            VStack(alignment: .leading, spacing: VeloxSpacing.md) {
                HStack(spacing: VeloxSpacing.sm) {
                    Text(s.filesPaneRemote)
                        .font(VeloxTypography.titleSection)
                        .foregroundStyle(VeloxColors.textPrimary)

                    Spacer()

                    Button(s.changeFolder) {
                        controller.chooseReceiveDirectory()
                    }
                    .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                    .help("\(s.receiveFolderLabel): \(controller.receiveDirectoryPath)")

                    Button(s.openFolder) {
                        controller.openReceiveDirectory()
                    }
                    .buttonStyle(VeloxSecondaryCapsuleButtonStyle(compact: true))
                }

                if !controller.telemetry.connectionState.isConnected {
                    Spacer()
                    VeloxEmptyStateCard(
                        iconName: "externaldrive.connected.to.line.below",
                        title: s.filesRemoteEmptyTitle,
                        subtitle: s.filesRemoteEmptySubtitle
                    )
                    Spacer()
                } else {
                    breadcrumbBar(
                        path: controller.remoteListing.path,
                        canGoUp: controller.remoteListing.parent != nil || !controller.remoteListing.path.isEmpty,
                        onParent: {
                            let target = controller.remoteListing.parent ?? ""
                            controller.requestRemoteDirectory(target)
                        },
                        onSelectPath: { selected in
                            controller.requestRemoteDirectory(selected)
                        },
                        onRefresh: {
                            controller.requestRemoteDirectory(controller.remoteListing.path)
                        }
                    )

                    if let err = controller.remoteListing.error, !err.isEmpty {
                        VeloxInlineNoticeBanner(
                            message: err,
                            actionLabel: s.filesActionRefresh
                        ) {
                            controller.requestRemoteDirectory("")
                        }
                    }

                    if controller.remoteListing.entries.isEmpty {
                        emptyFolderView
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(controller.remoteListing.entries.enumerated()), id: \.element.id) { index, entry in
                                    fileRow(
                                        entry: entry,
                                        actionIcon: "arrow.down",
                                        actionHelp: s.filesActionDownload,
                                        actionDisabled: false,
                                        onTapRow: {
                                            if entry.isDir {
                                                controller.requestRemoteDirectory(entry.path)
                                            }
                                        },
                                        onAction: {
                                            controller.pullRemotePath(entry.path)
                                        }
                                    )
                                    if index < controller.remoteListing.entries.count - 1 {
                                        Rectangle()
                                            .fill(VeloxColors.divider)
                                            .frame(height: 0.8)
                                            .padding(.leading, 36)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: VeloxRadius.lg, style: .continuous)
                .strokeBorder(
                    isRemoteDropTargeted ? VeloxColors.blueAccent : Color.clear,
                    lineWidth: 1.5
                )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $isRemoteDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    // MARK: - Collapsible Bottom Transfer Queue Drawer

    private var transferQueueDrawer: some View {
        VeloxSandCard(radius: VeloxRadius.lg, padding: 0) {
            VStack(spacing: 0) {
                Button {
                    withAnimation(VeloxMotion.drawer) {
                        isQueueExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: VeloxSpacing.md) {
                        Image(systemName: "arrow.up.arrow.down.circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(activeTransfersCount > 0 ? VeloxColors.blueAccent : VeloxColors.textSecondary)

                        Text(s.filesQueueTitle)
                            .font(VeloxTypography.bodyPrimary.weight(.semibold))
                            .foregroundStyle(VeloxColors.textPrimary)

                        if activeTransfersCount > 0 {
                            VeloxStatusBadge(text: "\(activeTransfersCount)", tone: .info, compact: true)
                        } else if !controller.transfers.isEmpty {
                            Text("\(controller.transfers.count)")
                                .font(VeloxTypography.caption)
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textSecondary)
                        }

                        Spacer()

                        if aggregateThroughputMbps > 0.05 {
                            Text(String(format: "%.1f MB/s", aggregateThroughputMbps / 8.0))
                                .font(VeloxTypography.monoTelemetry)
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.blueAccent)
                                .contentTransition(.numericText(value: Double(aggregateThroughputMbps)))
                                .animation(VeloxMotion.telemetryTick, value: aggregateThroughputMbps)
                        }

                        Text(controller.receiveDirectoryPath)
                            .font(VeloxTypography.caption)
                            .foregroundStyle(VeloxColors.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 260, alignment: .trailing)

                        Image(systemName: isQueueExpanded ? "chevron.down" : "chevron.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeloxColors.textSecondary)
                    }
                    .padding(.horizontal, VeloxSpacing.lg)
                    .frame(height: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isQueueExpanded {
                    Rectangle()
                        .fill(VeloxColors.divider)
                        .frame(height: 0.8)

                    if controller.transfers.isEmpty {
                        Text(s.noTransfersTitle)
                            .font(VeloxTypography.bodySecondary)
                            .foregroundStyle(VeloxColors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, VeloxSpacing.xl)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(controller.transfers.enumerated()), id: \.element.id) { index, item in
                                    transferTaskRow(item)
                                    if index < controller.transfers.count - 1 {
                                        Rectangle()
                                            .fill(VeloxColors.divider)
                                            .frame(height: 0.8)
                                            .padding(.horizontal, VeloxSpacing.lg)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 220)
                    }
                }
            }
        }
    }

    private func transferTaskRow(_ item: VeloxTransferRecord) -> some View {
        let clampedProgress = Double(min(max(item.progress, 0), 1))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: VeloxSpacing.md) {
                Image(systemName: item.direction.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(item.direction == .push ? VeloxColors.blueAccent : VeloxColors.success)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(VeloxTypography.bodyPrimary)
                            .foregroundStyle(VeloxColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if item.isDir && item.totalFiles > 0 {
                            Text("\(item.filesDone)/\(item.totalFiles)")
                                .font(VeloxTypography.caption.monospaced())
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.textTertiary)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(item.direction.label(using: s))
                            .font(VeloxTypography.caption)
                            .foregroundStyle(VeloxColors.textSecondary)
                        Text("·")
                            .foregroundStyle(VeloxColors.textTertiary)
                        Text(VeloxFormatting.formatByteCount(item.totalBytes > 0 ? item.totalBytes : item.bytesDone))
                            .font(VeloxTypography.caption.monospaced())
                            .veloxTabular()
                            .foregroundStyle(VeloxColors.textSecondary)
                        if item.mbps > 0.05 && item.state == .running {
                            Text("·")
                                .foregroundStyle(VeloxColors.textTertiary)
                            Text(String(format: "%.1f MB/s", item.mbps / 8.0))
                                .font(VeloxTypography.caption.monospaced())
                                .veloxTabular()
                                .foregroundStyle(VeloxColors.blueAccent)
                        }
                    }
                }

                Spacer()

                switch item.state {
                case .completed:
                    VeloxStatusBadge(text: s.verifiedBadge, iconName: "checkmark", tone: .success, compact: true)
                case .cancelled:
                    VeloxStatusBadge(text: s.transferCancelled, tone: .neutral, compact: true)
                case .failed:
                    VeloxStatusBadge(text: item.error ?? s.transferFailed, tone: .danger, compact: true)
                case .paused:
                    HStack(spacing: 6) {
                        VeloxStatusBadge(text: s.transferPaused, tone: .warning, compact: true)
                        VeloxCircleIconButton(
                            systemName: "play.fill",
                            size: 30,
                            iconSize: 11,
                            helpText: s.filesQueueResume
                        ) {
                            controller.controlTransfer(id: item.transferId, action: UInt32(VX_TRANSFER_RESUME))
                        }
                        VeloxCircleIconButton(
                            systemName: "xmark",
                            size: 30,
                            iconSize: 11,
                            tint: VeloxColors.danger,
                            helpText: s.filesQueueCancel
                        ) {
                            controller.controlTransfer(id: item.transferId, action: UInt32(VX_TRANSFER_CANCEL))
                        }
                    }
                case .queued, .running:
                    HStack(spacing: 6) {
                        Text("\(Int((clampedProgress * 100).rounded()))%")
                            .font(VeloxTypography.monoTelemetry)
                            .veloxTabular()
                            .foregroundStyle(VeloxColors.blueAccent)
                            .frame(width: 40, alignment: .trailing)

                        VeloxCircleIconButton(
                            systemName: "pause.fill",
                            size: 30,
                            iconSize: 11,
                            helpText: s.filesQueuePause
                        ) {
                            controller.controlTransfer(id: item.transferId, action: UInt32(VX_TRANSFER_PAUSE))
                        }
                        VeloxCircleIconButton(
                            systemName: "xmark",
                            size: 30,
                            iconSize: 11,
                            tint: VeloxColors.danger,
                            helpText: s.filesQueueCancel
                        ) {
                            controller.controlTransfer(id: item.transferId, action: UInt32(VX_TRANSFER_CANCEL))
                        }
                    }
                }
            }

            if item.state.isActive || item.state == .failed {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(VeloxColors.inputBg)
                        Capsule()
                            .fill(item.state == .failed ? VeloxColors.danger : VeloxColors.blueAccent)
                            .frame(width: max(3, geo.size.width * clampedProgress))
                            .animation(VeloxMotion.telemetryTick, value: clampedProgress)
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, VeloxSpacing.lg)
        .padding(.vertical, 10)
    }

    // MARK: - Shared Breadcrumb & Hairline File Row Primitives

    private func breadcrumbBar(
        path: String,
        canGoUp: Bool,
        onParent: @escaping () -> Void,
        onSelectPath: @escaping (String) -> Void,
        onRefresh: @escaping () -> Void
    ) -> some View {
        let segments = breadcrumbSegments(for: path)

        return HStack(spacing: VeloxSpacing.sm) {
            VeloxCircleIconButton(
                systemName: "arrow.up",
                size: 32,
                iconSize: 12.5,
                helpText: s.filesActionParent,
                action: onParent
            )
            .disabled(!canGoUp)
            .opacity(canGoUp ? 1.0 : 0.45)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { idx, seg in
                        Button {
                            onSelectPath(seg.fullPath)
                        } label: {
                            Text(seg.label)
                                .font(.system(size: 12.5, weight: idx == segments.count - 1 ? .semibold : .regular))
                                .foregroundStyle(idx == segments.count - 1 ? VeloxColors.textPrimary : VeloxColors.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(idx == segments.count - 1 ? VeloxColors.bgElevated : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)

                        if idx < segments.count - 1 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(VeloxColors.textTertiary)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: VeloxRadius.sm, style: .continuous)
                    .fill(VeloxColors.inputBg)
            )

            VeloxCircleIconButton(
                systemName: "arrow.clockwise",
                size: 32,
                iconSize: 12.5,
                helpText: s.filesActionRefresh,
                action: onRefresh
            )
        }
    }

    private func fileRow(
        entry: VeloxFileEntry,
        actionIcon: String,
        actionHelp: String,
        actionDisabled: Bool,
        onTapRow: @escaping () -> Void,
        onAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: VeloxSpacing.md) {
            Button(action: onTapRow) {
                HStack(spacing: VeloxSpacing.md) {
                    Image(systemName: entry.isDir ? "folder.fill" : "doc")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(entry.isDir ? VeloxColors.blueAccent : VeloxColors.textSecondary)
                        .frame(width: 22)

                    Text(entry.name)
                        .font(VeloxTypography.bodyPrimary)
                        .foregroundStyle(VeloxColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    Text(formatEntryMeta(entry))
                        .font(.system(size: 12, weight: .regular))
                        .veloxTabular()
                        .foregroundStyle(VeloxColors.textTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VeloxCircleIconButton(
                systemName: actionIcon,
                size: 32,
                iconSize: 12.5,
                helpText: actionHelp,
                action: onAction
            )
            .disabled(actionDisabled)
            .opacity(actionDisabled ? 0.4 : 1.0)
        }
        .frame(height: 44)
    }

    private var emptyFolderView: some View {
        VStack(spacing: VeloxSpacing.sm) {
            Image(systemName: "folder")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(VeloxColors.textTertiary)
            Text(s.filesFolderEmpty)
                .font(VeloxTypography.bodySecondary)
                .foregroundStyle(VeloxColors.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, VeloxSpacing.xxxl)
    }

    // MARK: - Local Directory & Breadcrumb Helpers

    private struct BreadcrumbSegment {
        let label: String
        let fullPath: String
    }

    private func breadcrumbSegments(for rawPath: String) -> [BreadcrumbSegment] {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return [BreadcrumbSegment(label: s.filesRootName, fullPath: "")]
        }

        // Handle Windows-style paths (e.g., C:\Users\...) cleanly as well as POSIX paths (/Users/...)
        if trimmed.contains("\\") {
            let parts = trimmed.split(separator: "\\").map(String.init)
            var result: [BreadcrumbSegment] = [BreadcrumbSegment(label: s.filesRootName, fullPath: "")]
            var accum = ""
            for (idx, part) in parts.enumerated() {
                accum = idx == 0 ? "\(part)\\" : (accum.hasSuffix("\\") ? "\(accum)\(part)" : "\(accum)\\\(part)")
                result.append(BreadcrumbSegment(label: part, fullPath: accum))
            }
            return result
        }

        let parts = trimmed.split(separator: "/").map(String.init)
        var result: [BreadcrumbSegment] = [BreadcrumbSegment(label: "/", fullPath: "/")]
        var accum = ""
        for part in parts {
            accum += "/\(part)"
            result.append(BreadcrumbSegment(label: part, fullPath: accum))
        }
        return result
    }

    private func reloadLocalDirectory() {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: localCurrentPath, isDirectory: true)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            localEntries = []
            return
        }

        var entries: [VeloxFileEntry] = urls.compactMap { itemUrl in
            guard let vals = try? itemUrl.resourceValues(forKeys: Set(keys)) else { return nil }
            let isDir = vals.isDirectory ?? false
            let size = UInt64(max(0, vals.fileSize ?? 0))
            let modMs = UInt64(max(0, (vals.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000))
            return VeloxFileEntry(
                name: itemUrl.lastPathComponent,
                path: itemUrl.path,
                isDir: isDir,
                sizeBytes: size,
                modifiedUnixMs: modMs
            )
        }
        entries.sort { lhs, rhs in
            if lhs.isDir != rhs.isDir {
                return lhs.isDir
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        localEntries = entries
    }

    private func formatEntryMeta(_ entry: VeloxFileEntry) -> String {
        var parts: [String] = []
        if !entry.isDir {
            parts.append(VeloxFormatting.formatByteCount(entry.sizeBytes))
        }
        if entry.modifiedUnixMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.modifiedUnixMs) / 1000.0)
            parts.append(Self.dateFormatter.string(from: date))
        }
        return parts.joined(separator: " · ")
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var resolvedURLs: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    resolvedURLs.append(url)
                }
            }
            if !resolvedURLs.isEmpty {
                await MainActor.run {
                    for url in resolvedURLs {
                        controller.pushLocalPath(url.path, remoteSaveDir: controller.remoteListing.path)
                    }
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
