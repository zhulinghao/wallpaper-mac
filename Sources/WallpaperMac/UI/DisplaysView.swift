import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WallpaperMacCore

struct DisplaysView: View {
    @Environment(AppState.self) private var appState
    @State private var urlModalDisplayId: String? = nil
    @State private var urlInput: String = ""
    @State private var urlTitleInput: String = ""

    private let multiGridColumns = [
        GridItem(.adaptive(minimum: 430, maximum: 680), spacing: 20, alignment: .top)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                if appState.displays.isEmpty {
                    ContentUnavailableView(
                        "未检测到显示器",
                        systemImage: "display.trianglebadge.exclamationmark",
                        description: Text("请点击右上角「刷新屏幕」重新同步显示器布局")
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                } else if appState.displays.count == 1, let single = appState.displays.first {
                    DisplayCardView(
                        display: single,
                        entry: appState.currentWallpapers[single.id],
                        onOpenWebURLSheet: {
                            urlInput = ""
                            urlTitleInput = ""
                            urlModalDisplayId = single.id
                        }
                    )
                    .frame(maxWidth: 740)
                    .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    LazyVGrid(columns: multiGridColumns, spacing: 20) {
                        ForEach(appState.displays) { display in
                            DisplayCardView(
                                display: display,
                                entry: appState.currentWallpapers[display.id],
                                onOpenWebURLSheet: {
                                    urlInput = ""
                                    urlTitleInput = ""
                                    urlModalDisplayId = display.id
                                }
                            )
                        }
                    }
                }
            }
            .padding(24)
        }
        .sheet(isPresented: Binding(
            get: { urlModalDisplayId != nil },
            set: { if !$0 { urlModalDisplayId = nil } }
        )) {
            webURLSheet
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("为每台显示器独立配置动态或静态壁纸")
                    .font(.headline)
                Text("支持本地视频、高清图片、动图 GIF、本地 HTML 或网页 URL，也可直接把文件拖到下方预览区。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label("已连接 \(appState.displays.count) 台屏幕", systemImage: "display.2")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }

    private var webURLSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("设置网页壁纸")
                    .font(.headline)
                Text("输入 http:// 或 https:// 网页地址（仅在启用网页壁纸时按需挂载系统 WebKit，平时零内存占用）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("网页地址 (URL)")
                        .font(.subheadline.weight(.medium))
                    TextField("https://example.com/clock", text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("显示名称（可选）")
                        .font(.subheadline.weight(.medium))
                    TextField("例如：极简翻页时钟", text: $urlTitleInput)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    urlModalDisplayId = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("应用壁纸") {
                    guard let targetId = urlModalDisplayId else { return }
                    let raw = urlInput
                    let title = urlTitleInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    urlModalDisplayId = nil
                    Task {
                        await appState.setWebWallpaper(
                            displayId: targetId,
                            rawURL: raw,
                            title: title.isEmpty ? nil : title
                        )
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

private struct DisplayCardView: View {
    @Environment(AppState.self) private var appState

    let display: DisplayInfo
    let entry: WallpaperEntry?
    let onOpenWebURLSheet: () -> Void

    @State private var isDropTargeted: Bool = false

    private let speedPresets: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: display.isPrimary ? "laptopcomputer" : "display")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(display.label)
                            .font(.headline)
                            .lineLimit(1)
                        if display.isPrimary {
                            Text("主屏")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor, in: Capsule())
                        }
                    }
                    Text(display.resolutionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if let entry {
                    Label(entry.type.displayName, systemImage: entry.type.systemImage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            // Strictly 16:9 Preview + Drop Zone
            ZStack(alignment: .bottom) {
                LocalMediaThumbnailView(entry: entry, aspectRatio: 16.0 / 9.0)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                if let entry {
                    HStack(spacing: 8) {
                        Text(entry.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        Spacer(minLength: 8)
                        if entry.type == .video {
                            Label("硬件解码", systemImage: "bolt.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.5), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.72)],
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
                            Label("松开鼠标应用到「\(display.label)」", systemImage: "arrow.down.doc.fill")
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                        )
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers)
            }

            // Clean Action Row (never overflows or truncates)
            HStack(spacing: 8) {
                Button {
                    pickLocalFile()
                } label: {
                    Label("本地文件", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()

                Button {
                    appState.openGallery(for: .display(display.id))
                } label: {
                    Label("在线图库", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Button {
                    onOpenWebURLSheet()
                } label: {
                    Label("网页", systemImage: "globe")
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .help("设置 http(s) 网页壁纸")

                Spacer(minLength: 4)

                if let entry, entry.type == .video {
                    Button {
                        Task { await appState.setLockScreenFromEntry(entry) }
                    } label: {
                        Image(systemName: "lock.display")
                    }
                    .buttonStyle(.bordered)
                    .help("将当前视频同步设为 macOS 原生动态锁屏")
                }

                if let entry, !entry.isRemoteURL && entry.fileExists {
                    Button {
                        appState.revealInFinder(path: entry.path)
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .help("在 Finder 中显示源文件")
                }

                if entry != nil {
                    Button(role: .destructive) {
                        appState.clearDisplayWallpaper(display.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .help("清除此屏幕壁纸")
                }
            }

            // Clean Two-Row Playback & Fit Tray
            if let entry {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Text("缩放")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .leading)

                        Picker("缩放模式", selection: Binding(
                            get: { entry.fit },
                            set: { appState.updateDisplayOptions(displayId: display.id, fit: $0) }
                        )) {
                            ForEach(FitMode.allCases, id: \.self) { fit in
                                Text(fit.displayName).tag(fit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 190)

                        Spacer(minLength: 8)

                        if entry.type == .video {
                            Text("倍速")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)

                            Picker("倍速", selection: Binding(
                                get: { nearestPreset(entry.playbackRate) },
                                set: { appState.updateDisplayOptions(displayId: display.id, playbackRate: $0) }
                            )) {
                                ForEach(speedPresets, id: \.self) { rate in
                                    Text(formatRate(rate)).tag(rate)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 78)
                        }
                    }

                    if entry.type == .video {
                        HStack(spacing: 10) {
                            Text("音量")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)

                            Button {
                                appState.toggleGlobalMute()
                            } label: {
                                Image(systemName: appState.settings.globalMuted || entry.volume <= 0.001
                                      ? "speaker.slash.fill"
                                      : "speaker.wave.2.fill")
                                    .font(.caption)
                                    .foregroundStyle(appState.settings.globalMuted ? .orange : .secondary)
                                    .frame(width: 18)
                            }
                            .buttonStyle(.plain)
                            .help(appState.settings.globalMuted ? "当前全局静音，点击取消静音" : "点击全局静音")

                            Slider(
                                value: Binding(
                                    get: { entry.volume },
                                    set: { appState.updateDisplayOptions(displayId: display.id, volume: $0) }
                                ),
                                in: 0...1
                            )
                            .disabled(appState.settings.globalMuted)

                            Text(appState.settings.globalMuted ? "全局静音" : "\(Int((entry.volume * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

    private func pickLocalFile() {
        let panel = NSOpenPanel()
        panel.title = "为「\(display.label)」选择本地壁纸"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            .movie, .mpeg4Movie, .quickTimeMovie,
            .image, .png, .jpeg, .gif, .webP, .heic,
            .html
        ]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await appState.setLocalWallpaper(displayId: display.id, fileURL: url)
            }
        }
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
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
                await appState.setLocalWallpaper(displayId: display.id, fileURL: fileURL)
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
