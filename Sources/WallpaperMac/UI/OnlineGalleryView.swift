import SwiftUI
import WallpaperMacCore

struct OnlineGalleryView: View {
    @Environment(AppState.self) private var appState

    @State private var selectedCategory: String = OnlineGalleryService.allCategoryKey
    @State private var searchText: String = ""
    @State private var visibleCount: Int = 48

    private let pageSize = 48
    private let columns = [
        GridItem(.adaptive(minimum: 230, maximum: 300), spacing: 16, alignment: .top)
    ]

    private var filteredItems: [OnlineWallpaperItem] {
        appState.galleryService.filter(
            category: selectedCategory,
            mediaType: appState.galleryTypeFilter,
            searchQuery: searchText
        )
    }

    private var categories: [OnlineCategoryInfo] {
        appState.galleryService.categories(filteredBy: appState.galleryTypeFilter)
    }

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            // Two-tier Filter Header (never overflows at any window width)
            VStack(alignment: .leading, spacing: 12) {
                // Tier 1: Apply Target + Count on left, Search on right
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Text("应用目标")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("应用目标", selection: $state.galleryTarget) {
                            ForEach(appState.displays) { display in
                                Text(display.isPrimary ? "\(display.label) (主屏)" : display.label)
                                    .tag(GalleryApplyTarget.display(display.id))
                            }
                            Divider()
                            Text("原生动态锁屏 (仅视频)")
                                .tag(GalleryApplyTarget.lockScreen)
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    Text("共 \(filteredItems.count) 条")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())

                    Spacer(minLength: 12)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索角色、游戏或标题...", text: $searchText)
                            .textFieldStyle(.plain)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(width: 240)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                // Tier 2: Category Chips on left, Media Type segmented control on right
                HStack(spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categories) { cat in
                                let isSelected = selectedCategory == cat.key
                                Button {
                                    selectedCategory = cat.key
                                    visibleCount = pageSize
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(cat.displayName)
                                        Text("\(cat.count)")
                                            .font(.caption2.monospacedDigit())
                                            .opacity(0.78)
                                    }
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? Color.accentColor : Color.primary.opacity(0.07),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Picker("媒体类型", selection: $state.galleryTypeFilter) {
                        Text("全部").tag(Optional<MediaType>.none)
                        Text("动态视频").tag(Optional<MediaType>.some(.video))
                        Text("静态").tag(Optional<MediaType>.some(.image))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 196)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.bar)

            Divider()

            // Content Grid
            if filteredItems.isEmpty {
                ContentUnavailableView(
                    "没有匹配的在线壁纸",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("请尝试切换分类、媒体类型或清空搜索关键词")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let pageItems = Array(filteredItems.prefix(visibleCount))
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(pageItems) { item in
                            OnlineCardView(
                                item: item,
                                target: appState.galleryTarget,
                                isCached: appState.isOnlineItemCached(item),
                                downloadProgress: appState.activeDownloads[item.url]
                            )
                        }
                    }
                    .padding(24)

                    if visibleCount < filteredItems.count {
                        HStack {
                            Spacer()
                            Button("加载更多（已显示 \(pageItems.count) / \(filteredItems.count)）") {
                                visibleCount += pageSize
                            }
                            .buttonStyle(.bordered)
                            .onAppear {
                                visibleCount = min(filteredItems.count, visibleCount + pageSize)
                            }
                            Spacer()
                        }
                        .padding(.bottom, 28)
                    }
                }
            }
        }
        .onChange(of: searchText) { _, _ in
            visibleCount = pageSize
        }
        .onChange(of: appState.galleryTypeFilter) { _, _ in
            visibleCount = pageSize
            if !categories.contains(where: { $0.key == selectedCategory }) {
                selectedCategory = OnlineGalleryService.allCategoryKey
            }
        }
        .onChange(of: appState.galleryTarget) { _, newTarget in
            if newTarget == .lockScreen {
                appState.galleryTypeFilter = .video
            }
        }
    }
}

private struct OnlineCardView: View {
    @Environment(AppState.self) private var appState

    let item: OnlineWallpaperItem
    let target: GalleryApplyTarget
    let isCached: Bool
    let downloadProgress: DownloadProgress?

    @State private var isHovered: Bool = false

    private var isIncompatibleWithTarget: Bool {
        target == .lockScreen && item.type != .video
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                RemoteThumbnailView(urlString: item.thumbnail, aspectRatio: 16.0 / 9.0)

                // Top Badges
                HStack(spacing: 6) {
                    Label(
                        item.type == .video ? "动态" : "静态",
                        systemImage: item.type == .video ? "film.fill" : "photo.fill"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        item.type == .video ? Color.purple.opacity(0.88) : Color.black.opacity(0.58),
                        in: Capsule()
                    )

                    Spacer()

                    if isCached {
                        Label("已缓存", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.86), in: Capsule())
                    }
                }
                .padding(8)
                .allowsHitTesting(false)

                // Download Progress Overlay
                if let progress = downloadProgress {
                    ZStack {
                        Color.black.opacity(0.72)
                        VStack(spacing: 8) {
                            if let pct = progress.percent {
                                ProgressView(value: Double(pct), total: 100)
                                    .progressViewStyle(.linear)
                                    .frame(width: 148)
                                Text("\(pct)% · \(MediaUtils.formatBytes(progress.receivedBytes))")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.white)
                            } else {
                                ProgressView()
                                    .controlSize(.small)
                                Text(progress.receivedBytes > 0 ? "已下载 \(MediaUtils.formatBytes(progress.receivedBytes))" : "正在连接下载...")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.white)
                            }
                            Button("取消") {
                                appState.cancelOnlineDownload(url: item.url)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .help(item.title)

                    Text(OnlineGalleryService.categoryLabels[item.category] ?? item.category)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    Task {
                        await appState.applyOnlineWallpaper(item, to: target)
                    }
                } label: {
                    Text(buttonTitle)
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(downloadProgress != nil || isIncompatibleWithTarget)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .zIndex(1)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08),
                    lineWidth: isHovered ? 1.5 : 1
                )
                .allowsHitTesting(false)
        )
        .shadow(color: .black.opacity(isHovered ? 0.14 : 0.04), radius: isHovered ? 8 : 3, y: 2)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    private var buttonTitle: String {
        if downloadProgress != nil { return "下载中" }
        if isIncompatibleWithTarget { return "仅视频" }
        switch target {
        case .lockScreen:
            return "设锁屏"
        case .display:
            return isCached ? "应用" : "下载"
        }
    }
}
