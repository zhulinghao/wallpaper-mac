const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { Readable } = require('stream');
const {
    isHttpUrl,
    validateRemoteUrl,
    sanitizeFilename
} = require('../shared/media-utils');

const DEFAULT_USER_AGENT =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

function getRefererForUrl(urlObj) {
    const host = urlObj.hostname.toLowerCase();
    if (host.includes('miyoushe.com') || host.includes('mihoyo.com')) {
        return 'https://www.miyoushe.com/';
    }
    if (host.includes('kurobbs.com')) {
        return 'https://www.kurobbs.com/';
    }
    return `${urlObj.origin}/`;
}

function getExtensionFromContentType(contentType) {
    if (!contentType) return '';
    const mime = contentType.split(';')[0].trim().toLowerCase();
    const map = {
        'image/jpeg': '.jpg',
        'image/jpg': '.jpg',
        'image/png': '.png',
        'image/webp': '.webp',
        'image/gif': '.gif',
        'image/avif': '.avif',
        'video/mp4': '.mp4',
        'video/webm': '.webm',
        'video/quicktime': '.mov',
        'video/x-matroska': '.mkv'
    };
    return map[mime] || '';
}

function hashString(input) {
    return crypto.createHash('sha256').update(String(input)).digest('hex').slice(0, 16);
}

function computeFileHash(filePath) {
    return new Promise((resolve, reject) => {
        const hash = crypto.createHash('sha256');
        const stream = fs.createReadStream(filePath);
        stream.on('data', (chunk) => hash.update(chunk));
        stream.on('error', reject);
        stream.on('end', () => resolve(hash.digest('hex').slice(0, 16)));
    });
}

class CacheManager {
    constructor(cacheDir) {
        this.cacheDir = path.resolve(cacheDir);
        this.activeDownloads = new Map(); // downloadId -> { controller, tempPath }
        this.ensureCacheDir();
    }

    ensureCacheDir() {
        if (!fs.existsSync(this.cacheDir)) {
            fs.mkdirSync(this.cacheDir, { recursive: true });
        }
    }

    isInsideCache(targetPath) {
        if (typeof targetPath !== 'string' || !targetPath.trim() || isHttpUrl(targetPath)) {
            return false;
        }
        const resolved = path.resolve(targetPath);
        const rel = path.relative(this.cacheDir, resolved);
        return Boolean(rel) && !rel.startsWith('..') && !path.isAbsolute(rel);
    }

    async cacheLocalResource(sourcePath, type) {
        if (!sourcePath) {
            throw new Error('缺少媒体文件路径');
        }

        // Preserve remote URLs and local HTML projects in place so relative assets never break
        if (isHttpUrl(sourcePath) || type === 'html') {
            return sourcePath;
        }

        const resolvedSource = path.resolve(sourcePath);
        if (this.isInsideCache(resolvedSource)) {
            if (!fs.existsSync(resolvedSource)) {
                throw new Error('缓存中的壁纸文件已不存在');
            }
            return resolvedSource;
        }

        if (!fs.existsSync(resolvedSource)) {
            throw new Error(`找不到所选文件: ${resolvedSource}`);
        }

        this.ensureCacheDir();

        const contentHash = await computeFileHash(resolvedSource);
        const safeBasename = sanitizeFilename(path.basename(resolvedSource), 'media.bin');
        const destPath = path.join(this.cacheDir, `${contentHash}_${safeBasename}`);

        // Content-addressed deduplication: reuse existing cached copy immediately
        if (fs.existsSync(destPath)) {
            const stat = await fs.promises.stat(destPath);
            if (stat.size > 0) {
                return destPath;
            }
        }

        const tempPath = `${destPath}.${process.pid}.${Date.now()}.part`;
        try {
            await fs.promises.copyFile(resolvedSource, tempPath);
            await fs.promises.rename(tempPath, destPath);
            return destPath;
        } catch (err) {
            await fs.promises.unlink(tempPath).catch(() => {});
            throw err;
        }
    }

    getCachedPathForUrl(rawUrl) {
        let validUrl;
        try {
            validUrl = validateRemoteUrl(rawUrl);
        } catch {
            return null;
        }

        if (!fs.existsSync(this.cacheDir)) return null;
        const prefix = `dl_${hashString(validUrl)}_`;

        try {
            const entries = fs.readdirSync(this.cacheDir);
            for (const name of entries) {
                if (name.startsWith(prefix) && !name.endsWith('.part')) {
                    const fullPath = path.join(this.cacheDir, name);
                    const stat = fs.statSync(fullPath);
                    if (stat.isFile() && stat.size > 0) {
                        return fullPath;
                    }
                }
            }
        } catch {
            return null;
        }

        return null;
    }

    getCachedUrlHashSet() {
        const set = new Set();
        if (!fs.existsSync(this.cacheDir)) return set;
        try {
            for (const name of fs.readdirSync(this.cacheDir)) {
                if (name.endsWith('.part')) continue;
                const match = name.match(/^dl_([a-f0-9]{16})_/);
                if (match) {
                    set.add(match[1]);
                }
            }
        } catch {
            // ignore
        }
        return set;
    }

    getUrlHash(rawUrl) {
        try {
            return hashString(validateRemoteUrl(rawUrl));
        } catch {
            return '';
        }
    }

    cancelDownload(downloadId) {
        const task = this.activeDownloads.get(downloadId);
        if (!task) return false;
        task.cancelled = true;
        task.controller.abort();
        return true;
    }

    async downloadRemoteResource(rawUrl, options = {}) {
        const {
            downloadId = `dl_${Date.now()}_${Math.random().toString(36).slice(2, 8)}`,
            onProgress = null,
            idleTimeoutMs = 30000,
            fetchImpl = globalThis.fetch
        } = options;

        const validUrl = validateRemoteUrl(rawUrl);
        this.ensureCacheDir();

        // Reuse existing download if already cached
        const existingPath = this.getCachedPathForUrl(validUrl);
        if (existingPath) {
            const stat = await fs.promises.stat(existingPath);
            if (typeof onProgress === 'function') {
                onProgress({
                    downloadId,
                    url: validUrl,
                    receivedBytes: stat.size,
                    totalBytes: stat.size,
                    percent: 100,
                    cached: true
                });
            }
            return { filePath: existingPath, cached: true, downloadId };
        }

        const urlObj = new URL(validUrl);
        const controller = new AbortController();
        const task = { controller, tempPath: null, cancelled: false, timedOut: false };
        this.activeDownloads.set(downloadId, task);

        let idleTimer = null;
        const resetIdleTimer = () => {
            if (idleTimer) clearTimeout(idleTimer);
            idleTimer = setTimeout(() => {
                task.timedOut = true;
                controller.abort();
            }, idleTimeoutMs);
        };

        try {
            resetIdleTimer();
            const response = await fetchImpl(validUrl, {
                signal: controller.signal,
                headers: {
                    'User-Agent': DEFAULT_USER_AGENT,
                    'Referer': getRefererForUrl(urlObj)
                }
            });

            if (!response.ok) {
                throw new Error(`下载失败 (HTTP ${response.status} ${response.statusText || ''})`.trim());
            }

            const totalBytesHeader = response.headers && typeof response.headers.get === 'function'
                ? Number(response.headers.get('content-length'))
                : 0;
            const totalBytes = Number.isFinite(totalBytesHeader) && totalBytesHeader > 0 ? totalBytesHeader : 0;
            const contentType = response.headers && typeof response.headers.get === 'function'
                ? response.headers.get('content-type') || ''
                : '';

            // Reject HTML/JSON/plain-text error pages disguised as 200 OK media downloads
            const mime = contentType.split(';')[0].trim().toLowerCase();
            if (
                mime === 'text/html' ||
                mime === 'application/xhtml+xml' ||
                mime === 'text/plain' ||
                mime === 'application/json'
            ) {
                throw new Error(`远端资源已失效或受防盗链限制（返回类型: ${mime}）`);
            }

            const urlBasename = path.basename(urlObj.pathname) || 'wallpaper';
            let safeBasename = sanitizeFilename(urlBasename, 'wallpaper.jpg');
            if (!path.extname(safeBasename)) {
                const inferredExt = getExtensionFromContentType(contentType) || '.jpg';
                safeBasename += inferredExt;
            }

            const urlHash = hashString(validUrl);
            const destPath = path.join(this.cacheDir, `dl_${urlHash}_${safeBasename}`);
            const tempPath = `${destPath}.${process.pid}.${Date.now()}.part`;
            task.tempPath = tempPath;

            const writeStream = fs.createWriteStream(tempPath);
            let receivedBytes = 0;
            let lastEmitAt = 0;

            const emitProgress = (force = false) => {
                if (typeof onProgress !== 'function') return;
                const now = Date.now();
                if (!force && now - lastEmitAt < 80) return;
                lastEmitAt = now;
                const percent = totalBytes > 0
                    ? Math.min(99, Math.round((receivedBytes / totalBytes) * 100))
                    : null;
                onProgress({
                    downloadId,
                    url: validUrl,
                    receivedBytes,
                    totalBytes,
                    percent,
                    cached: false
                });
            };

            const sourceStream = response.body
                ? (typeof response.body.getReader === 'function' ? Readable.fromWeb(response.body) : response.body)
                : Readable.from([Buffer.from(await response.arrayBuffer())]);

            await new Promise((resolve, reject) => {
                let settled = false;
                const fail = (err) => {
                    if (settled) return;
                    settled = true;
                    sourceStream.destroy();
                    writeStream.destroy();
                    reject(err);
                };

                const onAbort = () => {
                    fail(new Error(task.timedOut ? '下载超时：网络连接中断或长时间无响应' : '已取消下载'));
                };
                controller.signal.addEventListener('abort', onAbort, { once: true });

                sourceStream.on('data', (chunk) => {
                    resetIdleTimer();
                    receivedBytes += chunk.length;
                    emitProgress(false);
                    if (!writeStream.write(chunk)) {
                        sourceStream.pause();
                        writeStream.once('drain', () => sourceStream.resume());
                    }
                });

                sourceStream.on('error', fail);
                writeStream.on('error', fail);

                sourceStream.on('end', () => {
                    writeStream.end();
                });

                writeStream.on('finish', () => {
                    controller.signal.removeEventListener('abort', onAbort);
                    if (settled) return;
                    settled = true;
                    resolve();
                });
            });

            if (receivedBytes === 0) {
                throw new Error('下载的文件为空');
            }

            await fs.promises.rename(tempPath, destPath);
            task.tempPath = null;

            if (typeof onProgress === 'function') {
                onProgress({
                    downloadId,
                    url: validUrl,
                    receivedBytes,
                    totalBytes: totalBytes || receivedBytes,
                    percent: 100,
                    cached: false
                });
            }

            return { filePath: destPath, cached: false, downloadId };
        } catch (err) {
            if (task.tempPath) {
                await fs.promises.unlink(task.tempPath).catch(() => {});
            }
            if (task.cancelled) {
                const cancelErr = new Error('已取消下载');
                cancelErr.code = 'DOWNLOAD_CANCELLED';
                throw cancelErr;
            }
            if (task.timedOut || err.name === 'AbortError') {
                const timeoutErr = new Error('下载超时，请检查网络后重试');
                timeoutErr.code = 'DOWNLOAD_TIMEOUT';
                throw timeoutErr;
            }
            throw err;
        } finally {
            if (idleTimer) clearTimeout(idleTimer);
            this.activeDownloads.delete(downloadId);
        }
    }

    getCacheStats(referencedPaths = new Set()) {
        this.ensureCacheDir();
        const activeTempPaths = new Set(
            Array.from(this.activeDownloads.values())
                .map((item) => item.tempPath)
                .filter(Boolean)
                .map((p) => path.resolve(p))
        );

        let totalFiles = 0;
        let totalBytes = 0;
        let unusedFiles = 0;
        let unusedBytes = 0;

        for (const name of fs.readdirSync(this.cacheDir)) {
            const fullPath = path.resolve(this.cacheDir, name);
            let stat;
            try {
                stat = fs.statSync(fullPath);
            } catch {
                continue;
            }
            if (!stat.isFile()) continue;

            totalFiles += 1;
            totalBytes += stat.size;

            const isActivePart = activeTempPaths.has(fullPath);
            const isProtected = referencedPaths.has(fullPath);
            if (!isActivePart && (!isProtected || name.endsWith('.part'))) {
                unusedFiles += 1;
                unusedBytes += stat.size;
            }
        }

        return {
            cacheDir: this.cacheDir,
            totalFiles,
            totalBytes,
            unusedFiles,
            unusedBytes
        };
    }

    cleanupUnusedCache(referencedPaths = new Set()) {
        this.ensureCacheDir();
        const activeTempPaths = new Set(
            Array.from(this.activeDownloads.values())
                .map((item) => item.tempPath)
                .filter(Boolean)
                .map((p) => path.resolve(p))
        );

        let removedCount = 0;
        let freedBytes = 0;

        for (const name of fs.readdirSync(this.cacheDir)) {
            const fullPath = path.resolve(this.cacheDir, name);
            if (activeTempPaths.has(fullPath)) continue;

            let stat;
            try {
                stat = fs.statSync(fullPath);
            } catch {
                continue;
            }
            if (!stat.isFile()) continue;

            if (name.endsWith('.part') || !referencedPaths.has(fullPath)) {
                try {
                    fs.unlinkSync(fullPath);
                    removedCount += 1;
                    freedBytes += stat.size;
                } catch (err) {
                    console.error('Failed to remove unused cache file:', fullPath, err);
                }
            }
        }

        return { removedCount, freedBytes };
    }

    removeFileIfCachedAndUnused(filePath, isInUse) {
        if (!filePath || isInUse || !this.isInsideCache(filePath)) {
            return false;
        }
        try {
            if (fs.existsSync(filePath)) {
                fs.unlinkSync(filePath);
                return true;
            }
        } catch (err) {
            console.error('Failed to delete cached file:', filePath, err);
        }
        return false;
    }
}

module.exports = {
    CacheManager,
    computeFileHash,
    hashString
};
