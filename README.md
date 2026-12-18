# Wallpaper Mac — Electron macOS Dynamic Wallpaper Engine

A lightweight, native-feeling macOS dynamic wallpaper engine built with Electron. Supports images, looping videos, local HTML projects, and live web URLs across multiple monitors and macOS Spaces.

## Core Features

- **Modern Control Center**: Native macOS hidden-inset dark UI with real-time 16:9 previews, drag-and-drop wallpaper assignment, per-display scaling (`cover` / `contain` / `fill`), video volume & playback rate controls, and one-click sync across all screens.
- **Rich Media Support**:
  - **Images**: JPG, JPEG, PNG, GIF, WebP, AVIF, BMP, SVG.
  - **Videos**: MP4, WebM, MKV, MOV, M4V with smooth fade-in, volume control, and speed adjustment.
  - **HTML & Web URLs**: Load local HTML projects in place (preserving relative CSS/JS/assets) or set any `http(s)://` webpage as an interactive wallpaper.
- **True macOS Desktop & Multi-Space Experience**:
  - Covers all macOS Spaces (`setVisibleOnAllWorkspaces`) with click-through desktop windows by default (optional HTML mouse interaction toggle).
  - Hot-plug display sync with automatic cleanup of disconnected monitor windows.
  - Native Retina Template menu bar icon with quick controls (Pause/Resume, Global Mute, Dynamic Lock Screen, Launch at Login, Menu-bar-only Dock hide).
- **Native Dynamic Video Lock Screen (macOS Aerial Channel)**:
  - Dedicated video-only Lock Screen configuration with **Follow Primary Video** or **Custom Lock Screen Video** mode and playback speed control.
  - Works directly with macOS system lock (`Ctrl + Cmd + Q` / Apple menu → Lock Screen) without `sudo`: allocates an unused official Aerial slot in user-space `~/Library/Application Support/com.apple.wallpaper/aerials/`, encodes clean single-track Closed-GOP HEVC `.mov`, stamps native `SourceURL`/`LastETag` attributes, recycles `WallpaperAgent` after unlock to prevent repeat-lock black screens, and supports one-click lossless restoration.
- **Smart Power Saving**: Automatically pauses dynamic video decoding on battery power, screen lock, system sleep, and pauses Dashboard previews when the window is hidden or minimized.
- **Fast Online Gallery & Streaming Cache**:
  - Incremental infinite-scroll rendering, category counts, instant search, and Static/Video filtering across 1,900+ wallpapers.
  - Streaming downloads with real-time progress bar, cancellation, idle timeout, and content/URL hash cache deduplication.
  - Built-in cache statistics and one-click cleanup for unused files.

## Installation & Usage

1. Install dependencies:
   ```bash
   pnpm install
   ```

2. Start the application:
   ```bash
   pnpm start
   ```

3. Run unit tests:
   ```bash
   pnpm test
   ```

4. Build macOS distributables (`.dmg` / `.zip` in `dist/`):
   ```bash
   pnpm run build
   ```

## Troubleshooting

### 1. "App is damaged" or "can't be opened" error

Because unsigned builds are quarantined by macOS Gatekeeper, run the following command in Terminal after moving the app to `/Applications`:

```bash
sudo xattr -rd com.apple.quarantine /Applications/"Wallpaper Mac.app"
```

### 2. Updating the Online Wallpaper Library

Run the built-in crawler script to fetch fresh HD wallpapers from Miyoushe and merge them into `src/online-wallpapers.json`:

```bash
pnpm run crawl
# Optional: specify number of pages per game (default 3)
node src/crawler.js --pages=5
```

---

# Wallpaper Mac — macOS 动态壁纸引擎

一个基于 Electron 构建的轻量级 macOS 动态壁纸引擎，支持将图片、视频、本地 HTML 项目及在线网页设置为桌面壁纸，深度适配多显示器与 macOS 多桌面（Spaces）。

## 核心功能

- **现代化控制中心**：采用 macOS 原生风格暗色界面，提供 16:9 实时预览、本地文件直接拖拽到显示器卡片设置、单屏缩放模式（填充 / 适应 / 拉伸）、视频独立音量与倍速调节、一键同步至全部屏幕。
- **丰富的媒体支持**：
  - **图片**：支持 JPG、JPEG、PNG、GIF、WebP、AVIF、BMP、SVG。
  - **视频**：支持 MP4、WebM、MKV、MOV、M4V，支持平滑淡入切换、全局/单屏静音与倍速播放。
  - **HTML / 网页 URL**：支持本地 HTML 项目原位加载（不破坏同目录相对引用的 CSS/JS/资源），也支持直接输入 `http(s)://` 网页地址作为交互壁纸。
- **macOS 原生桌面体验**：
  - 全桌面空间（Spaces）覆盖，默认鼠标穿透不干扰桌面图标与右键操作（可在设置中按需开启 HTML 桌面鼠标交互）。
  - 自动监听显示器热插拔与分辨率变化，及时回收断开显示器的后台窗口并同步刷新界面。
  - 原生 Retina Template 菜单栏图标（自动适配浅色/深色菜单栏），支持暂停/恢复、全局静音、一键动态锁屏、开机自启与仅菜单栏运行（隐藏 Dock 图标）。
- **原生动态视频锁屏（直接支持 `⌃⌘Q`）**：
  - 独立「动态锁屏配置」板块，仅支持视频壁纸，提供「跟随主屏视频」或「独立指定视频」模式与播放倍速调节。
  - 直接对接 macOS 用户态原生 Aerial 通道（免管理员密码）：自动分配未下载的官方槽位、转码纯净单轨 Closed-GOP HEVC `.mov` 并写入原生 `SourceURL` / `LastETag` 扩展属性；每次解锁后自动重置 `WallpaperAgent` 确保连续多次锁屏不黑屏，关闭或点击还原可一键无损恢复系统原配置。
- **智能节能降耗**：
  - 支持电池供电、锁屏、系统休眠时自动暂停动态视频解码，插回电源或解锁后自动恢复。
  - 控制中心窗口关闭/最小化时自动暂停预览区视频，避免后台双重解码耗电。
- **高速在线图库与流式缓存**：
  - 内置 1,900+ 精选游戏与动漫壁纸，支持关键词实时搜索、静态/动态筛选与增量分页滚动加载，流畅不卡顿。
  - 流式下载不占大内存，支持实时进度条、随时取消与按内容/URL 哈希自动去重复用。
  - 内置磁盘缓存统计、一键清理未使用的闲置缓存及在 Finder 中快速打开缓存目录。

## 安装与运行

1. 安装依赖：
   ```bash
   pnpm install
   ```

2. 启动应用：
   ```bash
   pnpm start
   ```

3. 运行单元测试：
   ```bash
   pnpm test
   ```

4. 打包 macOS 应用（产物位于 `dist/` 目录）：
   ```bash
   pnpm run build
   ```

## 常见问题 (Troubleshooting)

### 1. 提示“应用已损坏”或“无法打开”

如果未签名打包的应用被 macOS Gatekeeper 拦截，请在终端中执行：

```bash
sudo xattr -rd com.apple.quarantine /Applications/"Wallpaper Mac.app"
```

### 2. 更新在线壁纸库

运行内置爬虫脚本从米游社抓取最新高清壁纸并原子合并写入 `src/online-wallpapers.json`：

```bash
pnpm run crawl
# 可选：自定义每个游戏的抓取页数（默认 3 页）
node src/crawler.js --pages=5
```
