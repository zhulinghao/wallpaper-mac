import AppKit
import SwiftUI
import WallpaperMacCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let reopenNotificationName = Notification.Name("com.wallpaper.mac.reopenDashboard")

    private var appState: AppState!
    private var dashboardWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var isQuitting: Bool = false
    private var reopenObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if checkAndActivateExistingInstance() {
            NSApp.terminate(nil)
            return
        }

        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.reopenNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.showDashboardWindow()
            }
        }

        setupMainMenu()

        appState = AppState()
        appState.onMenuStateNeedsRefresh = { [weak self] in
            self?.refreshStatusItemMenu()
        }

        setupStatusItem()
        appState.start()
        showDashboardWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboardWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        isQuitting = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = reopenObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            reopenObserver = nil
        }
        appState?.shutdown()
    }

    // MARK: - Single Instance

    private func checkAndActivateExistingInstance() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
            return false
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != me }
        guard !others.isEmpty else { return false }

        DistributedNotificationCenter.default().post(
            name: Self.reopenNotificationName,
            object: nil
        )
        others.first?.activate(options: [.activateAllWindows])
        return true
    }

    // MARK: - Dashboard Window

    func showDashboardWindow() {
        if let win = dashboardWindow {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            appState.desktopManager.reassertWindows()
            return
        }

        let rootView = DashboardView().environment(appState)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Wallpaper Mac"
        window.titlebarAppearsTransparent = false
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 920, height: 620)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = hostingController
        if !window.setFrameUsingName("WallpaperMacDashboardWindow") {
            window.setContentSize(NSSize(width: 1180, height: 760))
            window.center()
        }
        window.setFrameAutosaveName("WallpaperMacDashboardWindow")

        self.dashboardWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !isQuitting {
            sender.orderOut(nil)
            ThumbnailLoader.shared.clearMemoryCache()
            return false
        }
        return true
    }

    // MARK: - Menu Bar Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.statusItem = item
        refreshStatusItemMenu()
    }

    private func refreshStatusItemMenu() {
        guard let item = statusItem, let state = appState else { return }

        let paused = state.playbackState.effectivelyPaused
        if let button = item.button {
            let symbolName = paused ? "pause.circle" : "photo.tv"
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Wallpaper Mac")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
            button.toolTip = paused ? "Wallpaper Mac（\(state.statusBannerText)）" : "Wallpaper Mac（运行中）"
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "打开控制中心", action: #selector(menuOpenDashboard), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let lockItem = NSMenuItem(title: "启用原生动态锁屏 (⌃⌘Q)", action: #selector(menuToggleLockScreen), keyEquivalent: "")
        lockItem.target = self
        lockItem.state = state.lockScreen.enabled ? .on : .off
        lockItem.isEnabled = state.lockScreenStatus.supported && !state.isSyncingLockScreen
        menu.addItem(lockItem)

        menu.addItem(.separator())

        let pauseTitle: String
        if paused {
            pauseTitle = state.playbackState.userPaused ? "恢复动态壁纸" : "恢复动态壁纸（\(state.statusBannerText)）"
        } else {
            pauseTitle = "暂停动态壁纸"
        }
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(menuTogglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let muteItem = NSMenuItem(
            title: state.settings.globalMuted ? "取消全局静音" : "开启全局静音",
            action: #selector(menuToggleMute),
            keyEquivalent: ""
        )
        muteItem.target = self
        menu.addItem(muteItem)

        let refreshItem = NSMenuItem(title: "刷新显示器布局", action: #selector(menuRefreshDisplays), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "开机自启动", action: #selector(menuToggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = state.settings.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        let dockItem = NSMenuItem(title: "仅菜单栏运行（隐藏 Dock 图标）", action: #selector(menuToggleHideDock), keyEquivalent: "")
        dockItem.target = self
        dockItem.state = state.settings.hideDockIcon ? .on : .off
        menu.addItem(dockItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Wallpaper Mac", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
    }

    // MARK: - Menu Actions

    @objc private func menuOpenDashboard() {
        showDashboardWindow()
    }

    @objc private func menuToggleLockScreen() {
        let next = !appState.lockScreen.enabled
        Task {
            await appState.setLockScreenEnabled(next)
        }
    }

    @objc private func menuTogglePause() {
        appState.togglePause()
    }

    @objc private func menuToggleMute() {
        appState.toggleGlobalMute()
    }

    @objc private func menuRefreshDisplays() {
        appState.syncDisplaysNow()
    }

    @objc private func menuToggleLaunchAtLogin() {
        appState.updateSettings { $0.launchAtLogin.toggle() }
    }

    @objc private func menuToggleHideDock() {
        appState.updateSettings { $0.hideDockIcon.toggle() }
    }

    @objc private func menuQuit() {
        isQuitting = true
        NSApp.terminate(nil)
    }

    // MARK: - Standard macOS App Menu (supports Cmd+C/V/A/W/Q)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Wallpaper Mac")
        appMenu.addItem(withTitle: "打开控制中心", action: #selector(menuOpenDashboard), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 Wallpaper Mac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Wallpaper Mac", action: #selector(menuQuit), keyEquivalent: "q").target = self
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }
}
