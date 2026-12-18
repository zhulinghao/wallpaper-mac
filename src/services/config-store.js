const fs = require('fs');
const path = require('path');
const { normalizeWallpaperEntry, VALID_FITS, clampNumber } = require('../shared/media-utils');

const CONFIG_VERSION = 2;
const MAX_HISTORY_ITEMS = 80;

const DEFAULT_SETTINGS = Object.freeze({
    paused: false,
    globalMuted: true,
    pauseOnBattery: true,
    pauseOnScreenLock: true,
    launchAtLogin: false,
    hideDockIcon: false,
    interactiveHtml: false
});

const DEFAULT_LOCKSCREEN = Object.freeze({
    enabled: false,
    mode: 'follow-primary', // 'follow-primary' | 'custom'
    playbackRate: 1,
    customWallpaper: null
});

const VALID_LOCKSCREEN_MODES = new Set(['follow-primary', 'custom']);

function createDefaultConfig() {
    return {
        version: CONFIG_VERSION,
        current: {},
        history: [],
        settings: { ...DEFAULT_SETTINGS },
        lockScreen: { ...DEFAULT_LOCKSCREEN }
    };
}

class ConfigStore {
    constructor(configPath) {
        this.configPath = configPath;
        this.data = this._load();
    }

    _load() {
        const defaults = createDefaultConfig();
        if (!fs.existsSync(this.configPath)) {
            return defaults;
        }

        try {
            const raw = JSON.parse(fs.readFileSync(this.configPath, 'utf-8'));
            if (!raw || typeof raw !== 'object') {
                return defaults;
            }

            const current = {};
            if (raw.current && typeof raw.current === 'object') {
                for (const [displayId, entry] of Object.entries(raw.current)) {
                    const normalized = normalizeWallpaperEntry(entry);
                    if (normalized) {
                        current[String(displayId)] = normalized;
                    }
                }
            }

            const history = [];
            const seenPaths = new Set();
            if (Array.isArray(raw.history)) {
                for (const item of raw.history) {
                    const normalized = normalizeWallpaperEntry(item);
                    if (normalized && !seenPaths.has(normalized.path)) {
                        seenPaths.add(normalized.path);
                        history.push(normalized);
                    }
                    if (history.length >= MAX_HISTORY_ITEMS) break;
                }
            }

            const settings = { ...DEFAULT_SETTINGS };
            if (raw.settings && typeof raw.settings === 'object') {
                for (const key of Object.keys(DEFAULT_SETTINGS)) {
                    if (typeof raw.settings[key] === 'boolean') {
                        settings[key] = raw.settings[key];
                    }
                }
            }

            const lockScreen = { ...DEFAULT_LOCKSCREEN };
            if (raw.lockScreen && typeof raw.lockScreen === 'object') {
                const ls = raw.lockScreen;
                if (typeof ls.enabled === 'boolean') lockScreen.enabled = ls.enabled;
                if (VALID_LOCKSCREEN_MODES.has(ls.mode)) lockScreen.mode = ls.mode;
                if (ls.playbackRate !== undefined) {
                    lockScreen.playbackRate = clampNumber(ls.playbackRate, 0.25, 2, 1);
                }
                if (ls.customWallpaper) {
                    const normalized = normalizeWallpaperEntry(ls.customWallpaper);
                    if (normalized && normalized.type === 'video') {
                        lockScreen.customWallpaper = normalized;
                    }
                }
            }

            return {
                version: CONFIG_VERSION,
                current,
                history,
                settings,
                lockScreen
            };
        } catch (err) {
            console.error('Failed to load wallpaper config, backing up corrupt file:', err);
            try {
                const corruptPath = `${this.configPath}.corrupt.${Date.now()}`;
                fs.copyFileSync(this.configPath, corruptPath);
            } catch (backupErr) {
                console.error('Failed to backup corrupt config:', backupErr);
            }
            return defaults;
        }
    }

    save() {
        const dir = path.dirname(this.configPath);
        if (!fs.existsSync(dir)) {
            fs.mkdirSync(dir, { recursive: true });
        }

        const tempPath = `${this.configPath}.tmp.${process.pid}.${Date.now()}`;
        const payload = JSON.stringify(this.data, null, 2);
        try {
            fs.writeFileSync(tempPath, payload, 'utf-8');
            fs.renameSync(tempPath, this.configPath);
        } catch (err) {
            console.error('Failed to save wallpaper config:', err);
            try {
                if (fs.existsSync(tempPath)) fs.unlinkSync(tempPath);
            } catch {
                // ignore cleanup failure
            }
            throw err;
        }
    }

    getCurrent() {
        return { ...this.data.current };
    }

    getDisplayWallpaper(displayId) {
        return this.data.current[String(displayId)] || null;
    }

    setDisplayWallpaper(displayId, rawEntry) {
        const key = String(displayId);
        const existingHistory = this.data.history.find((item) => item.path === rawEntry.path);
        const merged = {
            ...(existingHistory || {}),
            ...rawEntry,
            timestamp: Date.now()
        };
        const normalized = normalizeWallpaperEntry(merged);
        if (!normalized) {
            throw new Error('无效的壁纸配置数据');
        }

        this.data.current[key] = normalized;

        // Deduplicate & move to top of history
        const existingIdx = this.data.history.findIndex((item) => item.path === normalized.path);
        if (existingIdx > -1) {
            this.data.history.splice(existingIdx, 1);
        }
        this.data.history.unshift({ ...normalized });
        if (this.data.history.length > MAX_HISTORY_ITEMS) {
            this.data.history.length = MAX_HISTORY_ITEMS;
        }

        this.save();
        return normalized;
    }

    updateDisplayOptions(displayId, patch = {}) {
        const key = String(displayId);
        const existing = this.data.current[key];
        if (!existing) return null;

        const updated = { ...existing };
        if (patch.fit && VALID_FITS.has(patch.fit)) {
            updated.fit = patch.fit;
        }
        if (patch.volume !== undefined) {
            updated.volume = clampNumber(patch.volume, 0, 1, existing.volume);
        }
        if (patch.playbackRate !== undefined) {
            updated.playbackRate = clampNumber(patch.playbackRate, 0.25, 2, existing.playbackRate);
        }

        this.data.current[key] = updated;

        // Sync display options back into matching history item
        const histIdx = this.data.history.findIndex((item) => item.path === updated.path);
        if (histIdx > -1) {
            this.data.history[histIdx] = {
                ...this.data.history[histIdx],
                fit: updated.fit,
                volume: updated.volume,
                playbackRate: updated.playbackRate
            };
        }

        this.save();
        return updated;
    }

    clearDisplayWallpaper(displayId) {
        const key = String(displayId);
        if (!this.data.current[key]) return false;
        delete this.data.current[key];
        this.save();
        return true;
    }

    getHistory() {
        return this.data.history.map((item) => ({ ...item }));
    }

    deleteHistoryItem(filePath) {
        const before = this.data.history.length;
        this.data.history = this.data.history.filter((item) => item.path !== filePath);
        if (this.data.history.length !== before) {
            this.save();
        }
        return this.getHistory();
    }

    clearHistory() {
        this.data.history = [];
        this.save();
        return true;
    }

    getSettings() {
        return { ...this.data.settings };
    }

    updateSettings(patch = {}) {
        let changed = false;
        for (const key of Object.keys(DEFAULT_SETTINGS)) {
            if (typeof patch[key] === 'boolean' && this.data.settings[key] !== patch[key]) {
                this.data.settings[key] = patch[key];
                changed = true;
            }
        }
        if (changed) {
            this.save();
        }
        return this.getSettings();
    }

    getLockScreen() {
        return {
            ...this.data.lockScreen,
            customWallpaper: this.data.lockScreen.customWallpaper
                ? { ...this.data.lockScreen.customWallpaper }
                : null
        };
    }

    updateLockScreen(patch = {}) {
        const ls = this.data.lockScreen;
        let changed = false;

        if (typeof patch.enabled === 'boolean' && ls.enabled !== patch.enabled) {
            ls.enabled = patch.enabled;
            changed = true;
        }

        if (patch.mode && VALID_LOCKSCREEN_MODES.has(patch.mode) && ls.mode !== patch.mode) {
            ls.mode = patch.mode;
            changed = true;
        }

        if (patch.playbackRate !== undefined) {
            const clamped = clampNumber(patch.playbackRate, 0.25, 2, ls.playbackRate);
            if (clamped !== ls.playbackRate) {
                ls.playbackRate = clamped;
                changed = true;
            }
        }

        if (changed) {
            this.save();
        }
        return this.getLockScreen();
    }

    setLockScreenCustomWallpaper(rawEntry) {
        const normalized = normalizeWallpaperEntry({
            ...rawEntry,
            type: 'video',
            timestamp: Date.now()
        });
        if (!normalized || normalized.type !== 'video') {
            throw new Error('动态锁屏仅支持视频文件');
        }

        this.data.lockScreen.customWallpaper = normalized;
        this.data.lockScreen.mode = 'custom';

        const existingIdx = this.data.history.findIndex((item) => item.path === normalized.path);
        if (existingIdx > -1) {
            this.data.history.splice(existingIdx, 1);
        }
        this.data.history.unshift({ ...normalized });
        if (this.data.history.length > MAX_HISTORY_ITEMS) {
            this.data.history.length = MAX_HISTORY_ITEMS;
        }

        this.save();
        return this.getLockScreen();
    }

    clearLockScreenCustomWallpaper() {
        if (!this.data.lockScreen.customWallpaper) return this.getLockScreen();
        this.data.lockScreen.customWallpaper = null;
        this.save();
        return this.getLockScreen();
    }

    getReferencedPaths() {
        const refs = new Set();
        for (const entry of Object.values(this.data.current)) {
            if (entry && entry.path) refs.add(path.resolve(entry.path));
        }
        for (const entry of this.data.history) {
            if (entry && entry.path) refs.add(path.resolve(entry.path));
        }
        const customLs = this.data.lockScreen && this.data.lockScreen.customWallpaper;
        if (customLs && customLs.path) {
            refs.add(path.resolve(customLs.path));
        }
        return refs;
    }

    isPathInUse(filePath) {
        if (!filePath) return false;
        const target = path.resolve(filePath);
        if (Object.values(this.data.current).some((entry) => entry && entry.path && path.resolve(entry.path) === target)) {
            return true;
        }
        const customLs = this.data.lockScreen && this.data.lockScreen.customWallpaper;
        return Boolean(customLs && customLs.path && path.resolve(customLs.path) === target);
    }
}

module.exports = {
    ConfigStore,
    DEFAULT_SETTINGS,
    DEFAULT_LOCKSCREEN,
    MAX_HISTORY_ITEMS
};
