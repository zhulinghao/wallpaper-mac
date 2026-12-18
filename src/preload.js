const { contextBridge, ipcRenderer, webUtils } = require('electron');

function subscribe(channel, callback) {
    const listener = (_event, ...args) => callback(...args);
    ipcRenderer.on(channel, listener);
    return () => ipcRenderer.removeListener(channel, listener);
}

contextBridge.exposeInMainWorld('electronAPI', {
    // Initialization & Displays
    getInitialState: () => ipcRenderer.invoke('get-initial-state'),
    getDisplays: () => ipcRenderer.invoke('get-displays'),
    refreshDisplays: () => ipcRenderer.invoke('refresh-displays'),

    // Wallpaper Management
    selectMedia: (type) => ipcRenderer.invoke('select-media', type),
    setWallpaper: (displayId, filePathOrUrl, options) =>
        ipcRenderer.invoke('set-wallpaper', displayId, filePathOrUrl, options),
    setUrlWallpaper: (displayId, url, options) =>
        ipcRenderer.invoke('set-url-wallpaper', displayId, url, options),
    applyWallpaperToAll: (sourceDisplayId) =>
        ipcRenderer.invoke('apply-wallpaper-to-all', sourceDisplayId),
    clearWallpaper: (displayId) => ipcRenderer.invoke('clear-wallpaper', displayId),
    updateWallpaperOptions: (displayId, patch) =>
        ipcRenderer.invoke('update-wallpaper-options', displayId, patch),
    getCurrentWallpapers: () => ipcRenderer.invoke('get-current-wallpapers'),
    resolveDroppedFile: (filePath) => ipcRenderer.invoke('resolve-dropped-file', filePath),
    getPathForFile: (file) => {
        if (webUtils && typeof webUtils.getPathForFile === 'function') {
            return webUtils.getPathForFile(file);
        }
        return file && file.path ? file.path : '';
    },

    // History
    getHistory: () => ipcRenderer.invoke('get-history'),
    deleteHistoryItem: (filePath) => ipcRenderer.invoke('delete-history-item', filePath),
    clearHistory: () => ipcRenderer.invoke('clear-history'),

    // Online Gallery & Downloads
    getOnlineWallpapers: () => ipcRenderer.invoke('get-online-wallpapers'),
    downloadWallpaper: (url, downloadId) => ipcRenderer.invoke('download-wallpaper', url, downloadId),
    cancelDownload: (downloadId) => ipcRenderer.invoke('cancel-download', downloadId),
    onDownloadProgress: (callback) => subscribe('download-progress', callback),

    // Playback, Settings & Cache
    getPlaybackState: () => ipcRenderer.invoke('get-playback-state'),
    togglePause: () => ipcRenderer.invoke('toggle-pause'),
    toggleGlobalMute: () => ipcRenderer.invoke('toggle-global-mute'),
    getSettings: () => ipcRenderer.invoke('get-settings'),
    updateSettings: (patch) => ipcRenderer.invoke('update-settings', patch),
    getCacheStats: () => ipcRenderer.invoke('get-cache-stats'),
    cleanupCache: () => ipcRenderer.invoke('cleanup-cache'),
    openCacheFolder: () => ipcRenderer.invoke('open-cache-folder'),

    // Dynamic Lock Screen (Native macOS Video)
    getLockScreenState: () => ipcRenderer.invoke('get-lockscreen-state'),
    updateLockScreen: (patch) => ipcRenderer.invoke('update-lockscreen', patch),
    setLockScreenWallpaper: (filePath, options) =>
        ipcRenderer.invoke('set-lockscreen-wallpaper', filePath, options),
    syncLockScreenNow: () => ipcRenderer.invoke('sync-lockscreen-now'),
    previewLockScreen: () => ipcRenderer.invoke('preview-lockscreen'),
    restoreSystemLockScreen: () => ipcRenderer.invoke('restore-system-lockscreen'),

    // Dashboard Live Events
    onDisplaysChanged: (callback) => subscribe('displays-changed', callback),
    onPlaybackStateChanged: (callback) => subscribe('playback-state-changed', callback),
    onSettingsChanged: (callback) => subscribe('settings-changed', callback),
    onLockScreenChanged: (callback) => subscribe('lockscreen-changed', callback),
    onDashboardVisibility: (callback) => subscribe('dashboard-visibility', callback),

    // Wallpaper Renderer Events
    onWallpaperUpdate: (callback) => subscribe('update-wallpaper', callback),
    onWallpaperOptionsUpdate: (callback) => subscribe('update-wallpaper-options', callback),
    onWallpaperClear: (callback) => subscribe('clear-wallpaper', callback)
});
