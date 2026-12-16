import { common } from '@kit.AbilityKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import {
  APP_STORAGE_BREAKPOINT,
  APP_STORAGE_LANGUAGE_MODE,
  APP_STORAGE_SYSTEM_LANGUAGE,
  formatByteSize,
  VeloxCircleIconButton,
  VeloxColor,
  VeloxEmptyState,
  VeloxIcon,
  VeloxLanguageMode,
  VeloxMotion,
  VeloxRadius,
  VeloxSecondaryCapsuleButton,
  VeloxSegmentControl,
  VeloxSegmentItem,
  VeloxSpacing,
  VeloxStatusBadge,
  VeloxTypography,
  VXL
} from '@velox/design_system';
import {
  createEmptyTelemetrySnapshot,
  veloxCore,
  VxConnectionState,
  VxFsEntry,
  VxFsListing,
  VxStatus,
  VxTelemetrySnapshot,
  VxTransferAction,
  VxTransferRecord,
  VxTransferStartResult
} from '@velox/core_napi';

export type FileTransferDirection = 'upload' | 'download';
export type FileTransferState = 'transferring' | 'verified' | 'failed';

export interface FileTransferRecord {
  id: string;
  filename: string;
  path: string;
  bytes: number;
  direction: FileTransferDirection;
  state: FileTransferState;
  progress: number;
  mbps: number;
  blake3Ok: boolean;
  timestampMs: number;
}

interface LocalFsEntry {
  name: string;
  path: string;
  isDir: boolean;
  sizeBytes: number;
}

interface BreadcrumbSegment {
  label: string;
  path: string;
}

/**
 * Screen 4: Bidirectional Remote File Explorer (文件传输).
 * Uses official ArkUI SegmentButton, native bindSheet Transfer Queue drawer,
 * official 20vp card corners, ClickEffect, HoverEffect, and EdgeEffect.Spring.
 */
@Component
export struct FileTransferView {
  @StorageProp(APP_STORAGE_BREAKPOINT) currentBreakpoint: string = 'sm';
  @StorageProp(APP_STORAGE_LANGUAGE_MODE) languageMode: VeloxLanguageMode = 'system';
  @StorageProp(APP_STORAGE_SYSTEM_LANGUAGE) systemLanguage: string = '';

  @Prop activePeerLabel: string = '';
  @Prop receiveDir: string = '';
  @Prop telemetry: VxTelemetrySnapshot = createEmptyTelemetrySnapshot();
  @Link transfers: FileTransferRecord[];

  onChangeReceiveDir: (newDir: string) => void = () => {};

  @State private activePane: string = 'remote';
  @State private localRootDir: string = '';
  @State private localCurrentDir: string = '';
  @State private localEntries: LocalFsEntry[] = [];

  @State private remoteCurrentPath: string = '';
  @State private remoteParentPath: string = '';
  @State private remoteEntries: VxFsEntry[] = [];
  @State private remoteLoading: boolean = false;

  @State private liveTransfers: VxTransferRecord[] = [];
  @State private queueExpanded: boolean = false;
  @State private localRefreshTrigger: number = 0;
  @State private remoteRefreshTrigger: number = 0;

  private pollTimerId: number = -1;
  private lastConnectedFlag: boolean = false;
  private lastListingReqId: number = -1;

  aboutToAppear(): void {
    const ctx = getContext(this) as common.UIAbilityContext;
    const baseDir: string = this.receiveDir.length > 0 ? this.receiveDir : ctx.filesDir;
    this.localRootDir = ctx.filesDir;
    this.localCurrentDir = baseDir;
    this.loadLocalDirectory(this.localCurrentDir);

    this.lastConnectedFlag = this.isConnected();
    if (this.lastConnectedFlag) {
      this.requestRemoteListing('');
    }
    this.startSyncPoller();
  }

  aboutToDisappear(): void {
    this.stopSyncPoller();
  }

  private t(key: string): string {
    return VXL(key, this.languageMode, this.systemLanguage);
  }

  private showToast(message: string, duration: number = 1500): void {
    try {
      this.getUIContext().getPromptAction().showToast({
        message: message,
        duration: duration
      });
    } catch (_err) {
      // Ignore in previewer
    }
  }

  private isConnected(): boolean {
    return this.telemetry.connectionState >= VxConnectionState.CONNECTED_LAN;
  }

  private startSyncPoller(): void {
    this.pollTick();
    this.pollTimerId = setInterval(() => {
      this.pollTick();
    }, 350);
  }

  private stopSyncPoller(): void {
    if (this.pollTimerId !== -1) {
      clearInterval(this.pollTimerId);
      this.pollTimerId = -1;
    }
  }

  private pollTick(): void {
    const connectedNow: boolean = this.isConnected();
    if (connectedNow && !this.lastConnectedFlag) {
      this.requestRemoteListing(this.remoteCurrentPath);
    }
    this.lastConnectedFlag = connectedNow;

    if (connectedNow) {
      const listing: VxFsListing | null = veloxCore.fsPollListing();
      if (listing !== null && listing.req_id !== this.lastListingReqId) {
        this.lastListingReqId = listing.req_id;
        this.remoteCurrentPath = listing.path;
        this.remoteParentPath = listing.parent ?? '';
        this.remoteEntries = listing.entries;
        this.remoteLoading = false;
      }
    }

    const activeList: VxTransferRecord[] = veloxCore.syncPollTransfers();
    this.liveTransfers = activeList;
  }

  private loadLocalDirectory(dirPath: string): void {
    const results: LocalFsEntry[] = [];
    try {
      if (!fileIo.accessSync(dirPath)) {
        fileIo.mkdirSync(dirPath);
      }
      const names: string[] = fileIo.listFileSync(dirPath);
      for (let i: number = 0; i < names.length; i++) {
        const name: string = names[i];
        const full: string = dirPath.endsWith('/') ? `${dirPath}${name}` : `${dirPath}/${name}`;
        let isDir: boolean = false;
        let sizeBytes: number = 0;
        try {
          const stat: fileIo.Stat = fileIo.statSync(full);
          isDir = stat.isDirectory();
          sizeBytes = isDir ? 0 : stat.size;
        } catch (_stErr) {
          // Ignore unreadable entry
        }
        results.push({ name: name, path: full, isDir: isDir, sizeBytes: sizeBytes });
      }
      results.sort((a: LocalFsEntry, b: LocalFsEntry) => {
        if (a.isDir !== b.isDir) {
          return a.isDir ? -1 : 1;
        }
        return a.name.toLowerCase().localeCompare(b.name.toLowerCase());
      });
    } catch (_err) {
      // Directory unavailable
    }
    this.localCurrentDir = dirPath;
    this.localEntries = results;
  }

  private navigateLocalParent(): void {
    if (this.localCurrentDir === this.localRootDir || this.localCurrentDir.length <= 1) {
      return;
    }
    const idx: number = this.localCurrentDir.lastIndexOf('/');
    if (idx > 0) {
      const parent: string = this.localCurrentDir.slice(0, idx);
      if (parent.startsWith(this.localRootDir)) {
        this.loadLocalDirectory(parent);
        return;
      }
    }
    this.loadLocalDirectory(this.localRootDir);
  }

  private requestRemoteListing(remotePath: string): void {
    if (!this.isConnected()) {
      return;
    }
    this.remoteLoading = true;
    const status: number = veloxCore.fsRequestListDir(remotePath);
    if (status !== VxStatus.OK) {
      this.remoteLoading = false;
    }
  }

  private pushLocalPath(localPath: string): void {
    if (!this.isConnected()) {
      this.showToast(this.t('files.connect_first'), 1600);
      return;
    }
    const res: VxTransferStartResult = veloxCore.syncPushPath(localPath, this.remoteCurrentPath);
    if (res.status === VxStatus.OK) {
      this.queueExpanded = true;
      this.showToast(this.t('files.upload_started'), 1400);
    } else {
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('files.send_failed'), 1800);
    }
  }

  private pullRemotePath(remotePath: string): void {
    if (!this.isConnected()) {
      this.showToast(this.t('files.connect_first'), 1600);
      return;
    }
    const targetDir: string = this.receiveDir.length > 0 ? this.receiveDir : this.localCurrentDir;
    const res: VxTransferStartResult = veloxCore.syncPullPath(remotePath, targetDir);
    if (res.status === VxStatus.OK) {
      this.queueExpanded = true;
      this.showToast(this.t('files.download_started'), 1400);
    } else {
      const err: string = veloxCore.getLastError();
      this.showToast(err.length > 0 ? err : this.t('files.send_failed'), 1800);
    }
  }

  private async pickExternalFilesAndPush(): Promise<void> {
    if (!this.isConnected()) {
      this.showToast(this.t('files.connect_first'), 1600);
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 10;

      const uris: string[] = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      for (let i: number = 0; i < uris.length; i++) {
        const uri: string = uris[i];
        const parsedUri: fileUri.FileUri = new fileUri.FileUri(uri);
        const filename: string = parsedUri.name && parsedUri.name.length > 0 ? parsedUri.name : 'file.bin';
        let sendPath: string = parsedUri.path;
        try {
          const srcFile: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
          const stageDir: string = `${ctx.cacheDir}/velox_outbound`;
          if (!fileIo.accessSync(stageDir)) {
            fileIo.mkdirSync(stageDir);
          }
          const stagedPath: string = `${stageDir}/${Date.now()}_${filename}`;
          const dstFile: fileIo.File = fileIo.openSync(
            stagedPath,
            fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC
          );
          fileIo.copyFileSync(srcFile.fd, dstFile.fd);
          fileIo.closeSync(dstFile);
          fileIo.closeSync(srcFile);
          sendPath = stagedPath;
        } catch (_copyErr) {
          // Direct path fallback
        }
        this.pushLocalPath(sendPath);
      }
    } catch (_err) {
      this.showToast(this.t('files.picker_cancelled'), 1400);
    }
  }

  private async pickReceiveFolder(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opts.selectMode = picker.DocumentSelectMode.FOLDER;
      opts.maxSelectNumber = 1;

      const uris: string[] = await docPicker.select(opts);
      if (uris && uris.length > 0) {
        const chosenPath: string = new fileUri.FileUri(uris[0]).path;
        const status: number = veloxCore.setReceiveDir(chosenPath);
        if (status === VxStatus.OK) {
          this.onChangeReceiveDir(chosenPath);
          this.loadLocalDirectory(chosenPath);
          this.showToast(this.t('files.dir_updated'), 1500);
        }
      }
    } catch (_err) {
      this.showToast(this.t('files.dir_unavailable'), 1600);
    }
  }

  private buildBreadcrumbs(pathStr: string, isRemote: boolean): BreadcrumbSegment[] {
    const segs: BreadcrumbSegment[] = [{ label: this.t('files.root_label'), path: isRemote ? '' : this.localRootDir }];
    if (!pathStr || pathStr.length === 0) {
      return segs;
    }
    const clean: string = isRemote
      ? pathStr
      : (pathStr.startsWith(this.localRootDir) ? pathStr.slice(this.localRootDir.length) : pathStr);
    const sep: string = pathStr.includes('\\') ? '\\' : '/';
    const parts: string[] = clean.split(/[\\/]/).filter((s: string) => s.length > 0);
    let acc: string = isRemote ? '' : this.localRootDir;
    for (let i: number = 0; i < parts.length; i++) {
      const part: string = parts[i];
      if (isRemote && i === 0 && part.endsWith(':')) {
        acc = `${part}\\`;
      } else {
        acc = acc.length === 0 ? `${sep}${part}` : (acc.endsWith(sep) ? `${acc}${part}` : `${acc}${sep}${part}`);
      }
      segs.push({ label: part, path: acc });
    }
    return segs;
  }

  private getPaneSegmentItems(): VeloxSegmentItem[] {
    return [
      { id: 'local', label: this.t('files.pane.localShort') },
      { id: 'remote', label: this.t('files.pane.remoteShort') }
    ];
  }

  private getActiveTransferCount(): number {
    return this.liveTransfers.filter(
      (r: VxTransferRecord) => r.state === 'running' || r.state === 'queued' || r.state === 'paused'
    ).length;
  }

  private getAggregateMbps(): number {
    let sum: number = 0;
    for (let i: number = 0; i < this.liveTransfers.length; i++) {
      if (this.liveTransfers[i].state === 'running') {
        sum += this.liveTransfers[i].mbps;
      }
    }
    return sum;
  }

  @Builder
  private buildBreadcrumbStrip(
    segments: BreadcrumbSegment[],
    onParent: () => void,
    onRefresh: () => void,
    onSelectPath: (path: string) => void,
    showPickBtn: boolean,
    refreshTrigger: number
  ) {
    Row({ space: VeloxSpacing.SM }) {
      VeloxCircleIconButton({
        iconName: 'arrowUp',
        buttonSize: 34,
        iconSize: 14,
        onTap: () => onParent()
      })

      Scroll() {
        Row({ space: 4 }) {
          ForEach(segments, (seg: BreadcrumbSegment, idx: number) => {
            Row({ space: 4 }) {
              if (idx > 0) {
                Text('/')
                  .fontSize(12)
                  .fontColor(VeloxColor.textTertiary)
              }
              Text(seg.label)
                .fontSize(12.5)
                .fontWeight(idx === segments.length - 1 ? FontWeight.Medium : FontWeight.Regular)
                .fontColor(idx === segments.length - 1 ? VeloxColor.textPrimary : VeloxColor.textSecondary)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .borderRadius(VeloxRadius.SM)
                .clickEffect(VeloxMotion.tactileLight())
                .hoverEffect(HoverEffect.Highlight)
                .onClick(() => onSelectPath(seg.path))
            }
            .alignItems(VerticalAlign.Center)
          }, (seg: BreadcrumbSegment, idx: number) => `${idx}_${seg.path}`)
        }
        .alignItems(VerticalAlign.Center)
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .height(36)
      .layoutWeight(1)
      .padding({ left: 8, right: 8 })
      .borderRadius(VeloxRadius.MD)
      .backgroundColor(VeloxColor.inputBg)
      .clip(true)

      if (showPickBtn) {
        VeloxCircleIconButton({
          iconName: 'plus',
          buttonSize: 34,
          iconSize: 14,
          highlighted: true,
          onTap: () => {
            this.pickExternalFilesAndPush();
          }
        })
      }

      VeloxCircleIconButton({
        iconName: 'refresh',
        buttonSize: 34,
        iconSize: 14,
        effectKind: 'bounce',
        effectTrigger: refreshTrigger,
        onTap: () => onRefresh()
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  private buildLocalPane() {
    Column({ space: VeloxSpacing.MD }) {
      Row() {
        Text(this.t('files.pane.local'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .layoutWeight(1)

        VeloxSecondaryCapsuleButton({
          label: this.t('files.change_dir'),
          buttonHeight: 30,
          fontSizeVal: 12,
          onTap: () => {
            this.pickReceiveFolder();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      this.buildBreadcrumbStrip(
        this.buildBreadcrumbs(this.localCurrentDir, false),
        () => this.navigateLocalParent(),
        () => {
          this.localRefreshTrigger += 1;
          this.loadLocalDirectory(this.localCurrentDir);
        },
        (target: string) => this.loadLocalDirectory(target),
        true,
        this.localRefreshTrigger
      );

      if (this.localEntries.length === 0) {
        VeloxEmptyState({
          iconName: 'folder',
          title: this.t('files.folderEmpty.title'),
          subtitle: this.t('files.folderEmpty.subtitle'),
          actionLabel: this.t('files.pick_btn'),
          onAction: () => {
            this.pickExternalFilesAndPush();
          }
        })
      } else {
        Column() {
          ForEach(this.localEntries, (entry: LocalFsEntry, idx: number) => {
            Column() {
              if (idx > 0) {
                Divider().color(VeloxColor.divider).strokeWidth('1px')
              }
              Row({ space: VeloxSpacing.MD }) {
                VeloxIcon({
                  name: entry.isDir ? 'folder' : 'doc',
                  iconSize: 20,
                  iconColor: entry.isDir ? VeloxColor.blueAccent : VeloxColor.iconSecondary
                })

                Column({ space: 2 }) {
                  Text(entry.name)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(VeloxColor.textPrimary)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (!entry.isDir) {
                    Text(formatByteSize(entry.sizeBytes))
                      .fontSize(12)
                      .fontColor(VeloxColor.textTertiary)
                      .fontFeature(VeloxTypography.TABULAR_NUMS)
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .onClick(() => {
                  if (entry.isDir) {
                    this.loadLocalDirectory(entry.path);
                  }
                })

                VeloxCircleIconButton({
                  iconName: 'upload',
                  buttonSize: 34,
                  iconSize: 14,
                  buttonEnabled: this.isConnected(),
                  onTap: () => {
                    this.pushLocalPath(entry.path);
                  }
                })
              }
              .width('100%')
              .constraintSize({ minHeight: 52 })
              .padding({ left: 6, right: 4, top: 8, bottom: 8 })
              .borderRadius(VeloxRadius.SM)
              .alignItems(VerticalAlign.Center)
              .clickEffect(VeloxMotion.tactileLight())
              .hoverEffect(HoverEffect.Highlight)
            }
          }, (entry: LocalFsEntry) => `${entry.path}_${entry.sizeBytes}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
    .transition(VeloxMotion.inlineCardTransition())
  }

  @Builder
  private buildRemotePane() {
    Column({ space: VeloxSpacing.MD }) {
      Row() {
        Text(this.t('files.pane.remote'))
          .fontSize(VeloxTypography.TITLE_SECTION_SIZE)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .layoutWeight(1)

        if (this.remoteLoading) {
          LoadingProgress().width(18).height(18).color(VeloxColor.blueAccent)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (!this.isConnected()) {
        VeloxEmptyState({
          iconName: 'devices',
          title: this.t('files.remoteEmpty.title'),
          subtitle: this.t('files.remoteEmpty.subtitle')
        })
      } else {
        this.buildBreadcrumbStrip(
          this.buildBreadcrumbs(this.remoteCurrentPath, true),
          () => this.requestRemoteListing(this.remoteParentPath),
          () => {
            this.remoteRefreshTrigger += 1;
            this.requestRemoteListing(this.remoteCurrentPath);
          },
          (target: string) => this.requestRemoteListing(target),
          false,
          this.remoteRefreshTrigger
        );

        if (this.remoteEntries.length === 0) {
          VeloxEmptyState({
            iconName: 'folder',
            title: this.t('files.folderEmpty.title'),
            subtitle: this.t('files.folderEmpty.subtitle')
          })
        } else {
          Column() {
            ForEach(this.remoteEntries, (entry: VxFsEntry, idx: number) => {
              Column() {
                if (idx > 0) {
                  Divider().color(VeloxColor.divider).strokeWidth('1px')
                }
                Row({ space: VeloxSpacing.MD }) {
                  VeloxIcon({
                    name: entry.is_dir ? 'folder' : 'doc',
                    iconSize: 20,
                    iconColor: entry.is_dir ? VeloxColor.blueAccent : VeloxColor.iconSecondary
                  })

                  Column({ space: 2 }) {
                    Text(entry.name)
                      .fontSize(14)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(VeloxColor.textPrimary)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (!entry.is_dir) {
                      Text(formatByteSize(entry.size_bytes))
                        .fontSize(12)
                        .fontColor(VeloxColor.textTertiary)
                        .fontFeature(VeloxTypography.TABULAR_NUMS)
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  .onClick(() => {
                    if (entry.is_dir) {
                      this.requestRemoteListing(entry.path);
                    }
                  })

                  VeloxCircleIconButton({
                    iconName: 'download',
                    buttonSize: 34,
                    iconSize: 14,
                    onTap: () => {
                      this.pullRemotePath(entry.path);
                    }
                  })
                }
                .width('100%')
                .constraintSize({ minHeight: 52 })
                .padding({ left: 6, right: 4, top: 8, bottom: 8 })
                .borderRadius(VeloxRadius.SM)
                .alignItems(VerticalAlign.Center)
                .clickEffect(VeloxMotion.tactileLight())
                .hoverEffect(HoverEffect.Highlight)
              }
            }, (entry: VxFsEntry) => `${entry.path}_${entry.size_bytes}_${entry.modified_unix_ms}`)
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .padding(VeloxSpacing.LG)
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
    .transition(VeloxMotion.inlineCardTransition())
  }

  @Builder
  private buildTransferQueueRow(rec: VxTransferRecord) {
    Column({ space: 8 }) {
      Row({ space: VeloxSpacing.SM }) {
        VeloxIcon({
          name: rec.direction === 'push' ? 'upload' : 'download',
          iconSize: 16,
          iconColor: VeloxColor.iconSecondary
        })

        Text(rec.name)
          .fontSize(13.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.textPrimary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (rec.state === 'completed') {
          VeloxStatusBadge({ label: this.t('files.state_verified'), tone: 'success', compact: true })
        } else if (rec.state === 'failed') {
          VeloxStatusBadge({ label: this.t('files.state_failed'), tone: 'danger', compact: true })
        } else if (rec.state === 'cancelled') {
          VeloxStatusBadge({ label: this.t('files.queue.cancelled'), tone: 'neutral', compact: true })
        } else {
          Text(`${Math.round(rec.progress * 100)}% · ${rec.mbps.toFixed(1)} MB/s`)
            .fontSize(12)
            .fontColor(VeloxColor.textSecondary)
            .fontFeature(VeloxTypography.TABULAR_NUMS)

          VeloxCircleIconButton({
            iconName: rec.state === 'paused' ? 'play' : 'pause',
            buttonSize: 30,
            iconSize: 12,
            onTap: () => {
              veloxCore.syncControlTransfer(
                rec.transfer_id,
                rec.state === 'paused' ? VxTransferAction.RESUME : VxTransferAction.PAUSE
              );
            }
          })

          VeloxCircleIconButton({
            iconName: 'close',
            buttonSize: 30,
            iconSize: 12,
            danger: true,
            onTap: () => {
              veloxCore.syncControlTransfer(rec.transfer_id, VxTransferAction.CANCEL);
            }
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (rec.state === 'running' || rec.state === 'paused' || rec.state === 'queued') {
        Progress({ value: Math.round(rec.progress * 100), total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(4)
          .color(rec.state === 'paused' ? VeloxColor.warning : VeloxColor.blueAccent)
          .backgroundColor(VeloxColor.inputBg)
          .style({ strokeWidth: 4 })
      }
    }
    .width('100%')
    .padding({ left: VeloxSpacing.MD, right: VeloxSpacing.MD, top: 10, bottom: 10 })
  }

  @Builder
  private buildTransferQueueSheet() {
    Column({ space: VeloxSpacing.MD }) {
      if (this.liveTransfers.length === 0 && this.transfers.length === 0) {
        VeloxEmptyState({
          iconName: 'files',
          title: this.t('files.empty_title'),
          subtitle: this.t('files.remoteEmpty.subtitle')
        })
      } else {
        List({ space: VeloxSpacing.SM }) {
          ListItemGroup({ style: ListItemGroupStyle.CARD }) {
            ForEach(this.liveTransfers, (rec: VxTransferRecord) => {
              ListItem() {
                this.buildTransferQueueRow(rec);
              }
            }, (rec: VxTransferRecord) => `${rec.transfer_id}_${rec.state}_${Math.round(rec.progress * 100)}`)
          }
          .divider({ strokeWidth: '1px', color: VeloxColor.divider, startMargin: 16, endMargin: 16 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .chainAnimation(true)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG, bottom: VeloxSpacing.XXL })
  }

  @Builder
  private buildTransferQueueBar() {
    Row({ space: VeloxSpacing.SM }) {
      Text(this.t('files.queue.title'))
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(VeloxColor.textPrimary)

      if (this.getActiveTransferCount() > 0) {
        VeloxStatusBadge({
          label: `${this.getActiveTransferCount()} ${this.t('files.queue.active_summary')}`,
          tone: 'info',
          compact: true
        })
      }

      Blank()

      if (this.getAggregateMbps() > 0) {
        Text(`${this.getAggregateMbps().toFixed(1)} MB/s`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(VeloxColor.blueAccent)
          .fontFeature(VeloxTypography.TABULAR_NUMS)
      }

      VeloxIcon({
        name: 'chevronUp',
        iconSize: 16,
        iconColor: VeloxColor.iconSecondary
      })
    }
    .width('100%')
    .height(48)
    .padding({ left: VeloxSpacing.LG, right: VeloxSpacing.LG })
    .borderRadius(VeloxRadius.CARD)
    .backgroundColor(VeloxColor.cardBg)
    .clip(true)
    .alignItems(VerticalAlign.Center)
    .clickEffect(VeloxMotion.tactileLight())
    .hoverEffect(HoverEffect.Highlight)
    .onClick(() => {
      this.queueExpanded = true;
    })
    .bindSheet($$this.queueExpanded, this.buildTransferQueueSheet(), {
      detents: [SheetSize.MEDIUM, SheetSize.LARGE],
      dragBar: true,
      blurStyle: BlurStyle.COMPONENT_THICK,
      title: { title: this.t('files.queue.title') }
    })
  }

  build() {
    Column() {
      List({ space: VeloxSpacing.MD }) {
        // Connection status badge + Mobile segment switcher
        ListItem() {
          Row({ space: VeloxSpacing.MD }) {
            if (this.currentBreakpoint !== 'lg') {
              Column() {
                VeloxSegmentControl({
                  items: this.getPaneSegmentItems(),
                  selectedId: this.activePane,
                  onSelect: (id: string) => {
                    this.getUIContext().animateTo({ curve: VeloxMotion.SNAPPY }, () => {
                      this.activePane = id;
                    });
                    if (id === 'remote' && this.isConnected() && this.remoteEntries.length === 0) {
                      this.requestRemoteListing(this.remoteCurrentPath);
                    }
                  }
                })
              }
              .layoutWeight(1)
              .constraintSize({ maxWidth: 280 })
            } else {
              Blank()
            }

            VeloxStatusBadge({
              label: this.isConnected()
                ? (this.activePeerLabel.length > 0 ? this.activePeerLabel : this.t('stream.connected'))
                : this.t('files.not_connected'),
              tone: this.isConnected() ? 'success' : 'neutral',
              showDot: this.isConnected()
            })
              .flexShrink(0)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .constraintSize({ maxWidth: 1120 })

        if (this.currentBreakpoint === 'lg') {
          ListItem() {
            Row({ space: VeloxSpacing.LG }) {
              Column() {
                this.buildLocalPane();
              }
              .layoutWeight(1)

              Column() {
                this.buildRemotePane();
              }
              .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }
          .width('100%')
          .constraintSize({ maxWidth: 1120 })
        } else {
          ListItem() {
            if (this.activePane === 'local') {
              this.buildLocalPane();
            } else {
              this.buildRemotePane();
            }
          }
          .width('100%')
          .constraintSize({ maxWidth: 1120 })
        }

        ListItem() {
          this.buildTransferQueueBar();
        }
        .width('100%')
        .constraintSize({ maxWidth: 1120 })
      }
      .width('100%')
      .height('100%')
      .alignListItem(ListItemAlign.Center)
      .contentStartOffset(VeloxSpacing.SM)
      .contentEndOffset(VeloxSpacing.XXL)
      .padding({
        left: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL,
        right: this.currentBreakpoint === 'sm' ? VeloxSpacing.LG : VeloxSpacing.XXL
      })
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .chainAnimation(true)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(VeloxColor.bgPrimary)
  }
}
