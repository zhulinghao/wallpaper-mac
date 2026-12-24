import SwiftUI
import WallpaperMacCore

struct HistoryView: View {
    @Environment(AppState.self) private var appState
    @State private var searchText: String = ""
    @State private var showClearConfirm: Bool = false

    private let columns = [
        GridItem(.adaptive(minimum: 250, maximum: 320), spacing: 16, alignment: .top)
    ]

    private var filteredHistory: [WallpaperEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.history }
        return appState.history.filter {
            $0.title.lowercased().contains(q) || $0.path.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("共 \(appState.history.count) 条近期记录（最多保留 80 条，自动去重）")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("搜索标题或路径...", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(width: 230)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清空历史", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .disabled(appState.history.isEmpty)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.bar)

            Divider()

            if filteredHistory.isEmpty {
                ContentUnavailableView(
                    appState.history.isEmpty ? "暂无壁纸历史记录" : "没有匹配的历史记录",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(appState.history.isEmpty ? "应用过的本地壁纸和在线壁纸会自动记录在这里" : "尝试换个关键词搜索")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(filteredHistory) { entry in
                            HistoryCardView(entry: entry)
                        }
                    }
                    .padding(24)
                }
            }
        }
        .alert("确认清空全部历史记录？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                appState.clearAllHistory()
            }
        } message: {
            Text("清空后不会影响当前正在使用的壁纸，未被引用的缓存文件可随后在「偏好设置」中清理。")
        }
    }
}

private struct HistoryCardView: View {
    @Environment(AppState.self) private var appState
    let entry: WallpaperEntry

    @State private var isHovered: Bool = false

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f
    }()

    private var formattedTime: String {
        let date = Date(timeIntervalSince1970: entry.timestamp / 1000.0)
        return Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                LocalMediaThumbnailView(entry: entry, aspectRatio: 16.0 / 9.0)

                Label(entry.type.displayName, systemImage: entry.type.systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        entry.type == .video ? Color.purple.opacity(0.86) : Color.black.opacity(0.6),
                        in: Capsule()
                    )
                    .padding(8)
            }
            .clipped()
            .contentShape(Rectangle())

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .help(entry.path)

                    HStack(spacing: 6) {
                        Text(formattedTime)
                        if !entry.fileExists {
                            Text("· 文件已丢失")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if appState.displays.count <= 1, let first = appState.displays.first {
                        Button("应用") {
                            Task { await appState.applyHistoryItem(entry, to: first.id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!entry.fileExists)
                    } else {
                        Menu("应用到...") {
                            ForEach(appState.displays) { display in
                                Button(display.isPrimary ? "\(display.label) (主屏)" : display.label) {
                                    Task { await appState.applyHistoryItem(entry, to: display.id) }
                                }
                            }
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(!entry.fileExists)
                    }

                    if entry.type == .video {
                        Button {
                            Task { await appState.setLockScreenFromEntry(entry) }
                        } label: {
                            Image(systemName: "lock.display")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(!entry.fileExists)
                        .help("设为原生动态锁屏")
                    }

                    Spacer(minLength: 4)

                    if !entry.isRemoteURL && entry.fileExists {
                        Button {
                            appState.revealInFinder(path: entry.path)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("在 Finder 中显示")
                    }

                    Button(role: .destructive) {
                        appState.deleteHistoryItem(entry)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("删除此历史记录")
                }
            }
            .padding(11)
            .zIndex(1)
        }
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHovered ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                    lineWidth: isHovered ? 1.5 : 1
                )
                .allowsHitTesting(false)
        )
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
