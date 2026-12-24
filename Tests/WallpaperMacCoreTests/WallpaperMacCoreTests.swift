import Foundation
import XCTest
@testable import WallpaperMacCore

private struct MockProcessRunner: ProcessRunning {
    let handler: @Sendable (String, [String]) -> ProcessRunResult

    func run(executable: String, arguments: [String]) async throws -> ProcessRunResult {
        handler(executable, arguments)
    }
}

final class WallpaperMacCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wallpaper-mac-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - MediaUtils

    func testMediaUtilsValidationAndInference() throws {
        XCTAssertTrue(MediaUtils.isHttpURL("https://example.com/clock"))
        XCTAssertFalse(MediaUtils.isHttpURL("javascript:alert(1)"))
        XCTAssertFalse(MediaUtils.isHttpURL("/Users/test/video.mp4"))

        XCTAssertThrowsError(try MediaUtils.validateRemoteURL("ftp://example.com/a.mp4"))
        XCTAssertEqual(try MediaUtils.validateRemoteURL("https://example.com/a.mp4").absoluteString, "https://example.com/a.mp4")

        XCTAssertEqual(MediaUtils.inferMediaType("/tmp/movie.mp4"), .video)
        XCTAssertEqual(MediaUtils.inferMediaType("/tmp/photo.webp"), .image)
        XCTAssertEqual(MediaUtils.inferMediaType("/tmp/clock.html"), .html)
        XCTAssertEqual(MediaUtils.inferMediaType("https://example.com/live"), .html)
        XCTAssertEqual(MediaUtils.inferMediaType("https://example.com/clip.mov"), .video)

        XCTAssertEqual(MediaUtils.deriveDefaultTitle("/cache/dl_0123456789abcdef_sunset.mp4"), "sunset.mp4")
        XCTAssertEqual(MediaUtils.deriveDefaultTitle("/cache/abcdef0123456789_forest.png"), "forest.png")
        XCTAssertEqual(MediaUtils.formatBytes(0), "0 B")
        XCTAssertEqual(MediaUtils.formatBytes(1536), "1.5 KB")
        XCTAssertEqual(MediaUtils.isDisallowedMediaMime("text/html; charset=utf-8"), "text/html")
        XCTAssertNil(MediaUtils.isDisallowedMediaMime("video/mp4"))
    }

    // MARK: - ConfigStore (including v1.1.0 compatibility)

    func testConfigStoreLoadsV1JSONSeamlessly() throws {
        let configURL = tempDir.appendingPathComponent("wallpaper-config.json")
        let v1JSON = """
        {
          "version": 2,
          "current": {
            "1": {
              "path": "/tmp/demo.mp4",
              "type": "video",
              "fit": "cover",
              "volume": 0.4,
              "playbackRate": 1.25,
              "title": "影之刃零",
              "timestamp": 1700000000000
            }
          },
          "history": [
            {
              "path": "/tmp/demo.mp4",
              "type": "video",
              "fit": "cover",
              "volume": 0.4,
              "playbackRate": 1.25,
              "title": "影之刃零",
              "timestamp": 1700000000000
            }
          ],
          "settings": {
            "paused": false,
            "globalMuted": true,
            "pauseOnBattery": true,
            "pauseOnScreenLock": true,
            "launchAtLogin": false,
            "hideDockIcon": true,
            "interactiveHtml": false
          },
          "lockScreen": {
            "enabled": true,
            "mode": "custom",
            "playbackRate": 1,
            "customWallpaper": {
              "path": "/tmp/demo.mp4",
              "type": "video",
              "fit": "cover",
              "volume": 0,
              "playbackRate": 1,
              "title": "影之刃零",
              "timestamp": 1700000000000
            }
          }
        }
        """
        try v1JSON.write(to: configURL, atomically: true, encoding: .utf8)

        let store = ConfigStore(configURL: configURL)
        XCTAssertEqual(store.getDisplayWallpaper("1")?.title, "影之刃零")
        XCTAssertEqual(store.getDisplayWallpaper("1")?.playbackRate, 1.25)
        XCTAssertTrue(store.getSettings().hideDockIcon)
        XCTAssertTrue(store.getSettings().pauseOnFullscreen) // Defaulted cleanly when missing from v1 JSON
        XCTAssertTrue(store.getLockScreen().enabled)
        XCTAssertEqual(store.getLockScreen().mode, .custom)
        XCTAssertEqual(store.getLockScreen().customWallpaper?.path, "/tmp/demo.mp4")
    }

    func testConfigStoreMutationsAndLockScreenVideoOnly() throws {
        let configURL = tempDir.appendingPathComponent("wallpaper-config.json")
        let store = ConfigStore(configURL: configURL)

        let entry = WallpaperEntry(path: "/tmp/a.mp4", type: .video, title: "A")
        try store.setDisplayWallpaper(displayId: "1", entry: entry)
        XCTAssertEqual(store.getHistory().count, 1)

        try store.updateDisplayOptions(displayId: "1", fit: .contain, volume: 0.7, playbackRate: 1.5)
        XCTAssertEqual(store.getDisplayWallpaper("1")?.fit, .contain)
        XCTAssertEqual(store.getHistory().first?.playbackRate, 1.5)

        // Lock screen must reject non-video entries
        let imageEntry = WallpaperEntry(path: "/tmp/pic.png", type: .image, title: "Pic")
        XCTAssertThrowsError(try store.setLockScreenCustomWallpaper(imageEntry))

        try store.setLockScreenCustomWallpaper(entry)
        XCTAssertEqual(store.getLockScreen().mode, .custom)
        XCTAssertTrue(store.isPathInUse("/tmp/a.mp4"))

        // Reload from disk verifies persistence
        let reloaded = ConfigStore(configURL: configURL)
        XCTAssertEqual(reloaded.getDisplayWallpaper("1")?.fit, .contain)
        XCTAssertEqual(reloaded.getLockScreen().customWallpaper?.path, "/tmp/a.mp4")
    }

    // MARK: - CacheManager

    func testCacheManagerDedupStatsAndCleanup() async throws {
        let cacheDir = tempDir.appendingPathComponent("wallpaper_cache", isDirectory: true)
        let manager = CacheManager(cacheDir: cacheDir)

        let src1 = tempDir.appendingPathComponent("hero.jpg")
        let src2 = tempDir.appendingPathComponent("hero_copy.jpg")
        try Data("same-image-bytes".utf8).write(to: src1)
        try Data("same-image-bytes".utf8).write(to: src2)

        let cached1 = try await manager.cacheLocalResource(sourcePath: src1.path, type: .image)
        let cached1Again = try await manager.cacheLocalResource(sourcePath: src1.path, type: .image)
        XCTAssertEqual(cached1, cached1Again)
        XCTAssertTrue(manager.isInsideCache(cached1))

        // Add an unreferenced cached file and verify stats + cleanup protect referenced one
        let orphan = cacheDir.appendingPathComponent("orphan.jpg")
        try Data("orphan-data".utf8).write(to: orphan)

        let refs: Set<String> = [URL(fileURLWithPath: cached1).standardizedFileURL.path]
        let stats = manager.getCacheStats(referencedPaths: refs)
        XCTAssertEqual(stats.totalFiles, 2)
        XCTAssertEqual(stats.unusedFiles, 1)

        let cleaned = manager.cleanupUnusedCache(referencedPaths: refs)
        XCTAssertEqual(cleaned.removedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cached1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    // MARK: - LockScreenManager

    func testLockScreenManagerPlistAndRestore() async throws {
        let fakeHome = tempDir.appendingPathComponent("home", isDirectory: true)
        let userData = tempDir.appendingPathComponent("userdata", isDirectory: true)
        let appleRoot = fakeHome
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper", isDirectory: true)
        let storeDir = appleRoot.appendingPathComponent("Store", isDirectory: true)
        let manifestDir = appleRoot.appendingPathComponent("aerials/manifest", isDirectory: true)
        let videosDir = appleRoot.appendingPathComponent("aerials/videos", isDirectory: true)
        let thumbsDir = appleRoot.appendingPathComponent("aerials/thumbnails", isDirectory: true)

        for dir in [storeDir, manifestDir, videosDir, thumbsDir, userData] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Write fake entries.json
        let manifestJSON = """
        {
          "assets": [
            {
              "id": "AAA-111",
              "url-4K-SDR-240FPS": "https://example.com/aerial.mov"
            }
          ]
        }
        """
        try manifestJSON.write(to: manifestDir.appendingPathComponent("entries.json"), atomically: true, encoding: .utf8)

        // Write initial Index.plist
        let indexURL = storeDir.appendingPathComponent("Index.plist")
        let initialPlist: [String: Any] = [
            "SystemDefault": ["Type": "individual"],
            "AllSpacesAndDisplays": ["Type": "individual"],
            "Displays": ["1": ["Type": "individual"]]
        ]
        let initialData = try PropertyListSerialization.data(fromPropertyList: initialPlist, format: .binary, options: 0)
        try initialData.write(to: indexURL)

        // Fake source video
        let fakeVideo = tempDir.appendingPathComponent("sample.mp4")
        try Data("fake-mp4-bytes".utf8).write(to: fakeVideo)

        // Mock process runner writes output .mov file when ffmpeg/avconvert runs
        let runner = MockProcessRunner { exec, args in
            if exec.contains("ffmpeg"), let outPath = args.last {
                try? Data("encoded-hevc-mov".utf8).write(to: URL(fileURLWithPath: outPath))
                return ProcessRunResult(exitCode: 0)
            }
            if exec.contains("avconvert"), let idx = args.firstIndex(of: "--output"), idx + 1 < args.count {
                try? Data("encoded-hevc-mov".utf8).write(to: URL(fileURLWithPath: args[idx + 1]))
                return ProcessRunResult(exitCode: 0)
            }
            return ProcessRunResult(exitCode: 0)
        }

        let manager = LockScreenManager(
            homeDir: fakeHome,
            userDataDir: userData,
            processRunner: runner,
            ffmpegFinder: { "/usr/bin/fake-ffmpeg" }
        )

        XCTAssertTrue(manager.isNativeAerialSupported())

        // Video-only guard
        let imgEntry = WallpaperEntry(path: fakeVideo.path, type: .image, title: "NotVideo")
        do {
            _ = try await manager.apply(lockConfig: LockScreenConfig(enabled: true), resolvedEntry: imgEntry)
            XCTFail("Expected videoOnly error")
        } catch let err as LockScreenError {
            if case .videoOnly = err {} else { XCTFail("Wrong error: \(err)") }
        }

        // Apply valid video
        let videoEntry = WallpaperEntry(path: fakeVideo.path, type: .video, title: "影之刃零")
        let res = try await manager.apply(lockConfig: LockScreenConfig(enabled: true, mode: .custom, playbackRate: 1.0), resolvedEntry: videoEntry)
        XCTAssertTrue(res.applied)
        XCTAssertEqual(res.aerialAssetId, "AAA-111")
        XCTAssertTrue(FileManager.default.fileExists(atPath: videosDir.appendingPathComponent("AAA-111.mov").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: manager.backupPlistURL.path))

        // Inspect written binary Index.plist
        let updatedRaw = try Data(contentsOf: indexURL)
        let parsed = try PropertyListSerialization.propertyList(from: updatedRaw, format: nil) as? [String: Any]
        let allSpaces = parsed?["AllSpacesAndDisplays"] as? [String: Any]
        XCTAssertEqual(allSpaces?["Type"] as? String, "linked")
        let linked = allSpaces?["Linked"] as? [String: Any]
        let content = linked?["Content"] as? [String: Any]
        let choices = content?["Choices"] as? [[String: Any]]
        XCTAssertEqual(choices?.first?["Provider"] as? String, "com.apple.wallpaper.choice.aerials")

        // Restore default should restore original Index.plist & remove custom slot video
        let restored = await manager.restoreSystemDefault()
        XCTAssertTrue(restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: videosDir.appendingPathComponent("AAA-111.mov").path))
        let restoredRaw = try Data(contentsOf: indexURL)
        let restoredParsed = try PropertyListSerialization.propertyList(from: restoredRaw, format: nil) as? [String: Any]
        XCTAssertEqual((restoredParsed?["AllSpacesAndDisplays"] as? [String: Any])?["Type"] as? String, "individual")
    }

    // MARK: - OnlineGalleryService

    func testOnlineGalleryLoadsAndFiltersBundledData() {
        let service = OnlineGalleryService()
        XCTAssertGreaterThan(service.items.count, 1000)

        let videos = service.filter(mediaType: .video)
        XCTAssertGreaterThanOrEqual(videos.count, 3)

        let pbz = service.filter(searchQuery: "影之刃零")
        XCTAssertEqual(pbz.count, 2)
        XCTAssertTrue(pbz.allSatisfy { $0.type == .video })

        let cats = service.categories()
        XCTAssertEqual(cats.first?.key, OnlineGalleryService.allCategoryKey)
        XCTAssertTrue(cats.contains(where: { $0.key == "Phantom Blade Zero" && $0.displayName == "影之刃零" }))
    }
}
