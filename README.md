# Wallpaper Mac v2.0 (Pure Native macOS)

轻量、极速、零 Electron 的 **纯原生 macOS 动态壁纸与动态锁屏引擎**，基于 **Swift 6 + SwiftUI + AppKit + AVFoundation + CryptoKit** 构建。

> **为什么重构为纯原生 v2.0？**
> - **体积暴减 97.7%**：Universal（`arm64 + x86_64`）完整 `.app` 仅 **~4 MB**，`.dmg` 仅 **~2.4 MB**，`.zip` 仅 **~1.9 MB**（对比 v1.1.0 Electron 版约 105 MiB）。
> - **进程与内存大幅瘦身**：单进程运行，脱离 Chromium 多进程开销，视频桌面直连 `AVPlayerLayer` 硬件解码，支持逐屏全屏遮挡自动暂停。
> - **100% 无缝升级**：直接读写 v1.1.0 同路径配置与缓存（`~/Library/Application Support/wallpaper-mac/`），原有壁纸、历史记录、在线缓存与锁屏备份零迁移成本。

---

## ✨ 核心特性

- **🎬 原生硬件加速视频壁纸**
  - 基于 `AVQueuePlayer` + `AVPlayerLooper` + `AVPlayerLayer` 硬件直出，原生无缝循环、支持独立音量、全局静音、`0.25x–2.0x` 倍速与缩放模式（铺满 / 适应 / 拉伸），且不会阻止 macOS 自动息屏。
  - 原生支持 `MP4 / MOV / M4V`；拖入 `WebM / MKV` 时如本机已安装 `ffmpeg`，会自动转码并去重缓存为 `.mp4`。
- **🖼️ 高清静态与动态图壁纸**
  - 原生支持 `JPG / PNG / WebP / HEIC / AVIF / GIF`，静态图直出 `CALayer`，动图 GIF 支持节能暂停。
- **🌐 网页 / HTML 壁纸（零常驻开销）**
  - 控制中心、图库、视频与图片渲染 **100% 原生 SwiftUI / AppKit，完全不依赖 WebView**。
  - 仅在用户主动设置本地 `.html` 或在线 `http(s)` 网页壁纸时，按需挂载 macOS 系统自带的 `WKWebView`（零打包体积，不用零内存）。
- **🔒 macOS 原生动态视频锁屏（免管理员密码）**
  - 原 `lockscreen-helper` 已直接整合进主程序（无额外子进程 CLI），接入 macOS 用户态 Aerial 通道，原生支持 **`⌃⌘Q`** / 苹果菜单「锁定屏幕」动态播放。
  - 锁屏仅针对视频生效，支持自动转码 Closed-GOP HEVC（`.mov`）、写入原生 `SourceURL` / `LastETag` 扩展属性、解锁后自动重置 `WallpaperAgent` 防止连续锁屏黑屏，以及首次修改前无损备份与一键还原。
- **🖥️ 多显示器与多桌面 (Spaces) 原生支持**
  - 自动监听显示器热插拔与分辨率变化，窗口精确锚定在 `desktopWindow + 1`（桌面图标之下、系统壁纸之上），覆盖全部桌面空间并支持直接拖拽文件到显示器卡片。
- **🔋 智能节能**
  - 电池供电自动暂停（`IOKit.ps` 实时监听）
  - 锁屏 / 休眠自动暂停（`DistributedNotificationCenter` + `NSWorkspace`）
  - 全屏应用遮挡逐屏自动暂停（`NSWindow.occlusionState`）
- **🎨 内置在线图库与本地缓存管理**
  - 内置 1,934 条精选高清静态与动态壁纸（含《影之刃零》4K 动态视频、《绝区零》《原神》《崩坏：星穹铁道》《鸣潮》），支持分类筛选、关键词搜索、增量加载、流式进度下载与 SHA-256 去重缓存复用。

---

## 🛠️ 环境要求与本地开发

- **运行环境**：macOS 14.0 (Sonoma) 及以上，支持 Apple Silicon (`arm64`) 与 Intel (`x86_64`)。
- **开发工具**：Swift 5.10+ / Xcode 15.3+（命令行工具即可，无需手建 `.xcodeproj`）。

### 常用命令

```bash
# 运行单元测试
swift test

# 开发态直接运行
swift run WallpaperMac

# 构建 Universal (arm64 + x86_64) .app、.dmg 与 .zip（输出至 dist/）
./scripts/build-app.sh

# 仅构建当前架构 .app（跳过 dmg/zip，适合快速本地调试）
ARCH_MODE=native PACKAGE_ARTIFACTS=0 ./scripts/build-app.sh
```

> 如需刷新在线画廊数据（可选，需要 Node.js 18+）：
> ```bash
> node scripts/crawler.js --pages=3
> ```

---

## ⚠️ 未签名应用首次打开说明

由于项目未使用付费 Apple 开发者证书公证，首次从 `.dmg` / `.zip` 安装打开时可能触发 macOS Gatekeeper 提示。将 `Wallpaper Mac.app` 拖入 `/Applications` 后，在终端执行：

```bash
sudo xattr -rd com.apple.quarantine /Applications/"Wallpaper Mac.app"
```

---

## 📁 工程结构

```text
Package.swift
Sources/
  WallpaperMacCore/         # 纯 Swift 核心库（可独立单测）
    Models/                 # 配置、显示器、图库与状态模型（兼容 v1 JSON）
    Utils/                  # URL/类型校验、文件名清洗、字节格式化
    Services/               # ConfigStore / CacheManager / LockScreenManager / OnlineGalleryService
    Resources/              # online-wallpapers.json
  WallpaperMac/             # macOS 原生应用入口
    App/                    # AppDelegate（单实例、菜单栏 NSStatusItem、窗口托管）
    Engine/                 # DesktopWallpaperWindow / DesktopWindowManager / SystemPowerMonitor
    State/                  # AppState (@Observable 状态协调)
    UI/                     # 纯 SwiftUI 控制中心（显示器/锁屏/图库/历史/设置）
Tests/
  WallpaperMacCoreTests/    # XCTest 单元测试
scripts/
  build-app.sh              # Universal 编译、图标生成、签名与 DMG/ZIP 打包脚本
  crawler.js                # 可选在线图库更新脚本
```

## 📄 开源协议

MIT License
