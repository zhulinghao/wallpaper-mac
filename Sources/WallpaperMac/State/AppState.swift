import AppKit
import Foundation
import Observation
import ServiceManagement
import WallpaperMacCore

enum SidebarTab: String, CaseIterable, Identifiable {
    case displays
    case lockScreen
    case gallery
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .displays: return "显示器壁纸"
        case .lockScreen: return "动态锁屏"
        case .gallery: return "在线图库"
        case .history: return "历史记录"
        case .settings: return "偏好设置"
        }
    }

    var systemImage: String {
        switch self {
        case .displays: return "display.2"
        case .lockScreen: return "lock.display"
        case .gallery: return "photo.on.rectangle.angled"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        }
    }
}

enum GalleryApplyTarget: Hashable {
    case display(String)
    case lockScreen
}

struct ToastMessage: Equatable, Identifiable {
    enum Style {
        case info, success, error
    }
    let id = UUID()
    let text: String
    let style: Style
}

@MainActor
@Observable
final class AppState {
    let userDataDir: URL
    let configStore: ConfigStore
    let cacheManager: CacheManager
    let lockScreenManager: LockScreenManager
    let galleryService: OnlineGalleryService
    let desktopManager: DesktopWindowManager
    let powerMonitor: SystemPowerMonitor

    var selectedTab: SidebarTab = .displays
    var galleryTarget: GalleryApplyTarget = .lockScreen
    var galleryTypeFilter: MediaType? = nil

    var displays: [DisplayInfo] = []
    var currentWallpapers: [String: WallpaperEntry] = [:]
    var history: [WallpaperEntry] = []
    var settings: AppSettings = .default
    var lockScreen: LockScreenConfig = .default
    var lockScreenStatus: LockScreenStatus = LockScreenStatus()
    var playbackState: PlaybackState = PlaybackState()
    var cacheStats: CacheStats
    var cachedURLHashes: Set<String> = []

    var activeDownloads: [String: DownloadProgress] = [:] // keyed by item URL
    var isSyncingLockScreen: Bool = false
    var toast: ToastMessage? = nil

    var onMenuStateNeedsRefresh: (() -> Void)?

    private var systemPauseReasons: Set<SystemPauseReason> = []
    private var isScreenCurrentlyLocked: Bool = false
    private var lastUnlockAgentResetAt: Date = .distantPast
    private var wakeRestoreTasks: [Task<Void, Never>] = []
    private var displaySyncTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?

    init(
        userDataDir: URL = MediaUtils.userDataDirectory()
    ) {
        self.userDataDir = userDataDir
        self.configStore = ConfigStore(configURL: userDataDir.appendingPathComponent("wallpaper-config.json"))
        self.cacheManager = CacheManager(cacheDir: userDataDir.appendingPathComponent("wallpaper_cache", isDirectory: true))
        self.lockScreenManager = LockScreenManager(userDataDir: userDataDir)
        self.galleryService = OnlineGalleryService()
        self.desktopManager = DesktopWindowManager()
        self.powerMonitor = SystemPowerMonitor()
        self.cacheStats = CacheStats(cacheDir: userDataDir.appendingPathComponent("wallpaper_cache", isDirectory: true))

        reloadAllFromStore()
        if let primary = desktopManager.primaryDisplayId() {
            galleryTarget = .display(primary)
        }
    }

    func start() {
        applyDockPolicy()
        setupPowerMonitoring()
        setupScreenMonitoring()
        reconcilePowerPauseReasons()
        syncDisplaysNow()
        refreshCacheStats()

        // Auto-upgrade existing Aerial slot to latest encoding/xattr version if needed
        let slot = lockScreenManager.getAllocatedAerialSlotMeta()
        if lockScreen.enabled,
           lockScreenManager.isNativeAerialSupported(),
           (slot == nil || slot?.encodingVersion != LockScreenManager.encodingVersion),
           resolvedEffectiveLockScreenEntry() != nil {
            Task {
                await syncLockScreenIfEnabled(silent: true)
            }
        }
    }

    func shutdown() {
        cancelWakeRestoreTasks()
        displaySyncTask?.cancel()
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        powerMonitor.stop()
        desktopManager.teardownAll()
    }

    // MARK: - Derived State

    func resolvedEffectiveLockScreenEntry() -> WallpaperEntry? {
        if lockScreen.mode == .custom {
            if let custom = lockScreen.customWallpaper, custom.type == .video {
                return custom
            }
            return nil
        }
        if let primaryId = desktopManager.primaryDisplayId(),
           let primary = currentWallpapers[primaryId],
           primary.type == .video {
            return primary
        }
        return currentWallpapers.values.first(where: { $0.type == .video })
    }

    var statusBannerText: String {
        if playbackState.effectivelyPaused {
            if playbackState.userPaused { return "已暂停" }
            if let first = playbackState.systemPauseReasons.first {
                return first.displayName
            }
            return "节能暂停"
        }
        return "运行中"
    }

    func displayLabel(for displayId: String) -> String {
        displays.first(where: { $0.id == displayId })?.label ?? "显示器 \(displayId)"
    }

    func isOnlineItemCached(_ item: OnlineWallpaperItem) -> Bool {
        let h = cacheManager.urlHash(for: item.url)
        return !h.isEmpty && cachedURLHashes.contains(h)
    }

    // MARK: - Reload & Sync

    private func reloadAllFromStore() {
        currentWallpapers = configStore.getCurrent()
        history = configStore.getHistory()
        settings = configStore.getSettings()
        lockScreen = configStore.getLockScreen()
        lockScreenStatus = lockScreenManager.getStatus()
        refreshPlaybackState()
    }

    func refreshCacheStats() {
        let refs = configStore.referencedPaths()
        cacheStats = cacheManager.getCacheStats(referencedPaths: refs)
        cachedURLHashes = cacheManager.cachedURLHashSet()
    }

    func syncDisplaysNow() {
        displays = desktopManager.currentDisplays()
        if case .display(let id) = galleryTarget, !displays.contains(where: { $0.id == id }) {
            if let primary = displays.first(where: { $0.isPrimary }) ?? displays.first {
                galleryTarget = .display(primary.id)
            }
        }
        desktopManager.syncDisplays(
            entries: currentWallpapers,
            playback: playbackState,
            pauseOnFullscreen: settings.pauseOnFullscreen,
            interactiveHtml: settings.interactiveHtml
        )
        onMenuStateNeedsRefresh?()
    }

    private func refreshPlaybackState() {
        playbackState = PlaybackState(
            userPaused: settings.paused,
            systemPauseReasons: systemPauseReasons,
            globalMuted: settings.globalMuted
        )
        desktopManager.updatePlaybackState(playbackState, pauseOnFullscreen: settings.pauseOnFullscreen)
        onMenuStateNeedsRefresh?()
    }

    // MARK: - Display Wallpaper Actions

    func setLocalWallpaper(displayId: String, fileURL: URL, title: String? = nil) async {
        let path = fileURL.path
        let mediaType = MediaUtils.inferMediaType(path)
        do {
            let cachedPath = try await cacheManager.cacheLocalResource(sourcePath: path, type: mediaType)
            let entry = WallpaperEntry(
                path: cachedPath,
                type: mediaType,
                title: title ?? MediaUtils.deriveDefaultTitle(path)
            )
            let saved = try configStore.setDisplayWallpaper(displayId: displayId, entry: entry)
            reloadAllFromStore()
            desktopManager.updateDisplay(displayId: displayId, entry: saved)
            refreshCacheStats()
            showToast("已将「\(saved.title)」应用到 \(displayLabel(for: displayId))", style: .success)

            if shouldAutoSyncLockScreen(forDisplayId: displayId, entry: saved) {
                await syncLockScreenIfEnabled(silent: true)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func setWebWallpaper(displayId: String, rawURL: String, title: String? = nil) async {
        do {
            let validURL = try MediaUtils.validateRemoteURL(rawURL)
            let entry = WallpaperEntry(
                path: validURL.absoluteString,
                type: .html,
                title: title
            )
            let saved = try configStore.setDisplayWallpaper(displayId: displayId, entry: entry)
            reloadAllFromStore()
            desktopManager.updateDisplay(displayId: displayId, entry: saved)
            showToast("已应用网页壁纸「\(saved.title)」", style: .success)
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func applyHistoryItem(_ entry: WallpaperEntry, to displayId: String) async {
        guard entry.fileExists else {
            showToast("源文件已不存在，无法应用", style: .error)
            return
        }
        do {
            let saved = try configStore.setDisplayWallpaper(displayId: displayId, entry: entry)
            reloadAllFromStore()
            desktopManager.updateDisplay(displayId: displayId, entry: saved)
            showToast("已恢复「\(saved.title)」到 \(displayLabel(for: displayId))", style: .success)

            if shouldAutoSyncLockScreen(forDisplayId: displayId, entry: saved) {
                await syncLockScreenIfEnabled(silent: true)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func updateDisplayOptions(displayId: String, fit: FitMode? = nil, volume: Double? = nil, playbackRate: Double? = nil) {
        do {
            if let updated = try configStore.updateDisplayOptions(
                displayId: displayId,
                fit: fit,
                volume: volume,
                playbackRate: playbackRate
            ) {
                reloadAllFromStore()
                desktopManager.updateDisplay(displayId: displayId, entry: updated)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func clearDisplayWallpaper(_ displayId: String) {
        do {
            _ = try configStore.clearDisplayWallpaper(displayId)
            reloadAllFromStore()
            desktopManager.updateDisplay(displayId: displayId, entry: nil)
            refreshCacheStats()
            showToast("已清除 \(displayLabel(for: displayId)) 壁纸", style: .info)
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    // MARK: - Online Gallery Actions

    func openGallery(for target: GalleryApplyTarget) {
        galleryTarget = target
        if target == .lockScreen {
            galleryTypeFilter = .video
        } else {
            galleryTypeFilter = nil
        }
        selectedTab = .gallery
    }

    func applyOnlineWallpaper(_ item: OnlineWallpaperItem, to target: GalleryApplyTarget) async {
        if target == .lockScreen && item.type != .video {
            showToast("动态锁屏仅支持视频壁纸，请选择动态视频", style: .error)
            return
        }
        if activeDownloads[item.url] != nil { return }

        let downloadId = "dl_\(cacheManager.urlHash(for: item.url))_\(Int(Date().timeIntervalSince1970))"
        activeDownloads[item.url] = DownloadProgress(
            downloadId: downloadId,
            url: item.url,
            receivedBytes: 0,
            totalBytes: 0,
            percent: nil,
            cached: false
        )

        defer {
            activeDownloads.removeValue(forKey: item.url)
        }

        do {
            let result = try await cacheManager.downloadRemoteResource(
                rawURL: item.url,
                downloadId: downloadId
            ) { [weak self] progress in
                Task { @MainActor in
                    self?.activeDownloads[item.url] = progress
                }
            }
            refreshCacheStats()

            let entry = WallpaperEntry(
                path: result.filePath,
                type: item.type,
                title: item.title,
                sourceUrl: item.url
            )

            switch target {
            case .display(let displayId):
                let saved = try configStore.setDisplayWallpaper(displayId: displayId, entry: entry)
                reloadAllFromStore()
                desktopManager.updateDisplay(displayId: displayId, entry: saved)
                refreshCacheStats()
                let suffix = result.cached ? "（复用本地缓存）" : ""
                showToast("已将「\(item.title)」应用到 \(displayLabel(for: displayId))\(suffix)", style: .success)
                if shouldAutoSyncLockScreen(forDisplayId: displayId, entry: saved) {
                    await syncLockScreenIfEnabled(silent: true)
                }

            case .lockScreen:
                try configStore.setLockScreenCustomWallpaper(entry)
                if !configStore.getLockScreen().enabled {
                    try configStore.updateLockScreen(enabled: true)
                }
                reloadAllFromStore()
                refreshCacheStats()
                await syncLockScreenIfEnabled(silent: false)
            }
        } catch CacheError.cancelled {
            showToast("已取消下载「\(item.title)」", style: .info)
        } catch {
            showToast("下载或应用失败：\(error.localizedDescription)", style: .error)
        }
    }

    func cancelOnlineDownload(url: String) {
        if let progress = activeDownloads[url] {
            cacheManager.cancelDownload(downloadId: progress.downloadId)
        }
    }

    // MARK: - Playback & Settings

    func togglePause() {
        if playbackState.effectivelyPaused && !playbackState.userPaused {
            systemPauseReasons.remove(.onBattery)
            refreshPlaybackState()
            showToast("已恢复动态壁纸播放", style: .info)
            return
        }
        updateSettings { $0.paused.toggle() }
    }

    func toggleGlobalMute() {
        updateSettings { $0.globalMuted.toggle() }
    }

    func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        let prev = settings
        do {
            let next = try configStore.updateSettings(mutate)
            settings = next

            if prev.launchAtLogin != next.launchAtLogin {
                applyLaunchAtLogin(next.launchAtLogin)
            }
            if prev.hideDockIcon != next.hideDockIcon {
                applyDockPolicy()
            }
            if prev.interactiveHtml != next.interactiveHtml {
                desktopManager.updateInteractiveHtml(next.interactiveHtml)
            }
            reconcilePowerPauseReasons()
            refreshPlaybackState()
        } catch {
            showToast("保存设置失败：\(error.localizedDescription)", style: .error)
        }
    }

    private func applyDockPolicy() {
        NSApp.setActivationPolicy(settings.hideDockIcon ? .accessory : .regular)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showToast("更新开机自启失败（建议将应用移至「应用程序」目录后重试）", style: .error)
        }
    }

    // MARK: - Dynamic Lock Screen

    func setLockScreenEnabled(_ enabled: Bool) async {
        let prev = lockScreen.enabled
        guard prev != enabled else { return }

        do {
            try configStore.updateLockScreen(enabled: enabled)
            reloadAllFromStore()

            if enabled {
                await syncLockScreenIfEnabled(silent: false, revertOnFailure: true)
            } else {
                isSyncingLockScreen = true
                defer { isSyncingLockScreen = false }
                let restored = await lockScreenManager.restoreSystemDefault()
                reassertWallpaperWindowsSoon()
                lockScreenStatus = lockScreenManager.getStatus()
                onMenuStateNeedsRefresh?()
                showToast(restored ? "已关闭动态锁屏并还原系统默认" : "已关闭动态锁屏", style: .info)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func updateLockScreen(mode: LockScreenMode? = nil, playbackRate: Double? = nil) async {
        do {
            try configStore.updateLockScreen(mode: mode, playbackRate: playbackRate)
            reloadAllFromStore()
            if lockScreen.enabled {
                await syncLockScreenIfEnabled(silent: false)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func setLockScreenLocalVideo(fileURL: URL, title: String? = nil) async {
        let path = fileURL.path
        let type = MediaUtils.inferMediaType(path)
        guard type == .video else {
            showToast("动态锁屏仅支持视频格式（MP4 / MOV / M4V / WebM / MKV）", style: .error)
            return
        }
        do {
            let cachedPath = try await cacheManager.cacheLocalResource(sourcePath: path, type: .video)
            let entry = WallpaperEntry(
                path: cachedPath,
                type: .video,
                title: title ?? MediaUtils.deriveDefaultTitle(path)
            )
            try configStore.setLockScreenCustomWallpaper(entry)
            reloadAllFromStore()
            refreshCacheStats()
            if lockScreen.enabled {
                await syncLockScreenIfEnabled(silent: false)
            } else {
                showToast("已指定锁屏视频「\(entry.title)」，打开上方开关即可同步生效", style: .success)
            }
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func setLockScreenFromEntry(_ entry: WallpaperEntry) async {
        guard entry.type == .video else {
            showToast("动态锁屏仅支持视频壁纸", style: .error)
            return
        }
        guard entry.fileExists else {
            showToast("视频文件已不存在", style: .error)
            return
        }
        do {
            try configStore.setLockScreenCustomWallpaper(entry)
            if !configStore.getLockScreen().enabled {
                try configStore.updateLockScreen(enabled: true)
            }
            reloadAllFromStore()
            await syncLockScreenIfEnabled(silent: false)
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func syncLockScreenNow() async {
        if !lockScreen.enabled {
            _ = try? configStore.updateLockScreen(enabled: true)
            reloadAllFromStore()
        }
        await syncLockScreenIfEnabled(silent: false)
    }

    func previewLockScreen() async {
        let status = lockScreenManager.getStatus()
        if !lockScreen.enabled || status.aerialSlotAssetId == nil {
            _ = try? configStore.updateLockScreen(enabled: true)
            reloadAllFromStore()
            let ok = await syncLockScreenIfEnabled(silent: false, revertOnFailure: true)
            guard ok else { return }
        }
        do {
            try await lockScreenManager.previewNativeLockScreen()
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func restoreSystemLockScreen() async {
        isSyncingLockScreen = true
        defer { isSyncingLockScreen = false }
        _ = try? configStore.updateLockScreen(enabled: false)
        let restored = await lockScreenManager.restoreSystemDefault()
        reassertWallpaperWindowsSoon()
        reloadAllFromStore()
        showToast(restored ? "已无损还原系统默认锁屏与壁纸配置" : "已关闭动态锁屏（未发现历史备份）", style: .success)
    }

    @discardableResult
    private func syncLockScreenIfEnabled(silent: Bool, revertOnFailure: Bool = false) async -> Bool {
        guard lockScreen.enabled else { return false }
        isSyncingLockScreen = true
        defer { isSyncingLockScreen = false }

        do {
            let effective = resolvedEffectiveLockScreenEntry()
            let result = try await lockScreenManager.apply(lockConfig: lockScreen, resolvedEntry: effective)
            reassertWallpaperWindowsSoon()
            lockScreenStatus = lockScreenManager.getStatus()
            onMenuStateNeedsRefresh?()
            if !silent {
                let title = result.activeTitle ?? "当前视频"
                showToast("动态锁屏已同步「\(title)」，按 ⌃⌘Q 即可实时生效", style: .success)
            }
            return true
        } catch {
            if revertOnFailure {
                _ = try? configStore.updateLockScreen(enabled: false)
                reloadAllFromStore()
            }
            showToast(error.localizedDescription, style: .error)
            return false
        }
    }

    private func shouldAutoSyncLockScreen(forDisplayId displayId: String, entry: WallpaperEntry) -> Bool {
        guard lockScreen.enabled, lockScreen.mode == .followPrimary, entry.type == .video else {
            return false
        }
        if let primaryId = desktopManager.primaryDisplayId() {
            return primaryId == displayId
        }
        return true
    }

    // MARK: - History & Cache

    func deleteHistoryItem(_ entry: WallpaperEntry) {
        do {
            _ = try configStore.deleteHistoryItem(path: entry.path)
            let stillInUse = configStore.isPathInUse(entry.path)
            cacheManager.removeFileIfCachedAndUnused(entry.path, isInUse: stillInUse)
            reloadAllFromStore()
            refreshCacheStats()
            showToast("已移除历史记录", style: .info)
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func clearAllHistory() {
        do {
            try configStore.clearHistory()
            reloadAllFromStore()
            refreshCacheStats()
            showToast("已清空历史记录", style: .info)
        } catch {
            showToast(error.localizedDescription, style: .error)
        }
    }

    func cleanupUnusedCache() {
        let refs = configStore.referencedPaths()
        let res = cacheManager.cleanupUnusedCache(referencedPaths: refs)
        refreshCacheStats()
        if res.removedCount > 0 {
            showToast("已清理 \(res.removedCount) 个闲置缓存文件，释放 \(MediaUtils.formatBytes(res.freedBytes))", style: .success)
        } else {
            showToast("没有可清理的闲置缓存", style: .info)
        }
    }

    func openCacheInFinder() {
        cacheManager.ensureCacheDir()
        NSWorkspace.shared.open(cacheManager.cacheDir)
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            showToast("文件已不存在", style: .error)
        }
    }

    // MARK: - Power, Lock/Unlock & Display Lifecycle

    private func setupPowerMonitoring() {
        powerMonitor.onBatteryChanged = { [weak self] onBattery in
            guard let self else { return }
            if onBattery && self.settings.pauseOnBattery {
                self.systemPauseReasons.insert(.onBattery)
            } else {
                self.systemPauseReasons.remove(.onBattery)
            }
            self.refreshPlaybackState()
        }

        powerMonitor.onScreenLocked = { [weak self] in
            guard let self else { return }
            self.isScreenCurrentlyLocked = true
            self.cancelWakeRestoreTasks()
            if self.settings.pauseOnScreenLock {
                self.systemPauseReasons.insert(.screenLocked)
                self.refreshPlaybackState()
            }
        }

        powerMonitor.onScreenUnlocked = { [weak self] in
            guard let self else { return }
            self.isScreenCurrentlyLocked = false
            self.systemPauseReasons.remove(.screenLocked)
            self.restoreWallpaperWindowsAfterWake()
        }

        powerMonitor.onSystemWillSleep = { [weak self] in
            guard let self else { return }
            self.isScreenCurrentlyLocked = true
            self.cancelWakeRestoreTasks()
            if self.settings.pauseOnScreenLock {
                self.systemPauseReasons.insert(.suspended)
                self.refreshPlaybackState()
            }
        }

        powerMonitor.onSystemDidWake = { [weak self] in
            guard let self else { return }
            self.isScreenCurrentlyLocked = false
            self.systemPauseReasons.remove(.suspended)
            self.restoreWallpaperWindowsAfterWake()
        }

        powerMonitor.start()
    }

    private func setupScreenMonitoring() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.scheduleDisplaySync()
            }
        }
    }

    private func scheduleDisplaySync() {
        displaySyncTask?.cancel()
        displaySyncTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self.syncDisplaysNow()
        }
    }

    private func reconcilePowerPauseReasons() {
        if settings.pauseOnBattery && SystemPowerMonitor.isCurrentlyOnBattery() {
            systemPauseReasons.insert(.onBattery)
        } else {
            systemPauseReasons.remove(.onBattery)
        }
        if !settings.pauseOnScreenLock {
            systemPauseReasons.remove(.screenLocked)
            systemPauseReasons.remove(.suspended)
        }
    }

    private func cancelWakeRestoreTasks() {
        for t in wakeRestoreTasks { t.cancel() }
        wakeRestoreTasks.removeAll()
    }

    private func reassertWallpaperWindowsSoon() {
        for ms in [350, 1100] {
            let t = Task {
                try? await Task.sleep(for: .milliseconds(ms))
                guard !Task.isCancelled else { return }
                self.desktopManager.reassertWindows()
            }
            wakeRestoreTasks.append(t)
        }
    }

    private func restoreWallpaperWindowsAfterWake() {
        cancelWakeRestoreTasks()

        let runRestore = { [weak self] in
            guard let self, !self.isScreenCurrentlyLocked else { return }
            self.syncDisplaysNow()
            self.desktopManager.reassertWindows()
            self.refreshPlaybackState()
        }

        runRestore()
        for ms in [600, 1600] {
            let t = Task {
                try? await Task.sleep(for: .milliseconds(ms))
                guard !Task.isCancelled else { return }
                runRestore()
            }
            wakeRestoreTasks.append(t)
        }

        // Restart WallpaperAgent 450ms after unlock so launchd cleanly respawns BOTH
        // WallpaperAgent and WallpaperAerialsExtension, preventing black screens on repeat Ctrl+Cmd+Q locks.
        if lockScreen.enabled {
            let agentResetTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, !self.isScreenCurrentlyLocked else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastUnlockAgentResetAt) >= 2.5 else { return }
                self.lastUnlockAgentResetAt = now
                _ = await self.lockScreenManager.restartWallpaperAgent()
                self.reassertWallpaperWindowsSoon()
            }
            wakeRestoreTasks.append(agentResetTask)
        }
    }

    // MARK: - Toast

    func showToast(_ text: String, style: ToastMessage.Style = .info) {
        toastDismissTask?.cancel()
        toast = ToastMessage(text: text, style: style)
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            self.toast = nil
        }
    }
}
