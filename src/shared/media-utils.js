const path = require('path');
const { pathToFileURL } = require('url');

const IMAGE_EXTENSIONS = new Set([
    '.jpg', '.jpeg', '.png', '.gif', '.webp', '.avif', '.bmp', '.svg'
]);
const VIDEO_EXTENSIONS = new Set([
    '.mp4', '.webm', '.mkv', '.mov', '.m4v'
]);
const HTML_EXTENSIONS = new Set([
    '.html', '.htm'
]);

const VALID_TYPES = new Set(['image', 'video', 'html']);
const VALID_FITS = new Set(['cover', 'contain', 'fill']);

function isHttpUrl(value) {
    if (typeof value !== 'string') return false;
    const trimmed = value.trim();
    if (!/^https?:\/\//i.test(trimmed)) return false;
    try {
        const parsed = new URL(trimmed);
        return parsed.protocol === 'http:' || parsed.protocol === 'https:';
    } catch {
        return false;
    }
}

function validateRemoteUrl(rawUrl) {
    if (typeof rawUrl !== 'string' || !rawUrl.trim()) {
        throw new Error('请输入有效的 URL 地址');
    }

    let parsed;
    try {
        parsed = new URL(rawUrl.trim());
    } catch {
        throw new Error('URL 格式无效，请输入完整的 http:// 或 https:// 地址');
    }

    if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
        throw new Error(`不支持的协议 "${parsed.protocol}"，仅允许 http:// 或 https://`);
    }

    if (!parsed.hostname) {
        throw new Error('URL 缺少有效主机名');
    }

    return parsed.href;
}

function toMediaSource(sourcePathOrUrl) {
    if (typeof sourcePathOrUrl !== 'string' || !sourcePathOrUrl.trim()) {
        return '';
    }
    const trimmed = sourcePathOrUrl.trim();
    if (isHttpUrl(trimmed)) {
        return validateRemoteUrl(trimmed);
    }
    if (trimmed.startsWith('file://')) {
        return trimmed;
    }
    return pathToFileURL(path.resolve(trimmed)).href;
}

function inferMediaType(filePathOrUrl, fallback = 'image') {
    if (typeof filePathOrUrl !== 'string' || !filePathOrUrl.trim()) {
        return VALID_TYPES.has(fallback) ? fallback : 'image';
    }

    const trimmed = filePathOrUrl.trim();
    let pathname = trimmed;
    let isRemote = false;

    if (isHttpUrl(trimmed)) {
        isRemote = true;
        try {
            pathname = new URL(trimmed).pathname;
        } catch {
            pathname = trimmed;
        }
    }

    const ext = path.extname(pathname).toLowerCase();
    if (VIDEO_EXTENSIONS.has(ext)) return 'video';
    if (IMAGE_EXTENSIONS.has(ext)) return 'image';
    if (HTML_EXTENSIONS.has(ext)) return 'html';

    if (isRemote) return 'html';
    return VALID_TYPES.has(fallback) ? fallback : 'image';
}

function clampNumber(value, min, max, fallback) {
    const num = Number(value);
    if (!Number.isFinite(num)) return fallback;
    return Math.min(max, Math.max(min, num));
}

function deriveDefaultTitle(sourcePathOrUrl) {
    if (typeof sourcePathOrUrl !== 'string' || !sourcePathOrUrl.trim()) {
        return '未命名壁纸';
    }
    const trimmed = sourcePathOrUrl.trim();
    if (isHttpUrl(trimmed)) {
        try {
            const parsed = new URL(trimmed);
            const base = path.basename(parsed.pathname);
            return base && base !== '/' ? decodeURIComponent(base) : parsed.hostname;
        } catch {
            return trimmed;
        }
    }
    const base = path.basename(trimmed);
    // Remove cache hash prefix like dl_<16hex>_ or <16hex>_ or <13digits>_
    return base.replace(/^(?:dl_[a-f0-9]{16}_|[a-f0-9]{16}_|\d{13}_)/i, '') || base;
}

function normalizeWallpaperEntry(entry) {
    if (!entry || typeof entry !== 'object' || typeof entry.path !== 'string' || !entry.path.trim()) {
        return null;
    }

    const cleanPath = entry.path.trim();
    const type = VALID_TYPES.has(entry.type) ? entry.type : inferMediaType(cleanPath);
    const fit = VALID_FITS.has(entry.fit) ? entry.fit : 'cover';
    const volume = clampNumber(entry.volume, 0, 1, 0);
    const playbackRate = clampNumber(entry.playbackRate, 0.25, 2, 1);
    const title = typeof entry.title === 'string' && entry.title.trim()
        ? entry.title.trim()
        : deriveDefaultTitle(cleanPath);
    const timestamp = Number.isFinite(Number(entry.timestamp)) ? Number(entry.timestamp) : Date.now();

    const normalized = {
        path: cleanPath,
        type,
        fit,
        volume,
        playbackRate,
        title,
        timestamp
    };

    if (typeof entry.sourceUrl === 'string' && isHttpUrl(entry.sourceUrl)) {
        normalized.sourceUrl = entry.sourceUrl.trim();
    }

    return normalized;
}

function sanitizeFilename(rawName, fallback = 'wallpaper.bin') {
    const ext = path.extname(rawName || '').toLowerCase().replace(/[^a-z0-9.]/g, '').slice(0, 10);
    const base = path.basename(rawName || '', path.extname(rawName || ''))
        .replace(/[^a-zA-Z0-9._-]/g, '_')
        .replace(/_+/g, '_')
        .replace(/^[._-]+|[._-]+$/g, '')
        .slice(0, 64);

    if (!base) {
        return ext ? `file${ext}` : fallback;
    }
    return `${base}${ext}`;
}

function formatBytes(bytes) {
    const num = Number(bytes);
    if (!Number.isFinite(num) || num <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    const exponent = Math.min(Math.floor(Math.log(num) / Math.log(1024)), units.length - 1);
    const value = num / (1024 ** exponent);
    return `${value >= 100 || exponent === 0 ? value.toFixed(0) : value.toFixed(1)} ${units[exponent]}`;
}

module.exports = {
    IMAGE_EXTENSIONS,
    VIDEO_EXTENSIONS,
    HTML_EXTENSIONS,
    VALID_TYPES,
    VALID_FITS,
    isHttpUrl,
    validateRemoteUrl,
    toMediaSource,
    inferMediaType,
    clampNumber,
    deriveDefaultTitle,
    normalizeWallpaperEntry,
    sanitizeFilename,
    formatBytes
};
