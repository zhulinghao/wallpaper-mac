import SwiftUI
import WallpaperMacCore

struct DashboardView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState

        ZStack(alignment: .bottom) {
            NavigationSplitView {
                sidebarContent(selection: $state.selectedTab)
                    .navigationSplitViewColumnWidth(min: 196, ideal: 210, max: 235)
            } detail: {
                Group {
                    switch appState.selectedTab {
                    case .displays:
                        DisplaysView()
                    case .lockScreen:
                        LockScreenView()
                    case .gallery:
                        OnlineGalleryView()
                    case .history:
                        HistoryView()
                    case .settings:
                        SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(appState.selectedTab.title)
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        appState.togglePause()
                    } label: {
                        Label(
                            appState.playbackState.effectivelyPaused ? "恢复播放" : "暂停播放",
                            systemImage: appState.playbackState.effectivelyPaused ? "play.fill" : "pause.fill"
                        )
                    }
                    .help("暂停或恢复全部动态壁纸")

                    Button {
                        appState.toggleGlobalMute()
                    } label: {
                        Label(
                            appState.settings.globalMuted ? "取消静音" : "全局静音",
                            systemImage: appState.settings.globalMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
                        )
                    }
                    .help(appState.settings.globalMuted ? "当前已全局静音，点击取消静音" : "点击开启全局静音")

                    Button {
                        appState.syncDisplaysNow()
                        appState.showToast("已重新同步 \(appState.displays.count) 台显示器", style: .info)
                    } label: {
                        Label("刷新屏幕", systemImage: "arrow.clockwise")
                    }
                    .help("重新检测并同步显示器布局")
                }
            }

            if let toast = appState.toast {
                ToastBannerView(toast: toast)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: appState.toast?.id)
        .frame(minWidth: 920, minHeight: 620)
    }

    private func sidebarContent(selection: Binding<SidebarTab>) -> some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                Section("壁纸引擎") {
                    sidebarRow(for: .displays)
                    sidebarRow(for: .lockScreen)
                }

                Section("资源库") {
                    sidebarRow(for: .gallery)
                    sidebarRow(for: .history)
                }

                Section("应用") {
                    sidebarRow(for: .settings)
                }
            }
            .listStyle(.sidebar)

            Divider()

            sidebarStatusFooter
                .padding(12)
        }
    }

    private func sidebarRow(for tab: SidebarTab) -> some View {
        HStack(spacing: 8) {
            Label(tab.title, systemImage: tab.systemImage)
            Spacer(minLength: 4)
            if let badge = sidebarBadge(for: tab) {
                Text(badge)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(tab == .lockScreen && appState.lockScreen.enabled ? Color.green : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (tab == .lockScreen && appState.lockScreen.enabled
                            ? Color.green.opacity(0.14)
                            : Color.primary.opacity(0.07)),
                        in: Capsule()
                    )
            }
        }
        .tag(tab)
    }

    private var sidebarStatusFooter: some View {
        let paused = appState.playbackState.effectivelyPaused
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(paused ? Color.orange : Color.green)
                    .frame(width: 8, height: 8)
                Text(appState.statusBannerText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(paused ? Color.orange : Color.primary)
                Spacer()
                Text("v2.0")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                Label("\(appState.displays.count) 屏", systemImage: "display")
                Text("·")
                Label(appState.settings.globalMuted ? "静音" : "有声", systemImage: appState.settings.globalMuted ? "speaker.slash" : "speaker.wave.2")
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sidebarBadge(for tab: SidebarTab) -> String? {
        switch tab {
        case .displays:
            return "\(appState.displays.count)"
        case .lockScreen:
            return appState.lockScreen.enabled ? "已开" : nil
        case .gallery:
            return "\(appState.galleryService.items.count)"
        case .history:
            return appState.history.isEmpty ? nil : "\(appState.history.count)"
        case .settings:
            return nil
        }
    }
}

private struct ToastBannerView: View {
    let toast: ToastMessage

    private var iconName: String {
        switch toast.style {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch toast.style {
        case .info: return .blue
        case .success: return .green
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(tint)
            Text(toast.text)
                .font(.callout.weight(.medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
    }
}
