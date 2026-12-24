import AppKit
import SwiftUI
import WallpaperMacCore

struct SettingsView: View {
    @Environment(AppState.self) private var appState

    private var activeBytes: Int64 {
        max(0, appState.cacheStats.totalBytes - appState.cacheStats.unusedBytes)
    }

    private var unusedFraction: Double {
        guard appState.cacheStats.totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(appState.cacheStats.unusedBytes) / Double(appState.cacheStats.totalBytes)))
    }

    var body: some View {
        Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { appState.settings.pauseOnBattery },
                        set: { v in appState.updateSettings { $0.pauseOnBattery = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("使用电池供电时自动暂停动态壁纸")
                            Text("拔掉电源时自动暂停视频解码，接回电源后自动恢复播放")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { appState.settings.pauseOnScreenLock },
                        set: { v in appState.updateSettings { $0.pauseOnScreenLock = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("锁屏或系统休眠时自动暂停")
                            Text("屏幕锁定或休眠期间停止桌面视频渲染，降低后台功耗")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { appState.settings.pauseOnFullscreen },
                        set: { v in appState.updateSettings { $0.pauseOnFullscreen = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("桌面被全屏应用完全遮挡时自动暂停")
                            Text("基于 macOS 原生窗口遮挡检测（逐屏生效），切回桌面瞬间无感续播")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Label("智能节能与播放", systemImage: "bolt.shield")
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { appState.settings.launchAtLogin },
                        set: { v in appState.updateSettings { $0.launchAtLogin = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开机自启动")
                            Text("登录 macOS 时自动在后台运行并恢复上次壁纸配置")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { appState.settings.hideDockIcon },
                        set: { v in appState.updateSettings { $0.hideDockIcon = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("仅菜单栏运行（隐藏 Dock 图标）")
                            Text("隐藏程序坞图标，可随时从屏幕顶部菜单栏图标打开控制中心")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { appState.settings.interactiveHtml },
                        set: { v in appState.updateSettings { $0.interactiveHtml = v } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("允许网页壁纸响应鼠标交互")
                            Text("开启后交互式 HTML 壁纸可接收点击事件；关闭时完全鼠标穿透，不干扰桌面图标")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Label("系统行为", systemImage: "macwindow")
                }

                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("总缓存占用")
                                    .font(.callout.weight(.medium))
                                Text("\(appState.cacheStats.totalFiles) 个文件 · 在用 \(MediaUtils.formatBytes(activeBytes)) / 闲置 \(MediaUtils.formatBytes(appState.cacheStats.unusedBytes))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(MediaUtils.formatBytes(appState.cacheStats.totalBytes))
                                .font(.headline.monospacedDigit())
                        }

                        // Compact storage proportion bar
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                if appState.cacheStats.totalBytes > 0 {
                                    HStack(spacing: 2) {
                                        Capsule()
                                            .fill(Color.accentColor)
                                            .frame(width: max(4, geo.size.width * (1.0 - unusedFraction)))
                                        if unusedFraction > 0.01 {
                                            Capsule()
                                                .fill(Color.orange.opacity(0.85))
                                                .frame(width: max(4, geo.size.width * unusedFraction - 2))
                                        }
                                    }
                                }
                            }
                        }
                        .frame(height: 7)

                        HStack(spacing: 10) {
                            HStack(spacing: 12) {
                                legendDot(color: .accentColor, text: "正在使用")
                                legendDot(color: .orange, text: "可清理 (\(appState.cacheStats.unusedFiles))")
                            }
                            Spacer()
                            Button("刷新") {
                                appState.refreshCacheStats()
                            }
                            Button("打开目录") {
                                appState.openCacheInFinder()
                            }
                            Button("清理闲置缓存") {
                                appState.cleanupUnusedCache()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(appState.cacheStats.unusedFiles == 0)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Label("磁盘缓存管理", systemImage: "internaldrive")
                }

                Section {
                    HStack(spacing: 14) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("Wallpaper Mac")
                                    .font(.headline)
                                Text("v2.0.0 Native")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Text("纯原生 Swift + SwiftUI + AppKit + AVFoundation 架构 · 零 Electron 运行时 · 兼容 v1 配置与缓存")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                } header: {
                    Label("关于", systemImage: "info.circle")
                }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            appState.refreshCacheStats()
        }
    }

    private func legendDot(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
