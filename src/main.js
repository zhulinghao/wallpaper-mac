const {
    app,
    BrowserWindow,
    screen,
    ipcMain,
    dialog,
    Tray,
    Menu,
    nativeImage,
    powerMonitor,
    shell
} = require('electron');
const fs = require('fs');
const path = require('path');

const { ConfigStore } = require('./services/config-store');
const { CacheManager } = require('./services/cache-manager');
const { LockScreenManager, ENCODING_VERSION } = require('./services/lockscreen-manager');
const { createTrayIcon } = require('./services/tray-icon');
const {
    isHttpUrl,
    validateRemoteUrl,
    toMediaSource,
    inferMediaType
} = require('./shared/media-utils');

// --- Single Instance Lock ---
const gotSingleInstanceLock = app.requestSingleInstanceLock();
if (!gotSingleInstanceLock) {
    app.quit();
}

// --- Core State ---
let configStore = null;
let cacheManager = null;
let lockScreenManager = null;
let wallpaperWindows = new Map(); // string(displayId) -> BrowserWindow
let dashboardWindow = null;
let tray = null;
let onlineWallpapersCache = null;
let displaySyncTimer = null;
let isScreenCurrentlyLocked = false;
let lastUnlockAgentResetAt = 0;
const systemPauseReasons = new Set(); // 'on-battery' | 'screen-locked' | 'suspended'

// --- Helper Functions ---

function isEffectivelyPaused() {
    if (!configStore) return false;
    return configStore.getSettings().paused || systemPauseReasons.size > 0;
}

function getPlaybackState() {
    const settings = configStore ? configStore.getSettings() : { paused: false, globalMuted: true };
    return {
        userPaused: settings.paused,
        effectivelyPaused: isEffectivelyPaused(),
        systemPauseReasons: Array.from(systemPauseReasons),
        globalMuted: settings.globalMuted
    };
}

function getDisplayList() {
    const primaryId = screen.getPrimaryDisplay().id;
    const displays = screen.getAllDisplays();
    return displays.map((d, index) => ({
        id: String(d.id),
        numericId: d.id,
        label: d.label || (d.id === primaryId ? '主显示器' : `显示器 ${index + 1}`),
        bounds: d.bounds,
        scaleFactor: d.scaleFactor || 1,
        isPrimary: d.id === primaryId
    }));
}

function enrichEntry(entry) {
    if (!entry) return null;
    const exists = isHttpUrl(entry.path) ? true : fs.existsSync(entry.path);
    return {
        ...entry,
        exists,
        mediaUrl: exists ? toMediaSource(entry.path) : ''
    };
}

function getEnrichedCurrentMap() {
    const current = configStore.getCurrent();
    const result = {};
    for (const [displayId, entry] of Object.entries(current)) {
        result[displayId] = enrichEntry(entry);
    }
    return result;
}

function getEnrichedHistory() {
    return configStore.getHistory().map(enrichEntry);
}

function resolveEffectiveLockScreenEntry() {
    const lockConfig = configStore.getLockScreen();
    if (lockConfig.mode === 'custom') {
        const custom = lockConfig.customWallpaper;
        return custom && custom.type === 'video' ? custom : null;
    }

    const primaryId = String(screen.getPrimaryDisplay().id);
    const primaryEntry = configStore.getDisplayWallpaper(primaryId);
    if (primaryEntry && primaryEntry.type === 'video') return primaryEntry;

    // Fallback to any connected display currently showing a video wallpaper
    const fallbackVideo = Object.values(configStore.getCurrent()).find((item) => item && item.type === 'video');
    return fallbackVideo || null;
}

function getLockScreenState() {
    const config = configStore.getLockScreen();
    const effective = resolveEffectiveLockScreenEntry();
    return {
        config,
        customEntry: enrichEntry(config.customWallpaper),
        effectiveEntry: enrichEntry(effective),
        status: lockScreenManager ? lockScreenManager.getStatus() : { supported: false }
    };
}

function reassertWallpaperWindowsSoon() {
    for (const delay of [350, 1100]) {
        setTimeout(() => {
            for (const win of wallpaperWindows.values()) {
                if (win && !win.isDestroyed()) {
                    win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
                    win.showInactive();
                }
            }
        }, delay);
    }
}

async function syncLockScreenIfEnabled() {
    if (!lockScreenManager || !configStore) return null;
    const lockConfig = configStore.getLockScreen();
    if (!lockConfig.enabled) return null;

    const effectiveEntry = resolveEffectiveLockScreenEntry();
    const result = await lockScreenManager.apply(lockConfig, effectiveEntry);
    reassertWallpaperWindowsSoon();
    broadcastToDashboard('lockscreen-changed', getLockScreenState());
    updateTrayAppearance();
    return result;
}

function broadcastToDashboard(channel, payload) {
    if (dashboardWindow && !dashboardWindow.isDestroyed()) {
        dashboardWindow.webContents.send(channel, payload);
    }
}

let wakeRestoreTimers = [];

function broadcastPlaybackState(extra = {}) {
    const state = {
        ...getPlaybackState(),
        ...extra
    };
    for (const win of wallpaperWindows.values()) {
        if (win && !win.isDestroyed()) {
            win.webContents.send('playback-state-changed', state);
        }
    }
    broadcastToDashboard('playback-state-changed', state);
    updateTrayAppearance();
}

function cancelWakeRestoreTimers() {
    for (const t of wakeRestoreTimers) clearTimeout(t);
    wakeRestoreTimers = [];
}

function restoreWallpaperWindowsAfterWake() {
    cancelWakeRestoreTimers();

    const runRestore = () => {
        if (isScreenCurrentlyLocked) return;
        syncWallpaperWindows();
        for (const win of wallpaperWindows.values()) {
            if (win && !win.isDestroyed()) {
                win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
                win.showInactive();
            }
        }
        broadcastPlaybackState({ forceResume: true });
    };

    runRestore();
    wakeRestoreTimers.push(setTimeout(runRestore, 600));
    wakeRestoreTimers.push(setTimeout(runRestore, 1600));

    // Restart WallpaperAgent after unlock so launchd cleanly respawns BOTH WallpaperAgent and
    // WallpaperAerialsExtension, preventing black screens on subsequent Ctrl+Cmd+Q locks.
    if (lockScreenManager && configStore) {
        const lockConfig = configStore.getLockScreen();
        if (lockConfig.enabled) {
            wakeRestoreTimers.push(setTimeout(async () => {
                if (isScreenCurrentlyLocked) return;
                const now = Date.now();
                if (now - lastUnlockAgentResetAt < 2500) return;
                lastUnlockAgentResetAt = now;

                try {
                    await lockScreenManager.restartWallpaperAgent();
                    reassertWallpaperWindowsSoon();
                } catch (err) {
                    console.warn('Post-unlock WallpaperAgent reset failed:', err.message);
                }
            }, 450));
        }
    }
}

function pushWallpaperToWindow(displayId, win) {
    if (!win || win.isDestroyed()) return;

    const entry = configStore.getDisplayWallpaper(displayId);
    const playback = getPlaybackState();

    if (!entry) {
        win.webContents.send('clear-wallpaper');
        return;
    }

    const exists = isHttpUrl(entry.path) ? true : fs.existsSync(entry.path);
    if (!exists) {
        console.warn(`Wallpaper file missing for display ${displayId}: ${entry.path}`);
        win.webContents.send('clear-wallpaper');
        return;
    }

    win.webContents.send('update-wallpaper', {
        source: toMediaSource(entry.path),
        type: entry.type,
        fit: entry.fit,
        volume: entry.volume,
        playbackRate: entry.playbackRate,
        paused: playback.effectivelyPaused,
        globalMuted: playback.globalMuted
    });
}

function applyDesktopMousePolicy() {
    const interactive = configStore.getSettings().interactiveHtml;
    for (const win of wallpaperWindows.values()) {
        if (win && !win.isDestroyed()) {
            win.setIgnoreMouseEvents(!interactive, { forward: false });
        }
    }
}

function applyDockPolicy() {
    if (process.platform !== 'darwin' || !app.dock) return;
    const hideDock = configStore.getSettings().hideDockIcon;
    try {
        if (hideDock) {
            app.dock.hide();
        } else {
            app.dock.show();
        }
    } catch (err) {
        console.error('Failed to update Dock visibility:', err);
    }
}

function reconcilePowerPauseReasons() {
    const settings = configStore.getSettings();

    if (!settings.pauseOnBattery) {
        systemPauseReasons.delete('on-battery');
    } else {
        try {
            if (typeof powerMonitor.isOnBatteryPower === 'function' && powerMonitor.isOnBatteryPower()) {
                systemPauseReasons.add('on-battery');
            } else {
                systemPauseReasons.delete('on-battery');
            }
        } catch {
            // Desktop Macs without batteries may throw or return false
            systemPauseReasons.delete('on-battery');
        }
    }

    if (!settings.pauseOnScreenLock) {
        systemPauseReasons.delete('screen-locked');
        systemPauseReasons.delete('suspended');
    }

    broadcastPlaybackState();
}

// --- Wallpaper Windows Lifecycle ---

function syncWallpaperWindows() {
    const displays = screen.getAllDisplays();
    const activeDisplayIds = new Set(displays.map((d) => String(d.id)));
    const interactiveHtml = configStore.getSettings().interactiveHtml;

    // 1. Destroy orphaned windows for disconnected displays
    for (const [displayId, win] of Array.from(wallpaperWindows.entries())) {
        if (!activeDisplayIds.has(displayId)) {
            if (win && !win.isDestroyed()) {
                win.destroy();
            }
            wallpaperWindows.delete(displayId);
        }
    }

    // 2. Create or reposition wallpaper windows for active displays
    for (const display of displays) {
        const displayId = String(display.id);
        const { x, y, width, height } = display.bounds;

        const existing = wallpaperWindows.get(displayId);
        if (existing && !existing.isDestroyed()) {
            existing.setBounds({ x, y, width, height });
            existing.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
            existing.setIgnoreMouseEvents(!interactiveHtml, { forward: false });
            continue;
        }

        const win = new BrowserWindow({
            x,
            y,
            width,
            height,
            show: false,
            frame: false,
            fullscreen: false,
            transparent: true,
            backgroundColor: '#00000000',
            type: 'desktop',
            hasShadow: false,
            resizable: false,
            movable: false,
            minimizable: false,
            maximizable: false,
            focusable: false,
            skipTaskbar: true,
            enableLargerThanScreen: true,
            webPreferences: {
                preload: path.join(__dirname, 'preload.js'),
                nodeIntegration: false,
                contextIsolation: true,
                backgroundThrottling: false
            }
        });

        win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
        win.setIgnoreMouseEvents(!interactiveHtml, { forward: false });

        win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));

        win.once('ready-to-show', () => {
            if (!win.isDestroyed()) {
                win.showInactive();
            }
        });

        win.webContents.once('did-finish-load', () => {
            pushWallpaperToWindow(displayId, win);
        });

        win.on('closed', () => {
            if (wallpaperWindows.get(displayId) === win) {
                wallpaperWindows.delete(displayId);
            }
        });

        win.loadFile(path.join(__dirname, 'wallpaper.html'));
        wallpaperWindows.set(displayId, win);
    }

    // 3. Notify Dashboard of display changes
    broadcastToDashboard('displays-changed', {
        displays: getDisplayList(),
        current: getEnrichedCurrentMap()
    });
}

function scheduleDisplaySync() {
    if (displaySyncTimer) clearTimeout(displaySyncTimer);
    displaySyncTimer = setTimeout(() => {
        displaySyncTimer = null;
        syncWallpaperWindows();
    }, 150);
}

// --- Dashboard Window ---

function createDashboardWindow() {
    if (dashboardWindow && !dashboardWindow.isDestroyed()) {
        if (dashboardWindow.isMinimized()) {
            dashboardWindow.restore();
        }
        dashboardWindow.show();
        dashboardWindow.focus();

        // Ensure wallpaper windows remain visible
        for (const win of wallpaperWindows.values()) {
            if (win && !win.isDestroyed()) {
                win.showInactive();
            }
        }
        return;
    }

    dashboardWindow = new BrowserWindow({
        width: 1180,
        height: 780,
        minWidth: 860,
        minHeight: 580,
        title: 'Wallpaper Mac',
        backgroundColor: '#0e1117',
        titleBarStyle: process.platform === 'darwin' ? 'hiddenInset' : 'default',
        trafficLightPosition: process.platform === 'darwin' ? { x: 18, y: 18 } : undefined,
        show: false,
        webPreferences: {
            preload: path.join(__dirname, 'preload.js'),
            nodeIntegration: false,
            contextIsolation: true
        }
    });

    dashboardWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));

    dashboardWindow.once('ready-to-show', () => {
        if (dashboardWindow && !dashboardWindow.isDestroyed()) {
            dashboardWindow.show();
        }
    });

    dashboardWindow.on('hide', () => {
        broadcastToDashboard('dashboard-visibility', false);
    });
    dashboardWindow.on('minimize', () => {
        broadcastToDashboard('dashboard-visibility', false);
    });
    dashboardWindow.on('show', () => {
        broadcastToDashboard('dashboard-visibility', true);
    });
    dashboardWindow.on('restore', () => {
        broadcastToDashboard('dashboard-visibility', true);
    });

    dashboardWindow.on('close', (event) => {
        if (!app.isQuitting) {
            event.preventDefault();
            dashboardWindow.hide();
        }
        return false;
    });

    dashboardWindow.loadFile(path.join(__dirname, 'dashboard.html'));
}

// --- Tray ---

function togglePlaybackPause() {
    const settings = configStore.getSettings();
    const playback = getPlaybackState();

    if (playback.effectivelyPaused && !playback.userPaused) {
        // User explicitly wants to resume despite battery auto-pause
        systemPauseReasons.delete('on-battery');
        broadcastPlaybackState();
        return getPlaybackState();
    }

    updateAppSettings({ paused: !settings.paused });
    return getPlaybackState();
}

function buildTrayMenu() {
    const settings = configStore.getSettings();
    const lockScreen = configStore.getLockScreen();
    const playback = getPlaybackState();
    const pauseLabel = playback.effectivelyPaused
        ? (playback.userPaused ? '恢复动态壁纸' : '恢复动态壁纸（节能暂停中）')
        : '暂停动态壁纸';

    return Menu.buildFromTemplate([
        {
            label: '打开控制中心',
            click: () => createDashboardWindow()
        },
        { type: 'separator' },
        {
            label: '启用原生动态锁屏 (⌃⌘Q)',
            type: 'checkbox',
            enabled: Boolean(lockScreenManager && lockScreenManager.isNativeAerialSupported()),
            checked: lockScreen.enabled,
            click: async (menuItem) => {
                const enabled = Boolean(menuItem.checked);
                try {
                    const prev = configStore.getLockScreen();
                    const next = configStore.updateLockScreen({ enabled });
                    if (enabled) {
                        await lockScreenManager.apply(next, resolveEffectiveLockScreenEntry());
                        reassertWallpaperWindowsSoon();
                    } else if (prev.enabled) {
                        await lockScreenManager.restoreSystemDefault();
                        reassertWallpaperWindowsSoon();
                    }
                    broadcastToDashboard('lockscreen-changed', getLockScreenState());
                    updateTrayAppearance();
                } catch (err) {
                    console.error('Tray toggle lockscreen failed:', err);
                    configStore.updateLockScreen({ enabled: !enabled });
                    broadcastToDashboard('lockscreen-changed', getLockScreenState());
                    updateTrayAppearance();
                }
            }
        },
        { type: 'separator' },
        {
            label: pauseLabel,
            click: () => {
                togglePlaybackPause();
            }
        },
        {
            label: settings.globalMuted ? '取消全局静音' : '开启全局静音',
            click: () => {
                configStore.updateSettings({ globalMuted: !settings.globalMuted });
                broadcastPlaybackState();
                broadcastToDashboard('settings-changed', configStore.getSettings());
            }
        },
        {
            label: '刷新显示器布局',
            click: () => syncWallpaperWindows()
        },
        { type: 'separator' },
        {
            label: '开机自启动',
            type: 'checkbox',
            checked: settings.launchAtLogin,
            click: (menuItem) => {
                const checked = Boolean(menuItem.checked);
                updateAppSettings({ launchAtLogin: checked });
            }
        },
        {
            label: '仅菜单栏运行（隐藏 Dock 图标）',
            type: 'checkbox',
            checked: settings.hideDockIcon,
            click: (menuItem) => {
                const checked = Boolean(menuItem.checked);
                updateAppSettings({ hideDockIcon: checked });
            }
        },
        { type: 'separator' },
        {
            label: '退出 Wallpaper Mac',
            click: () => {
                app.isQuitting = true;
                app.quit();
            }
        }
    ]);
}

function updateTrayAppearance() {
    if (!tray || tray.isDestroyed()) return;
    const paused = isEffectivelyPaused();
    tray.setImage(createTrayIcon(nativeImage, __dirname, paused));
    tray.setToolTip(paused ? 'Wallpaper Mac（已暂停）' : 'Wallpaper Mac（运行中）');
    tray.setContextMenu(buildTrayMenu());
}

function createTray() {
    const icon = createTrayIcon(nativeImage, __dirname, isEffectivelyPaused());
    tray = new Tray(icon);
    tray.setTitle('');
    updateTrayAppearance();
    tray.on('double-click', () => createDashboardWindow());
}

// --- Settings Update Coordinator ---

function updateAppSettings(patch) {
    const prev = configStore.getSettings();
    const next = configStore.updateSettings(patch);

    if (prev.launchAtLogin !== next.launchAtLogin) {
        try {
            app.setLoginItemSettings({
                openAtLogin: next.launchAtLogin,
                openAsHidden: true
            });
        } catch (err) {
            console.error('Failed to update login item settings:', err);
        }
    }

    if (prev.hideDockIcon !== next.hideDockIcon) {
        applyDockPolicy();
    }

    if (prev.interactiveHtml !== next.interactiveHtml) {
        applyDesktopMousePolicy();
    }

    if (
        prev.pauseOnBattery !== next.pauseOnBattery ||
        prev.pauseOnScreenLock !== next.pauseOnScreenLock
    ) {
        reconcilePowerPauseReasons();
    } else if (prev.paused !== next.paused || prev.globalMuted !== next.globalMuted) {
        broadcastPlaybackState();
    } else {
        updateTrayAppearance();
    }

    broadcastToDashboard('settings-changed', next);
    return next;
}

// --- Online Wallpapers Loader ---

function loadOnlineWallpapers() {
    if (!onlineWallpapersCache) {
        const jsonPath = path.join(__dirname, 'online-wallpapers.json');
        if (fs.existsSync(jsonPath)) {
            try {
                const parsed = JSON.parse(fs.readFileSync(jsonPath, 'utf-8'));
                onlineWallpapersCache = Array.isArray(parsed) ? parsed : [];
            } catch (err) {
                console.error('Failed to parse online-wallpapers.json:', err);
                onlineWallpapersCache = [];
            }
        } else {
            onlineWallpapersCache = [];
        }
    }

    const cachedHashSet = cacheManager.getCachedUrlHashSet();
    return onlineWallpapersCache.map((item, idx) => {
        const hash = cacheManager.getUrlHash(item.url);
        return {
            id: `online_${idx}`,
            title: item.title || '未命名壁纸',
            type: item.type === 'video' ? 'video' : 'image',
            url: item.url,
            category: item.category || '其他',
            thumbnail: item.thumbnail || item.url,
            cached: Boolean(hash && cachedHashSet.has(hash))
        };
    });
}

// --- Shared Wallpaper Apply Helper ---

async function applyWallpaperToDisplay(displayId, filePathOrUrl, options = {}) {
    const key = String(displayId);
    const inferredType = options.type || inferMediaType(filePathOrUrl);
    const cachedPath = await cacheManager.cacheLocalResource(filePathOrUrl, inferredType);

    const saved = configStore.setDisplayWallpaper(key, {
        path: cachedPath,
        type: inferredType,
        fit: options.fit,
        volume: options.volume,
        playbackRate: options.playbackRate,
        title: options.title,
        sourceUrl: options.sourceUrl
    });

    const win = wallpaperWindows.get(key);
    if (win && !win.isDestroyed()) {
        pushWallpaperToWindow(key, win);
    }

    // Auto-sync lock screen in background when following primary display and new media is a video
    const lockConfig = configStore.getLockScreen();
    if (lockConfig.enabled && lockConfig.mode === 'follow-primary' && inferredType === 'video') {
        const primaryId = String(screen.getPrimaryDisplay().id);
        if (key === primaryId) {
            syncLockScreenIfEnabled().catch((err) => {
                console.error('Background lockscreen sync failed:', err);
            });
        }
    } else if (lockConfig.mode === 'follow-primary') {
        broadcastToDashboard('lockscreen-changed', getLockScreenState());
    }

    return {
        displayId: key,
        entry: enrichEntry(saved)
    };
}

// --- IPC Handlers ---

function registerIpcHandlers() {
    ipcMain.handle('get-initial-state', () => {
        return {
            displays: getDisplayList(),
            current: getEnrichedCurrentMap(),
            playback: getPlaybackState(),
            settings: configStore.getSettings(),
            cacheStats: cacheManager.getCacheStats(configStore.getReferencedPaths()),
            lockScreen: getLockScreenState()
        };
    });

    ipcMain.handle('get-displays', () => getDisplayList());

    ipcMain.handle('refresh-displays', () => {
        syncWallpaperWindows();
        return getDisplayList();
    });

    ipcMain.handle('select-media', async (_event, type) => {
        let filters = [];
        if (type === 'video') {
            filters = [{ name: '视频文件', extensions: ['mp4', 'webm', 'mkv', 'mov', 'm4v'] }];
        } else if (type === 'image') {
            filters = [{ name: '图片文件', extensions: ['jpg', 'jpeg', 'png', 'gif', 'webp', 'avif', 'bmp', 'svg'] }];
        } else if (type === 'html') {
            filters = [{ name: 'HTML 文件', extensions: ['html', 'htm'] }];
        }

        const parentWin = dashboardWindow && !dashboardWindow.isDestroyed() ? dashboardWindow : undefined;
        const { canceled, filePaths } = await dialog.showOpenDialog(parentWin, {
            properties: ['openFile'],
            filters
        });

        if (canceled || !filePaths || filePaths.length === 0) {
            return null;
        }
        return filePaths[0];
    });

    ipcMain.handle('set-wallpaper', async (_event, displayId, filePathOrUrl, options = {}) => {
        // Backward compatibility: allow third arg to be string type
        const normalizedOpts = typeof options === 'string' ? { type: options } : (options || {});
        return applyWallpaperToDisplay(displayId, filePathOrUrl, normalizedOpts);
    });

    ipcMain.handle('set-url-wallpaper', async (_event, displayId, rawUrl, options = {}) => {
        const validUrl = validateRemoteUrl(rawUrl);
        const type = options.type || inferMediaType(validUrl, 'html');
        return applyWallpaperToDisplay(displayId, validUrl, {
            ...options,
            type,
            sourceUrl: validUrl
        });
    });

    ipcMain.handle('apply-wallpaper-to-all', async (_event, sourceDisplayId) => {
        const sourceEntry = configStore.getDisplayWallpaper(sourceDisplayId);
        if (!sourceEntry) {
            throw new Error('当前显示器尚未设置壁纸');
        }

        const displays = getDisplayList();
        const results = {};
        for (const display of displays) {
            const applied = await applyWallpaperToDisplay(display.id, sourceEntry.path, {
                type: sourceEntry.type,
                fit: sourceEntry.fit,
                volume: sourceEntry.volume,
                playbackRate: sourceEntry.playbackRate,
                title: sourceEntry.title,
                sourceUrl: sourceEntry.sourceUrl
            });
            results[display.id] = applied.entry;
        }
        return results;
    });

    ipcMain.handle('clear-wallpaper', (_event, displayId) => {
        const key = String(displayId);
        configStore.clearDisplayWallpaper(key);
        const win = wallpaperWindows.get(key);
        if (win && !win.isDestroyed()) {
            win.webContents.send('clear-wallpaper');
        }
        const lockConfig = configStore.getLockScreen();
        if (lockConfig.mode === 'follow-primary') {
            if (lockConfig.enabled) {
                syncLockScreenIfEnabled().catch((err) => {
                    console.error('Background lockscreen clear sync failed:', err);
                });
            } else {
                broadcastToDashboard('lockscreen-changed', getLockScreenState());
            }
        }
        return true;
    });

    ipcMain.handle('update-wallpaper-options', (_event, displayId, patch) => {
        const key = String(displayId);
        const updated = configStore.updateDisplayOptions(key, patch);
        if (!updated) return null;

        const win = wallpaperWindows.get(key);
        if (win && !win.isDestroyed()) {
            win.webContents.send('update-wallpaper-options', {
                fit: updated.fit,
                volume: updated.volume,
                playbackRate: updated.playbackRate
            });
        }
        return enrichEntry(updated);
    });

    ipcMain.handle('resolve-dropped-file', (_event, filePath) => {
        if (typeof filePath !== 'string' || !filePath.trim()) {
            throw new Error('无法读取拖入的文件路径');
        }
        if (!fs.existsSync(filePath)) {
            throw new Error('拖入的文件不存在');
        }
        const stat = fs.statSync(filePath);
        if (!stat.isFile()) {
            throw new Error('请拖入单个图片、视频或 HTML 文件');
        }
        const ext = path.extname(filePath).toLowerCase();
        const supported = new Set([
            '.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp', '.svg',
            '.mp4', '.webm', '.mkv', '.mov', '.m4v',
            '.html', '.htm'
        ]);
        if (!supported.has(ext)) {
            throw new Error(`不支持的文件格式: ${ext || '未知格式'}`);
        }
        return {
            filePath,
            type: inferMediaType(filePath)
        };
    });

    ipcMain.handle('get-current-wallpapers', () => getEnrichedCurrentMap());
    ipcMain.handle('get-history', () => getEnrichedHistory());

    ipcMain.handle('delete-history-item', (_event, filePath) => {
        const nextHistory = configStore.deleteHistoryItem(filePath);
        cacheManager.removeFileIfCachedAndUnused(filePath, configStore.isPathInUse(filePath));
        return nextHistory.map(enrichEntry);
    });

    ipcMain.handle('clear-history', () => {
        configStore.clearHistory();
        cacheManager.cleanupUnusedCache(configStore.getReferencedPaths());
        return true;
    });

    ipcMain.handle('get-online-wallpapers', () => loadOnlineWallpapers());

    ipcMain.handle('download-wallpaper', async (event, url, downloadId) => {
        const result = await cacheManager.downloadRemoteResource(url, {
            downloadId,
            onProgress: (progress) => {
                if (!event.sender.isDestroyed()) {
                    event.sender.send('download-progress', progress);
                }
            }
        });
        return result;
    });

    ipcMain.handle('cancel-download', (_event, downloadId) => {
        return cacheManager.cancelDownload(downloadId);
    });

    ipcMain.handle('get-playback-state', () => getPlaybackState());

    ipcMain.handle('toggle-pause', () => togglePlaybackPause());

    ipcMain.handle('toggle-global-mute', () => {
        const currentMuted = configStore.getSettings().globalMuted;
        updateAppSettings({ globalMuted: !currentMuted });
        return getPlaybackState();
    });

    ipcMain.handle('get-settings', () => configStore.getSettings());
    ipcMain.handle('update-settings', (_event, patch) => updateAppSettings(patch));

    ipcMain.handle('get-cache-stats', () => {
        return cacheManager.getCacheStats(configStore.getReferencedPaths());
    });

    ipcMain.handle('cleanup-cache', () => {
        const cleanup = cacheManager.cleanupUnusedCache(configStore.getReferencedPaths());
        const stats = cacheManager.getCacheStats(configStore.getReferencedPaths());
        return { ...cleanup, stats };
    });

    ipcMain.handle('open-cache-folder', async () => {
        cacheManager.ensureCacheDir();
        await shell.openPath(cacheManager.cacheDir);
        return true;
    });

    // --- Dynamic Lock Screen IPC (Native Video Only) ---
    ipcMain.handle('get-lockscreen-state', () => getLockScreenState());

    ipcMain.handle('update-lockscreen', async (_event, patch = {}) => {
        const prev = configStore.getLockScreen();
        const next = configStore.updateLockScreen(patch);

        try {
            if (next.enabled) {
                await lockScreenManager.apply(next, resolveEffectiveLockScreenEntry());
                reassertWallpaperWindowsSoon();
            } else if (prev.enabled && !next.enabled) {
                await lockScreenManager.restoreSystemDefault();
                reassertWallpaperWindowsSoon();
            }
        } catch (err) {
            if (!prev.enabled && next.enabled) {
                configStore.updateLockScreen({ enabled: false });
            }
            broadcastToDashboard('lockscreen-changed', getLockScreenState());
            updateTrayAppearance();
            throw err;
        }

        const state = getLockScreenState();
        broadcastToDashboard('lockscreen-changed', state);
        updateTrayAppearance();
        return state;
    });

    ipcMain.handle('set-lockscreen-wallpaper', async (_event, filePath, options = {}) => {
        const inferredType = options.type || inferMediaType(filePath);
        if (inferredType !== 'video') {
            throw new Error('动态锁屏仅支持视频格式（MP4 / MOV / WebM / MKV / M4V）');
        }
        const cachedPath = await cacheManager.cacheLocalResource(filePath, 'video');

        configStore.setLockScreenCustomWallpaper({
            path: cachedPath,
            type: 'video',
            title: options.title,
            sourceUrl: options.sourceUrl
        });

        const lockConfig = configStore.getLockScreen();
        if (lockConfig.enabled) {
            await lockScreenManager.apply(lockConfig, resolveEffectiveLockScreenEntry());
            reassertWallpaperWindowsSoon();
        }

        const state = getLockScreenState();
        broadcastToDashboard('lockscreen-changed', state);
        updateTrayAppearance();
        return state;
    });

    ipcMain.handle('sync-lockscreen-now', async () => {
        const lockConfig = configStore.getLockScreen();
        if (!lockConfig.enabled) {
            configStore.updateLockScreen({ enabled: true });
        }
        await lockScreenManager.apply(configStore.getLockScreen(), resolveEffectiveLockScreenEntry());
        reassertWallpaperWindowsSoon();
        const state = getLockScreenState();
        broadcastToDashboard('lockscreen-changed', state);
        updateTrayAppearance();
        return state;
    });

    ipcMain.handle('preview-lockscreen', async () => {
        const lockConfig = configStore.getLockScreen();
        const status = lockScreenManager.getStatus();
        if (!lockConfig.enabled || !status.aerialSlotAssetId) {
            configStore.updateLockScreen({ enabled: true });
            await lockScreenManager.apply(configStore.getLockScreen(), resolveEffectiveLockScreenEntry());
            reassertWallpaperWindowsSoon();
            broadcastToDashboard('lockscreen-changed', getLockScreenState());
            updateTrayAppearance();
        }
        await lockScreenManager.previewNativeLockScreen();
        return true;
    });

    ipcMain.handle('restore-system-lockscreen', async () => {
        configStore.updateLockScreen({ enabled: false });
        const res = await lockScreenManager.restoreSystemDefault();
        reassertWallpaperWindowsSoon();
        const state = getLockScreenState();
        broadcastToDashboard('lockscreen-changed', state);
        updateTrayAppearance();
        return { ...res, state };
    });
}

// --- Power Monitor Setup ---

function registerPowerListeners() {
    powerMonitor.on('on-battery', () => {
        if (configStore.getSettings().pauseOnBattery) {
            systemPauseReasons.add('on-battery');
            broadcastPlaybackState();
        }
    });

    powerMonitor.on('on-ac', () => {
        if (systemPauseReasons.delete('on-battery')) {
            broadcastPlaybackState();
        }
    });

    powerMonitor.on('lock-screen', () => {
        isScreenCurrentlyLocked = true;
        cancelWakeRestoreTimers();
        if (configStore.getSettings().pauseOnScreenLock) {
            systemPauseReasons.add('screen-locked');
            broadcastPlaybackState();
        }
    });

    powerMonitor.on('unlock-screen', () => {
        isScreenCurrentlyLocked = false;
        systemPauseReasons.delete('screen-locked');
        restoreWallpaperWindowsAfterWake();
    });

    powerMonitor.on('suspend', () => {
        isScreenCurrentlyLocked = true;
        cancelWakeRestoreTimers();
        if (configStore.getSettings().pauseOnScreenLock) {
            systemPauseReasons.add('suspended');
            broadcastPlaybackState();
        }
    });

    powerMonitor.on('resume', () => {
        isScreenCurrentlyLocked = false;
        systemPauseReasons.delete('suspended');
        restoreWallpaperWindowsAfterWake();
    });

    powerMonitor.on('user-did-resign-active', () => {
        isScreenCurrentlyLocked = true;
        cancelWakeRestoreTimers();
        if (configStore.getSettings().pauseOnScreenLock) {
            systemPauseReasons.add('screen-locked');
            broadcastPlaybackState();
        }
    });

    powerMonitor.on('user-did-become-active', () => {
        isScreenCurrentlyLocked = false;
        systemPauseReasons.delete('screen-locked');
        restoreWallpaperWindowsAfterWake();
    });
}

// --- App Lifecycle ---

if (gotSingleInstanceLock) {
    app.on('second-instance', () => {
        createDashboardWindow();
    });

    app.whenReady().then(() => {
        const userDataDir = app.getPath('userData');
        const bundledResourcesDir = app.isPackaged
            ? process.resourcesPath
            : path.join(__dirname, '..', 'resources');

        configStore = new ConfigStore(path.join(userDataDir, 'wallpaper-config.json'));
        cacheManager = new CacheManager(path.join(userDataDir, 'wallpaper_cache'));
        lockScreenManager = new LockScreenManager({
            userDataDir,
            bundledResourcesDir
        });

        applyDockPolicy();
        registerIpcHandlers();
        registerPowerListeners();
        reconcilePowerPauseReasons();

        syncWallpaperWindows();
        createTray();
        createDashboardWindow();

        // Auto-upgrade existing lock screen slot to current encoding/xattr version on startup
        const initialLock = configStore.getLockScreen();
        const slotMeta = lockScreenManager.getAllocatedAerialSlotMeta();
        if (
            initialLock.enabled &&
            lockScreenManager.isNativeAerialSupported() &&
            (!slotMeta || slotMeta.encodingVersion !== ENCODING_VERSION) &&
            resolveEffectiveLockScreenEntry()
        ) {
            syncLockScreenIfEnabled().catch((err) => {
                console.error('Startup native-aerial upgrade sync failed:', err);
            });
        }

        screen.on('display-added', scheduleDisplaySync);
        screen.on('display-removed', scheduleDisplaySync);
        screen.on('display-metrics-changed', scheduleDisplaySync);

        app.on('activate', () => {
            createDashboardWindow();
        });
    });

    app.on('before-quit', () => {
        app.isQuitting = true;
    });

    app.on('window-all-closed', () => {
        if (process.platform !== 'darwin') {
            app.quit();
        }
    });
}
