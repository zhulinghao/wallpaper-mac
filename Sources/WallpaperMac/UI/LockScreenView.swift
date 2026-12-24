import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WallpaperMacCore

struct LockScreenView: View {
    @Environment(AppState.self) private var appState
    @State private var isDropTargeted: Bool = false
    @State private var showRestoreConfirm: Bool = false

    private let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
    private let speedColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        let effective = appState.resolvedEffectiveLockScreenEntry()
        let status = appState.lockScreenStatus

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroToggleCard(status: status)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 20) {
                        previewCard(effective: effective)
                            .frame(minWidth: 380, maxWidth: .infinity)
                        controlsCard(effective: effective, status: status)
                            .frame(width: 340)
                    }

                    VStack(alignment: .leading, spacing: 18) {
                        previewCard(effective: effective)
                        controlsCard(effective: effective, status: status)
                    }
                }
            }
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(24)
        }
        .alert("确认还原系统默认锁屏？", isPresented: $showRestoreConfirm) {
            Button("取消", role: .cancel) {}
            Button("立即还原", role: .destructive) {
                Task { await appState.restoreSystemLockScreen() }
            }
        } message: {
            Text("将关闭动态锁屏，清理自定义 Aerial 槽位并恢复首次启用前备份的系统原始配置。")
        }
    }

    private func heroToggleCard(status: LockScreenStatus) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(appState.lockScreen.enabled ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07))
                        .frame(width: 48, height: 48)
                    Image(systemName: appState.lockScreen.enabled ? "lock.open.display" : "lock.display")
                        .font(.title2)
                        .foregroundStyle(appState.lockScreen.enabled ? Color.accentColor : Color.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS 原生动态视频锁屏")
                        .font(.headline)
                    Text("直接对接系统用户态 Aerial 通道，按 ⌃⌘Q 或苹果菜单「锁定屏幕」即时动态播放，免管理员密码。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                if appState.isSyncingLockScreen {
                    ProgressView()
                        .controlSize(.small)
                }

                Toggle("", isOn: Binding(
                    get: { appState.lockScreen.enabled },
                    set: { newVal in
                        Task { await appState.setLockScreenEnabled(newVal) }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!status.supported || appState.isSyncingLockScreen)
            }

            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    statusPill(
                        title: status.supported ? "原生通道已就绪" : "当前系统不支持",
                        systemImage: status.supported ? "checkmark.circle.fill" : "xmark.circle.fill",
                        tint: status.supported ? .green : .red
                    )
                    statusPill(
                        title: status.hasBackup ? "已无损备份原配置" : "启用时自动备份",
                        systemImage: status.hasBackup ? "externaldrive.badge.checkmark" : "shield",
                        tint: status.hasBackup ? .blue : .secondary
                    )
                    statusPill(
                        title: status.ffmpegAvailable ? "Closed-GOP HEVC (ffmpeg)" : "系统转码 (avconvert)",
                        systemImage: "film.stack",
                        tint: .purple
                    )
                    statusPill(
                        title: "仅支持视频壁纸",
                        systemImage: "video.fill",
                        tint: .secondary
                    )
                }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func previewCard(effective: WallpaperEntry?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前锁屏视频")
                    .font(.headline)
                Spacer()
                if appState.lockScreen.enabled && effective != nil {
                    Label("锁屏已激活", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }

            ZStack(alignment: .bottom) {
                LocalMediaThumbnailView(
                    entry: effective,
                    aspectRatio: 16.0 / 9.0,
                    emptyHint: "尚未指定锁屏视频 · 拖入 MP4 / MOV 或在右侧选择"
                )
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                if let effective {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(effective.title)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(appState.lockScreen.mode == .followPrimary ? "来源：跟随主屏视频" : "来源：独立指定视频")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Spacer()
                        Text(formatRate(appState.lockScreen.playbackRate))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                    .padding(12)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.75)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.accentColor.opacity(0.22))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        )
                        .overlay(
                            Label("松开鼠标设为锁屏视频", systemImage: "film.fill")
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        )
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleVideoDrop(providers: providers)
            }

            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("支持直接拖入 MP4 / MOV / M4V / WebM / MKV；首次同步会自动转码并缓存，再次切换秒级生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func controlsCard(effective: WallpaperEntry?, status: LockScreenStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("参数与操作")
                .font(.headline)

            VStack(alignment: .leading, spacing: 7) {
                Text("锁屏视频来源")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("锁屏内容模式", selection: Binding(
                    get: { appState.lockScreen.mode },
                    set: { newMode in
                        Task { await appState.updateLockScreen(mode: newMode) }
                    }
                )) {
                    ForEach(LockScreenMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(appState.isSyncingLockScreen)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("锁屏播放倍速")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formatRate(appState.lockScreen.playbackRate))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.primary)
                }

                LazyVGrid(columns: speedColumns, spacing: 8) {
                    ForEach(speedPresets, id: \.self) { rate in
                        let selected = abs(nearestPreset(appState.lockScreen.playbackRate) - rate) < 0.01
                        Button {
                            Task { await appState.updateLockScreen(playbackRate: rate) }
                        } label: {
                            Text(formatRate(rate))
                                .font(.caption.monospacedDigit().weight(selected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.isSyncingLockScreen)
                    }
                }
            }

            Divider()

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        pickLocalVideo()
                    } label: {
                        Label("本地视频", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.isSyncingLockScreen)

                    Button {
                        appState.openGallery(for: .lockScreen)
                    } label: {
                        Label("在线视频", systemImage: "film.stack")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.isSyncingLockScreen)
                }

                Button {
                    Task { await appState.syncLockScreenNow() }
                } label: {
                    HStack(spacing: 6) {
                        if appState.isSyncingLockScreen {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在转码并同步...")
                        } else {
                            Label("立即同步到系统锁屏", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!status.supported || effective == nil || appState.isSyncingLockScreen)

                HStack(spacing: 8) {
                    Button {
                        Task { await appState.previewLockScreen() }
                    } label: {
                        Label("预览锁屏", systemImage: "play.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!status.supported || effective == nil || appState.isSyncingLockScreen)

                    Button(role: .destructive) {
                        showRestoreConfirm = true
                    } label: {
                        Label("还原默认", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(appState.isSyncingLockScreen)
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func statusPill(title: String, systemImage: String, tint: Color) -> some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.11), in: Capsule())
            .fixedSize()
    }

    private func pickLocalVideo() {
        let panel = NSOpenPanel()
        panel.title = "选择动态锁屏视频"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await appState.setLockScreenLocalVideo(fileURL: url)
            }
        }
    }

    private func handleVideoDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let fileURL = url, fileURL.isFileURL else { return }
            Task { @MainActor in
                await appState.setLockScreenLocalVideo(fileURL: fileURL)
            }
        }
        return true
    }

    private func nearestPreset(_ rate: Double) -> Double {
        speedPresets.min(by: { abs($0 - rate) < abs($1 - rate) }) ?? 1.0
    }

    private func formatRate(_ rate: Double) -> String {
        rate == floor(rate) ? String(format: "%.1fx", rate) : "\(rate)x"
    }
}
