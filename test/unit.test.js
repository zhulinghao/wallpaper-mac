const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { Readable } = require('node:stream');

const {
    isHttpUrl,
    validateRemoteUrl,
    toMediaSource,
    inferMediaType,
    normalizeWallpaperEntry,
    sanitizeFilename,
    formatBytes
} = require('../src/shared/media-utils');
const { ConfigStore, MAX_HISTORY_ITEMS } = require('../src/services/config-store');
const { CacheManager } = require('../src/services/cache-manager');
const { LockScreenManager, findFfmpegBinary } = require('../src/services/lockscreen-manager');
const { generateDefaultTrayPngBuffer } = require('../src/services/tray-icon');
const { execFileSync } = require('node:child_process');

function makeTempDir(prefix) {
    return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

test('media-utils: encodes special characters in file paths safely', () => {
    const weirdPath = '/tmp/我的壁纸 #1 100% ?test.png';
    const mediaUrl = toMediaSource(weirdPath);
    assert.ok(mediaUrl.startsWith('file:///'));
    assert.ok(mediaUrl.includes('%23'), 'should encode #');
    assert.ok(mediaUrl.includes('%3F'), 'should encode ?');
    assert.ok(mediaUrl.includes('%25'), 'should encode %');
    assert.ok(mediaUrl.includes('%20'), 'should encode spaces');
});

test('media-utils: validates HTTP/HTTPS URLs and rejects unsafe schemes', () => {
    assert.equal(isHttpUrl('https://example.com/demo'), true);
    assert.equal(isHttpUrl('http://localhost:3000/page'), true);
    assert.equal(isHttpUrl('file:///etc/passwd'), false);
    assert.equal(isHttpUrl('javascript:alert(1)'), false);

    assert.equal(validateRemoteUrl('  https://example.com/a  '), 'https://example.com/a');
    assert.throws(() => validateRemoteUrl('file:///etc/passwd'));
    assert.throws(() => validateRemoteUrl('javascript:alert(1)'));
    assert.throws(() => validateRemoteUrl('data:text/html,<h1>hi</h1>'));
    assert.throws(() => validateRemoteUrl('not a url'));
});

test('media-utils: infers media types and normalizes legacy wallpaper entries', () => {
    assert.equal(inferMediaType('/a/b/clip.MP4'), 'video');
    assert.equal(inferMediaType('/a/b/bg.webp'), 'image');
    assert.equal(inferMediaType('/a/b/clock.html'), 'html');
    assert.equal(inferMediaType('https://example.com/live-clock'), 'html');
    assert.equal(inferMediaType('https://cdn.example.com/video.mp4?token=1'), 'video');

    const migrated = normalizeWallpaperEntry({
        path: '/Users/demo/wallpapers/dl_0123456789abcdef_scene.mp4',
        type: 'video',
        volume: 5,
        playbackRate: 99,
        fit: 'invalid'
    });

    assert.equal(migrated.type, 'video');
    assert.equal(migrated.fit, 'cover');
    assert.equal(migrated.volume, 1);
    assert.equal(migrated.playbackRate, 2);
    assert.equal(migrated.title, 'scene.mp4');

    assert.equal(sanitizeFilename('中文 名称/..test!.MP4'), 'test.mp4');
    assert.equal(formatBytes(0), '0 B');
    assert.equal(formatBytes(1536), '1.5 KB');
    assert.equal(formatBytes(5 * 1024 * 1024), '5.0 MB');
});

test('ConfigStore: migrates v1 config, handles corrupt JSON, updates options & deduplicates history', () => {
    const tmpDir = makeTempDir('wallpaper-mac-cfg-');
    try {
        const cfgPath = path.join(tmpDir, 'wallpaper-config.json');
        fs.writeFileSync(cfgPath, JSON.stringify({
            current: {
                '1': { path: '/tmp/a.jpg', type: 'image' }
            },
            history: [
                { path: '/tmp/a.jpg', type: 'image', timestamp: 100 },
                { path: '/tmp/a.jpg', type: 'image', timestamp: 200 }
            ]
        }));

        const store = new ConfigStore(cfgPath);
        const cur = store.getDisplayWallpaper(1);
        assert.equal(cur.fit, 'cover');
        assert.equal(cur.volume, 0);
        assert.equal(store.getHistory().length, 1);

        // Update options and persist
        const updated = store.updateDisplayOptions(1, { fit: 'contain', volume: 0.45, playbackRate: 1.25 });
        assert.equal(updated.fit, 'contain');
        assert.equal(updated.volume, 0.45);
        assert.equal(updated.playbackRate, 1.25);

        // Reload from disk to verify atomic write
        const reloaded = new ConfigStore(cfgPath);
        assert.equal(reloaded.getDisplayWallpaper(1).fit, 'contain');
        assert.equal(reloaded.getHistory()[0].fit, 'contain');

        // Verify history truncation cap
        for (let i = 0; i < MAX_HISTORY_ITEMS + 10; i++) {
            reloaded.setDisplayWallpaper(1, { path: `/tmp/file_${i}.png`, type: 'image' });
        }
        assert.equal(reloaded.getHistory().length, MAX_HISTORY_ITEMS);

        // Verify corrupt config recovery
        fs.writeFileSync(cfgPath, '{ broken json !!!');
        const recovered = new ConfigStore(cfgPath);
        assert.deepEqual(recovered.getCurrent(), {});
        const backups = fs.readdirSync(tmpDir).filter((f) => f.includes('.corrupt.'));
        assert.equal(backups.length, 1);
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }
});

test('CacheManager: deduplicates local files, preserves HTML in place, prevents prefix collision, and cleans orphans', async () => {
    const tmpDir = makeTempDir('wallpaper-mac-cache-');
    try {
        const cacheDir = path.join(tmpDir, 'wallpaper_cache');
        const siblingDir = path.join(tmpDir, 'wallpaper_cache_other');
        fs.mkdirSync(siblingDir, { recursive: true });

        const mgr = new CacheManager(cacheDir);

        // Prefix collision check
        const siblingFile = path.join(siblingDir, 'sample.png');
        fs.writeFileSync(siblingFile, Buffer.from('hello-image-bytes'));
        assert.equal(mgr.isInsideCache(siblingFile), false);

        // Local image content-addressed deduplication
        const cached1 = await mgr.cacheLocalResource(siblingFile, 'image');
        const cached2 = await mgr.cacheLocalResource(siblingFile, 'image');
        assert.equal(cached1, cached2);
        assert.equal(mgr.isInsideCache(cached1), true);
        assert.equal(fs.readdirSync(cacheDir).length, 1);

        // Local HTML file must stay in original folder to preserve relative assets
        const htmlFile = path.join(siblingDir, 'demo.html');
        fs.writeFileSync(htmlFile, '<html><body>demo</body></html>');
        const htmlResult = await mgr.cacheLocalResource(htmlFile, 'html');
        assert.equal(htmlResult, htmlFile);

        // Orphan + .part cleanup
        const orphanFile = path.join(cacheDir, 'old_orphan.jpg');
        const partFile = path.join(cacheDir, 'broken.jpg.part');
        fs.writeFileSync(orphanFile, Buffer.alloc(1024));
        fs.writeFileSync(partFile, Buffer.alloc(512));

        const protectedPaths = new Set([path.resolve(cached1)]);
        const statsBefore = mgr.getCacheStats(protectedPaths);
        assert.equal(statsBefore.totalFiles, 3);
        assert.equal(statsBefore.unusedFiles, 2);
        assert.equal(statsBefore.unusedBytes, 1536);

        const cleanup = mgr.cleanupUnusedCache(protectedPaths);
        assert.equal(cleanup.removedCount, 2);
        assert.equal(cleanup.freedBytes, 1536);
        assert.equal(fs.existsSync(cached1), true);
        assert.equal(fs.existsSync(orphanFile), false);
        assert.equal(fs.existsSync(partFile), false);

        // Never delete external user files even if not in use
        assert.equal(mgr.removeFileIfCachedAndUnused(siblingFile, false), false);
        assert.equal(fs.existsSync(siblingFile), true);

        // Do not delete cached file if still in use
        assert.equal(mgr.removeFileIfCachedAndUnused(cached1, true), false);
        assert.equal(fs.existsSync(cached1), true);

        // Delete cached file once unused
        assert.equal(mgr.removeFileIfCachedAndUnused(cached1, false), true);
        assert.equal(fs.existsSync(cached1), false);
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }
});

test('CacheManager: streams remote downloads with progress, cache hit reuse, and cancellation', async () => {
    const tmpDir = makeTempDir('wallpaper-mac-dl-');
    try {
        const cacheDir = path.join(tmpDir, 'wallpaper_cache');
        const mgr = new CacheManager(cacheDir);
        const testUrl = 'https://cdn.example.com/wallpapers/hero-4k.mp4';

        let fetchCount = 0;
        const payload = Buffer.alloc(64 * 1024, 0x42);

        const mockFetch = async () => {
            fetchCount += 1;
            const stream = Readable.from([
                payload.subarray(0, 32 * 1024),
                payload.subarray(32 * 1024)
            ]);
            return {
                ok: true,
                status: 200,
                statusText: 'OK',
                headers: new Map([
                    ['content-length', String(payload.length)],
                    ['content-type', 'video/mp4']
                ]),
                body: stream
            };
        };

        const progressEvents = [];
        const first = await mgr.downloadRemoteResource(testUrl, {
            downloadId: 'dl-1',
            fetchImpl: mockFetch,
            onProgress: (p) => progressEvents.push(p)
        });

        assert.equal(first.cached, false);
        assert.equal(fetchCount, 1);
        assert.equal(fs.statSync(first.filePath).size, payload.length);
        assert.equal(progressEvents[progressEvents.length - 1].percent, 100);

        // Second download of same URL should reuse cache with zero network calls
        const second = await mgr.downloadRemoteResource(testUrl, {
            downloadId: 'dl-2',
            fetchImpl: mockFetch
        });
        assert.equal(second.cached, true);
        assert.equal(second.filePath, first.filePath);
        assert.equal(fetchCount, 1);

        // Cancellation test
        const slowFetch = async (_url, { signal }) => {
            return new Promise((_resolve, reject) => {
                signal.addEventListener('abort', () => {
                    const err = new Error('aborted');
                    err.name = 'AbortError';
                    reject(err);
                });
            });
        };

        const cancelPromise = mgr.downloadRemoteResource('https://cdn.example.com/slow.mp4', {
            downloadId: 'dl-cancel',
            fetchImpl: slowFetch
        });
        setTimeout(() => mgr.cancelDownload('dl-cancel'), 20);

        await assert.rejects(cancelPromise, (err) => err.code === 'DOWNLOAD_CANCELLED');
        const remainingParts = fs.readdirSync(cacheDir).filter((n) => n.endsWith('.part'));
        assert.equal(remainingParts.length, 0);

        // Reject HTML error page disguised as HTTP 200 media download
        const htmlTrapFetch = async () => ({
            ok: true,
            status: 200,
            statusText: 'OK',
            headers: new Map([['content-type', 'text/html; charset=utf-8']]),
            body: Readable.from([Buffer.from('<!DOCTYPE html><html>blocked</html>')])
        });
        await assert.rejects(
            mgr.downloadRemoteResource('https://cdn.example.com/fake.mp4', {
                downloadId: 'dl-html',
                fetchImpl: htmlTrapFetch
            }),
            /失效|防盗链|text\/html/
        );
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }
});

test('tray-icon: generates valid distinct 32x32 Retina PNG buffers for active and paused states', () => {
    const activePng = generateDefaultTrayPngBuffer(false);
    const pausedPng = generateDefaultTrayPngBuffer(true);

    const pngSig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
    assert.deepEqual(activePng.subarray(0, 8), pngSig);
    assert.deepEqual(pausedPng.subarray(0, 8), pngSig);

    // Verify IHDR width & height = 32x32
    assert.equal(activePng.readUInt32BE(16), 32);
    assert.equal(activePng.readUInt32BE(20), 32);
    assert.equal(pausedPng.readUInt32BE(16), 32);
    assert.equal(pausedPng.readUInt32BE(20), 32);

    assert.notDeepEqual(activePng, pausedPng);
});

test('ConfigStore: manages video-only lockScreen configuration and protects custom lockscreen video path', () => {
    const tmpDir = makeTempDir('wallpaper-mac-ls-cfg-');
    try {
        const cfgPath = path.join(tmpDir, 'wallpaper-config.json');
        const store = new ConfigStore(cfgPath);

        assert.equal(store.getLockScreen().enabled, false);
        assert.equal(store.getLockScreen().mode, 'follow-primary');

        store.updateLockScreen({ enabled: true, playbackRate: 0.75 });
        store.setLockScreenCustomWallpaper({ path: '/tmp/lock-video.mp4', type: 'video', title: 'Lock Clip' });

        assert.equal(store.isPathInUse('/tmp/lock-video.mp4'), true);
        assert.equal(store.getReferencedPaths().has(path.resolve('/tmp/lock-video.mp4')), true);

        const reloaded = new ConfigStore(cfgPath);
        const ls = reloaded.getLockScreen();
        assert.equal(ls.enabled, true);
        assert.equal(ls.mode, 'custom');
        assert.equal(ls.playbackRate, 0.75);
        assert.equal(ls.customWallpaper.type, 'video');
        assert.equal(ls.customWallpaper.title, 'Lock Clip');
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }
});

test('LockScreenManager Native Aerial: enforces video-only, stamps SourceURL/LastETag xattrs, writes linked Index.plist, and restores cleanly', async () => {
    if (process.platform !== 'darwin') return;

    const tmpDir = makeTempDir('wallpaper-mac-aerial-');
    try {
        const fakeHome = path.join(tmpDir, 'home');
        const fakeUserData = path.join(tmpDir, 'userData');
        const bundledResources = path.resolve(__dirname, '../resources');

        const wallpaperRoot = path.join(fakeHome, 'Library', 'Application Support', 'com.apple.wallpaper');
        const storeDir = path.join(wallpaperRoot, 'Store');
        const manifestDir = path.join(wallpaperRoot, 'aerials', 'manifest');
        const videosDir = path.join(wallpaperRoot, 'aerials', 'videos');
        const thumbsDir = path.join(wallpaperRoot, 'aerials', 'thumbnails');

        fs.mkdirSync(storeDir, { recursive: true });
        fs.mkdirSync(manifestDir, { recursive: true });
        fs.mkdirSync(videosDir, { recursive: true });
        fs.mkdirSync(thumbsDir, { recursive: true });

        // Simulate one existing user-downloaded aerial (must NOT be touched!) and one unused slot
        const existingId = '11111111-1111-1111-1111-111111111111';
        const unusedSlotId = '22222222-2222-2222-2222-222222222222';
        const manifestUrl = 'https://sylvan.apple.com/Aerials/sample_240fps.mov';
        fs.writeFileSync(path.join(videosDir, `${existingId}.mov`), Buffer.from('apple-original-mov'));
        fs.writeFileSync(path.join(thumbsDir, `${unusedSlotId}.png`), Buffer.from('original-apple-thumb'));
        fs.writeFileSync(path.join(manifestDir, 'entries.json'), JSON.stringify({
            assets: [
                { id: existingId, accessibilityLabel: 'Downloaded' },
                { id: unusedSlotId, accessibilityLabel: 'Unused Official Slot', 'url-4K-SDR-240FPS': manifestUrl }
            ]
        }));

        const fakeIndexPlist = path.join(storeDir, 'Index.plist');
        execFileSync('/usr/bin/python3', [
            '-c',
            `
import plistlib, datetime
data = {
  'AllSpacesAndDisplays': '$null',
  'SystemDefault': {
    'Type': 'individual',
    'Desktop': {'Content': {'Choices': []}, 'LastSet': datetime.datetime.now()},
    'Idle': {'Content': {'Choices': []}, 'LastSet': datetime.datetime.now()}
  },
  'Displays': {},
  'Spaces': {}
}
with open(${JSON.stringify(fakeIndexPlist)}, 'wb') as f:
  plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
`
        ]);
        const originalIndexBytes = fs.readFileSync(fakeIndexPlist);

        const realExecFile = require('node:util').promisify(require('node:child_process').execFile);
        const killallTargets = [];
        const safeExecFile = async (cmd, args, opts) => {
            if (cmd === '/usr/bin/killall') {
                killallTargets.push(args[0]);
                return { stdout: '', stderr: '' };
            }
            return realExecFile(cmd, args, opts);
        };

        const mgr = new LockScreenManager({
            homeDir: fakeHome,
            userDataDir: fakeUserData,
            bundledResourcesDir: bundledResources,
            execFile: safeExecFile
        });

        assert.equal(mgr.isNativeAerialSupported(), true);

        // Non-video media must be rejected cleanly
        const sampleImg = path.join(tmpDir, 'not-a-video.png');
        fs.writeFileSync(sampleImg, generateDefaultTrayPngBuffer(false));
        await assert.rejects(
            mgr.apply({ enabled: true, mode: 'custom', playbackRate: 1 }, { path: sampleImg, type: 'image' }),
            /仅支持视频/
        );

        const ffmpeg = findFfmpegBinary();
        assert.ok(ffmpeg, 'ffmpeg should be available on dev machine');
        const sampleVideo = path.join(tmpDir, 'custom-clip.mp4');
        execFileSync(ffmpeg, [
            '-y', '-f', 'lavfi', '-i', 'color=c=0x7c6cff:s=640x360:d=1',
            '-c:v', 'libx264', '-pix_fmt', 'yuv420p', sampleVideo
        ], { stdio: 'ignore' });

        const applied = await mgr.apply({
            enabled: true,
            mode: 'custom',
            playbackRate: 1
        }, { path: sampleVideo, type: 'video', title: 'Custom Video' });

        assert.equal(applied.applied, true);
        assert.equal(applied.aerialAssetId, unusedSlotId);
        assert.ok(killallTargets.includes('WallpaperAgent'), 'should restart WallpaperAgent');

        // Existing user-downloaded Apple aerial must remain untouched
        assert.equal(fs.readFileSync(path.join(videosDir, `${existingId}.mov`), 'utf-8'), 'apple-original-mov');

        // Allocated slot mov exists and carries native SourceURL & LastETag xattrs
        const slotMov = path.join(videosDir, `${unusedSlotId}.mov`);
        assert.equal(fs.existsSync(slotMov), true);
        assert.ok(fs.statSync(slotMov).size > 1000);
        const stampedUrl = execFileSync('/usr/bin/xattr', ['-p', 'SourceURL', slotMov]).toString().trim();
        assert.equal(stampedUrl, manifestUrl);
        const stampedEtag = execFileSync('/usr/bin/xattr', ['-p', 'LastETag', slotMov]).toString().trim();
        assert.ok(stampedEtag.startsWith('"') && stampedEtag.endsWith('"'));

        // Verify Index.plist is now Type=linked with com.apple.wallpaper.choice.aerials pointing to unusedSlotId
        const parsed = execFileSync('/usr/bin/python3', [
            '-c',
            `
import plistlib
with open(${JSON.stringify(fakeIndexPlist)}, 'rb') as f:
  d = plistlib.load(f)
sd = d['SystemDefault']
ch = sd['Linked']['Content']['Choices'][0]
cfg = plistlib.loads(ch['Configuration'])
print(sd['Type'] + '|' + str('Desktop' in sd) + '|' + ch['Provider'] + '|' + cfg['assetID'])
`
        ]).toString().trim();

        assert.equal(parsed, `linked|False|com.apple.wallpaper.choice.aerials|${unusedSlotId}`);

        // Restore must remove slot mov, restore original thumb & exact Index.plist
        const restored = await mgr.restoreSystemDefault();
        assert.equal(restored.restored, true);
        assert.equal(fs.existsSync(slotMov), false);
        assert.equal(fs.readFileSync(path.join(thumbsDir, `${unusedSlotId}.png`), 'utf-8'), 'original-apple-thumb');
        assert.deepEqual(fs.readFileSync(fakeIndexPlist), originalIndexBytes);
    } finally {
        fs.rmSync(tmpDir, { recursive: true, force: true });
    }
});
