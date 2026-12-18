const crypto = require('crypto');
const { execFile } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { promisify } = require('util');

const { computeFileHash } = require('./cache-manager');

const execFileAsync = promisify(execFile);

const ENCODING_VERSION = 3;

function findFfmpegBinary() {
    const candidates = [
        '/opt/homebrew/bin/ffmpeg',
        '/usr/local/bin/ffmpeg',
        '/usr/bin/ffmpeg'
    ];
    for (const candidate of candidates) {
        if (fs.existsSync(candidate)) return candidate;
    }
    return null;
}

function writeJsonAtomic(filePath, data) {
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    const tmpPath = `${filePath}.tmp.${process.pid}.${Date.now()}`;
    fs.writeFileSync(tmpPath, JSON.stringify(data, null, 2), 'utf-8');
    fs.renameSync(tmpPath, filePath);
}

class LockScreenManager {
    constructor(options = {}) {
        const homeDir = options.homeDir || os.homedir();
        const userDataDir = options.userDataDir || path.join(os.tmpdir(), 'wallpaper-mac');
        const bundledResourcesDir = options.bundledResourcesDir || path.resolve(__dirname, '../../resources');

        this.platform = options.platform || process.platform;
        this.homeDir = homeDir;
        this.userDataDir = userDataDir;
        this.bundledResourcesDir = bundledResourcesDir;
        this.execFile = options.execFile || execFileAsync;

        this.helperBinPath = path.join(bundledResourcesDir, 'lockscreen-helper');

        const appleWallpaperRoot = path.join(homeDir, 'Library', 'Application Support', 'com.apple.wallpaper');
        this.indexPlistPath = path.join(appleWallpaperRoot, 'Store', 'Index.plist');
        this.aerialsRootDir = path.join(appleWallpaperRoot, 'aerials');
        this.aerialsManifestPath = path.join(this.aerialsRootDir, 'manifest', 'entries.json');
        this.aerialsVideosDir = path.join(this.aerialsRootDir, 'videos');
        this.aerialsThumbsDir = path.join(this.aerialsRootDir, 'thumbnails');

        this.backupPlistPath = path.join(userDataDir, 'system-index-plist.backup');
        this.aerialSlotMetaPath = path.join(userDataDir, 'aerial-slot.json');
        this.posterDir = path.join(userDataDir, 'lockscreen_assets');
        this.aerialCacheDir = path.join(userDataDir, 'lockscreen_aerial_cache');
        this.inFlightEncodes = new Map();
    }

    isNativeAerialSupported() {
        if (this.platform !== 'darwin') return false;
        if (!fs.existsSync(this.aerialsManifestPath) || !fs.existsSync(this.aerialsVideosDir)) {
            return false;
        }
        try {
            fs.accessSync(this.aerialsVideosDir, fs.constants.W_OK);
            return true;
        } catch {
            return false;
        }
    }

    getAllocatedAerialSlotMeta() {
        if (!fs.existsSync(this.aerialSlotMetaPath)) return null;
        try {
            const parsed = JSON.parse(fs.readFileSync(this.aerialSlotMetaPath, 'utf-8'));
            if (parsed && typeof parsed.assetId === 'string' && parsed.assetId.trim()) {
                return parsed;
            }
        } catch {
            return null;
        }
        return null;
    }

    getStatus() {
        const supported = this.isNativeAerialSupported();
        const slot = this.getAllocatedAerialSlotMeta();
        return {
            supported,
            aerialSlotAssetId: slot ? slot.assetId : null,
            encodingVersion: slot ? (slot.encodingVersion || 0) : 0,
            helperReady: fs.existsSync(this.helperBinPath),
            hasBackup: fs.existsSync(this.backupPlistPath),
            indexPlistExists: fs.existsSync(this.indexPlistPath),
            ffmpegAvailable: Boolean(findFfmpegBinary())
        };
    }

    ensureBackupExists() {
        if (fs.existsSync(this.backupPlistPath)) return false;
        if (!fs.existsSync(this.indexPlistPath)) return false;
        fs.mkdirSync(path.dirname(this.backupPlistPath), { recursive: true });
        fs.copyFileSync(this.indexPlistPath, this.backupPlistPath);
        return true;
    }

    async _clearImmutableFlag(filePath) {
        if (!fs.existsSync(filePath)) return;
        try {
            await this.execFile('/usr/bin/chflags', ['nouchg', filePath]);
        } catch {
            // safe to ignore if not locked
        }
    }

    async _stampNativeAerialXattrs(filePath, sourceUrl, contentTag) {
        if (!fs.existsSync(filePath)) return;
        try {
            if (sourceUrl) {
                await this.execFile('/usr/bin/xattr', ['-w', 'SourceURL', sourceUrl, filePath]);
            }
            if (contentTag) {
                await this.execFile('/usr/bin/xattr', ['-w', 'LastETag', `"${contentTag}"`, filePath]);
            }
        } catch (err) {
            console.warn('Failed to stamp aerial xattrs:', err.message);
        }
    }

    _lookupManifestSourceUrl(assetId) {
        if (!fs.existsSync(this.aerialsManifestPath)) return '';
        try {
            const manifest = JSON.parse(fs.readFileSync(this.aerialsManifestPath, 'utf-8'));
            const assets = Array.isArray(manifest.assets) ? manifest.assets : [];
            const found = assets.find((item) => item && item.id === assetId);
            if (!found) return '';
            return found['url-4K-SDR-240FPS'] || found['url-4K-SDR-120FPS'] || '';
        } catch {
            return '';
        }
    }

    getOrAllocateAerialSlot() {
        const existing = this.getAllocatedAerialSlotMeta();
        if (existing) {
            if (!existing.sourceUrl) {
                existing.sourceUrl = this._lookupManifestSourceUrl(existing.assetId);
                writeJsonAtomic(this.aerialSlotMetaPath, existing);
            }
            return existing;
        }

        if (!fs.existsSync(this.aerialsManifestPath)) {
            throw new Error('当前系统未找到 macOS 原生 Aerial 清单 entries.json');
        }

        const manifest = JSON.parse(fs.readFileSync(this.aerialsManifestPath, 'utf-8'));
        const assets = Array.isArray(manifest.assets) ? manifest.assets : [];
        if (assets.length === 0) {
            throw new Error('系统 Aerial 清单为空，无法分配锁屏槽位');
        }

        // Prefer an official asset ID whose .mov has NOT been downloaded by the user
        let chosen = assets.find((item) => {
            if (!item || typeof item.id !== 'string' || !item.id.trim()) return false;
            return !fs.existsSync(path.join(this.aerialsVideosDir, `${item.id}.mov`));
        });

        let originalVideoBackupPath = null;
        if (!chosen) {
            chosen = assets.find((item) => item && typeof item.id === 'string' && item.id.trim());
            const existingVideo = path.join(this.aerialsVideosDir, `${chosen.id}.mov`);
            if (fs.existsSync(existingVideo)) {
                originalVideoBackupPath = path.join(this.userDataDir, `aerial-orig-${chosen.id}.mov`);
                if (!fs.existsSync(originalVideoBackupPath)) {
                    fs.mkdirSync(this.userDataDir, { recursive: true });
                    fs.copyFileSync(existingVideo, originalVideoBackupPath);
                }
            }
        }

        const assetId = chosen.id;
        const sourceUrl = chosen['url-4K-SDR-240FPS'] || chosen['url-4K-SDR-120FPS'] || '';

        let originalThumbBackupPath = null;
        const origThumb = path.join(this.aerialsThumbsDir, `${assetId}.png`);
        if (fs.existsSync(origThumb)) {
            originalThumbBackupPath = path.join(this.userDataDir, `aerial-thumb-${assetId}.backup.png`);
            if (!fs.existsSync(originalThumbBackupPath)) {
                fs.mkdirSync(this.userDataDir, { recursive: true });
                fs.copyFileSync(origThumb, originalThumbBackupPath);
            }
        }

        const meta = {
            assetId,
            sourceUrl,
            allocatedAt: Date.now(),
            originalThumbBackupPath,
            originalVideoBackupPath,
            encodingVersion: 0
        };
        writeJsonAtomic(this.aerialSlotMetaPath, meta);
        return meta;
    }

    async _encodeVideoForNativeAerial(sourcePath, playbackRate = 1) {
        fs.mkdirSync(this.aerialCacheDir, { recursive: true });
        const fileHash = await computeFileHash(sourcePath);
        const rate = Number.isFinite(Number(playbackRate)) ? Number(playbackRate) : 1;
        const cacheKey = crypto
            .createHash('sha256')
            .update(`${fileHash}|rate=${rate.toFixed(2)}|aerial-cgop-x265-v2`)
            .digest('hex')
            .slice(0, 20);
        const cachedMov = path.join(this.aerialCacheDir, `${cacheKey}.mov`);
        if (fs.existsSync(cachedMov) && fs.statSync(cachedMov).size > 0) {
            return { movPath: cachedMov, cacheKey };
        }

        if (this.inFlightEncodes.has(cacheKey)) {
            return this.inFlightEncodes.get(cacheKey);
        }

        const encodePromise = (async () => {
            const tmpMov = `${cachedMov}.${process.pid}.${Date.now()}.part.mov`;
            const ffmpeg = findFfmpegBinary();

            try {
                if (ffmpeg) {
                    const vfParts = [];
                    if (Math.abs(rate - 1) > 0.01) {
                        vfParts.push(`setpts=${(1 / rate).toFixed(4)}*PTS`);
                    }
                    vfParts.push('scale=trunc(iw/2)*2:trunc(ih/2)*2');
                    const vf = vfParts.join(',');

                    const encoderAttempts = [
                        // 1. Strict Closed-GOP HEVC via libx265 (clean single track, no tmcd)
                        [
                            '-y', '-i', sourcePath,
                            '-map', '0:v:0',
                            '-dn', '-sn', '-an',
                            '-vf', vf,
                            '-c:v', 'libx265',
                            '-preset', 'ultrafast',
                            '-crf', '22',
                            '-tag:v', 'hvc1',
                            '-pix_fmt', 'yuv420p',
                            '-g', '60',
                            '-keyint_min', '60',
                            '-flags', '+cgop',
                            '-x265-params', 'open-gop=0:keyint=60:min-keyint=60:scenecut=0:bframes=0:repeat-headers=1:log-level=error',
                            '-write_tmcd', '0',
                            '-movflags', '+faststart',
                            tmpMov
                        ],
                        // 2. Fallback: Apple Silicon hardware HEVC
                        [
                            '-y', '-i', sourcePath,
                            '-map', '0:v:0',
                            '-dn', '-sn', '-an',
                            '-vf', vf,
                            '-c:v', 'hevc_videotoolbox',
                            '-tag:v', 'hvc1',
                            '-pix_fmt', 'yuv420p',
                            '-b:v', '12M',
                            '-g', '60',
                            '-bf', '0',
                            '-allow_sw', '1',
                            '-write_tmcd', '0',
                            '-movflags', '+faststart',
                            tmpMov
                        ]
                    ];

                    let lastErr = null;
                    for (const args of encoderAttempts) {
                        try {
                            await this.execFile(ffmpeg, args, { maxBuffer: 10 * 1024 * 1024 });
                            if (fs.existsSync(tmpMov) && fs.statSync(tmpMov).size > 0) {
                                fs.renameSync(tmpMov, cachedMov);
                                return { movPath: cachedMov, cacheKey };
                            }
                        } catch (err) {
                            lastErr = err;
                            fs.rmSync(tmpMov, { force: true });
                        }
                    }

                    if (lastErr) {
                        console.warn('ffmpeg aerial encoding failed, falling back to avconvert:', lastErr.message);
                    }
                }

                // Built-in macOS fallback: /usr/bin/avconvert
                await this.execFile('/usr/bin/avconvert', [
                    '--source', sourcePath,
                    '--output', tmpMov,
                    '--preset', 'PresetHEVC1920x1080',
                    '--replace'
                ], { maxBuffer: 10 * 1024 * 1024 });

                if (fs.existsSync(tmpMov) && fs.statSync(tmpMov).size > 0) {
                    fs.renameSync(tmpMov, cachedMov);
                    return { movPath: cachedMov, cacheKey };
                }

                throw new Error('视频转码输出为空');
            } catch (err) {
                throw new Error(`无法将视频转换为 macOS 原生锁屏格式 (.mov)：${err.message}`);
            } finally {
                fs.rmSync(tmpMov, { force: true });
            }
        })();

        this.inFlightEncodes.set(cacheKey, encodePromise);
        try {
            return await encodePromise;
        } finally {
            this.inFlightEncodes.delete(cacheKey);
        }
    }

    async _extractThumbnail(videoPath) {
        fs.mkdirSync(this.posterDir, { recursive: true });
        const thumbPath = path.join(this.posterDir, 'lockscreen-thumb.png');

        if (fs.existsSync(this.helperBinPath)) {
            try {
                await this.execFile(this.helperBinPath, ['extract-frame', videoPath, thumbPath]);
                if (fs.existsSync(thumbPath) && fs.statSync(thumbPath).size > 0) {
                    return thumbPath;
                }
            } catch (err) {
                console.warn('Native extract-frame failed, trying ffmpeg:', err.message);
            }
        }

        const ffmpeg = findFfmpegBinary();
        if (ffmpeg) {
            try {
                await this.execFile(ffmpeg, [
                    '-y', '-ss', '00:00:00.5', '-i', videoPath,
                    '-frames:v', '1', thumbPath
                ]);
                if (fs.existsSync(thumbPath) && fs.statSync(thumbPath).size > 0) {
                    return thumbPath;
                }
            } catch {
                // ignore
            }
        }

        return null;
    }

    async restartWallpaperAgent() {
        if (this.platform !== 'darwin') return false;
        // Always restart WallpaperAgent (never WallpaperAerialsExtension alone), so launchd
        // cleanly respawns BOTH WallpaperAgent and its XPC WallpaperAerialsExtension together.
        try {
            await this.execFile('/usr/bin/killall', ['WallpaperAgent']);
            return true;
        } catch {
            return false;
        }
    }

    async apply(lockConfig, resolvedEntry) {
        if (!this.isNativeAerialSupported()) {
            throw new Error('当前 macOS 版本不支持用户态原生动态锁屏通道');
        }
        if (!lockConfig || !lockConfig.enabled) {
            return { applied: false };
        }
        if (!resolvedEntry || !resolvedEntry.path) {
            throw new Error('请先为主屏或动态锁屏选择一个视频文件');
        }
        if (resolvedEntry.type !== 'video') {
            throw new Error('动态锁屏仅支持视频壁纸，请选择 MP4 / MOV / WebM / MKV 视频');
        }
        if (!fs.existsSync(resolvedEntry.path)) {
            throw new Error(`找不到锁屏视频文件：${resolvedEntry.path}`);
        }
        if (!fs.existsSync(this.helperBinPath)) {
            throw new Error('缺少原生工具 lockscreen-helper，请先运行 pnpm run build:native');
        }

        this.ensureBackupExists();

        const { movPath, cacheKey } = await this._encodeVideoForNativeAerial(
            resolvedEntry.path,
            lockConfig.playbackRate || 1
        );

        const slot = this.getOrAllocateAerialSlot();
        const destVideoPath = path.join(this.aerialsVideosDir, `${slot.assetId}.mov`);

        // Clear any legacy uchg flag, write clean copy, and stamp native SourceURL + LastETag xattrs
        await this._clearImmutableFlag(destVideoPath);
        const tmpDest = `${destVideoPath}.tmp.${process.pid}`;
        fs.copyFileSync(movPath, tmpDest);
        fs.renameSync(tmpDest, destVideoPath);
        await this._stampNativeAerialXattrs(destVideoPath, slot.sourceUrl, cacheKey);

        // Update preview thumbnail in macOS System Settings
        const thumbPath = await this._extractThumbnail(movPath);
        if (thumbPath && fs.existsSync(this.aerialsThumbsDir)) {
            const destThumb = path.join(this.aerialsThumbsDir, `${slot.assetId}.png`);
            try {
                await this._clearImmutableFlag(destThumb);
                fs.copyFileSync(thumbPath, destThumb);
            } catch (err) {
                console.warn('Failed to update aerial thumbnail:', err.message);
            }
        }

        // Write native Apple Type=linked Aerial configuration into Index.plist
        if (fs.existsSync(this.indexPlistPath)) {
            await this.execFile(this.helperBinPath, [
                'apply-plist',
                '--index', this.indexPlistPath,
                '--aerial-id', slot.assetId
            ]);
        }

        writeJsonAtomic(this.aerialSlotMetaPath, {
            ...slot,
            encodingVersion: ENCODING_VERSION,
            lastAppliedAt: Date.now()
        });

        await this.restartWallpaperAgent();

        return {
            applied: true,
            aerialAssetId: slot.assetId,
            activeTitle: resolvedEntry.title || null
        };
    }

    async cleanupNativeAerialSlot() {
        const slot = this.getAllocatedAerialSlotMeta();
        if (!slot) return false;

        const destVideoPath = path.join(this.aerialsVideosDir, `${slot.assetId}.mov`);
        try {
            await this._clearImmutableFlag(destVideoPath);
            if (slot.originalVideoBackupPath && fs.existsSync(slot.originalVideoBackupPath)) {
                fs.copyFileSync(slot.originalVideoBackupPath, destVideoPath);
                fs.rmSync(slot.originalVideoBackupPath, { force: true });
            } else if (fs.existsSync(destVideoPath)) {
                fs.unlinkSync(destVideoPath);
            }
        } catch (err) {
            console.warn('Failed to cleanup aerial slot video:', err.message);
        }

        if (slot.originalThumbBackupPath && fs.existsSync(slot.originalThumbBackupPath)) {
            const destThumb = path.join(this.aerialsThumbsDir, `${slot.assetId}.png`);
            try {
                await this._clearImmutableFlag(destThumb);
                fs.copyFileSync(slot.originalThumbBackupPath, destThumb);
                fs.rmSync(slot.originalThumbBackupPath, { force: true });
            } catch (err) {
                console.warn('Failed to restore aerial thumbnail:', err.message);
            }
        }

        fs.rmSync(this.aerialSlotMetaPath, { force: true });
        return true;
    }

    async restoreSystemDefault() {
        if (this.platform !== 'darwin') {
            return { restored: false };
        }

        await this.cleanupNativeAerialSlot();

        if (!fs.existsSync(this.backupPlistPath)) {
            await this.restartWallpaperAgent();
            return { restored: false, reason: 'no-backup' };
        }

        const tmpPath = `${this.indexPlistPath}.restore.${process.pid}.${Date.now()}`;
        fs.copyFileSync(this.backupPlistPath, tmpPath);
        fs.renameSync(tmpPath, this.indexPlistPath);
        await this.restartWallpaperAgent();
        return { restored: true };
    }

    async previewNativeLockScreen() {
        if (this.platform !== 'darwin') {
            throw new Error('仅支持在 macOS 上预览动态锁屏');
        }
        await this.execFile('/usr/bin/open', ['-a', 'ScreenSaverEngine']);
        return true;
    }
}

module.exports = {
    LockScreenManager,
    findFfmpegBinary,
    ENCODING_VERSION
};
