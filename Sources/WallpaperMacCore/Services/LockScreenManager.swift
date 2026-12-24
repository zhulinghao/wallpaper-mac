import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ProcessRunResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol ProcessRunning: Sendable {
    func run(executable: String, arguments: [String]) async throws -> ProcessRunResult
}

public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(executable: String, arguments: [String]) async throws -> ProcessRunResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    continuation.resume(returning: ProcessRunResult(
                        exitCode: proc.terminationStatus,
                        stdout: String(data: outData, encoding: .utf8) ?? "",
                        stderr: String(data: errData, encoding: .utf8) ?? ""
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

public enum LockScreenError: LocalizedError {
    case unsupportedOS
    case missingVideo
    case videoOnly
    case sourceNotFound(String)
    case manifestMissing
    case manifestEmpty
    case encodingFailed(String)
    case plistFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "当前 macOS 版本不支持用户态原生动态锁屏通道"
        case .missingVideo:
            return "请先为主屏或动态锁屏选择一个视频文件"
        case .videoOnly:
            return "动态锁屏仅支持视频壁纸，请选择 MP4 / MOV / M4V / WebM / MKV 视频"
        case .sourceNotFound(let p):
            return "找不到锁屏视频文件：\(p)"
        case .manifestMissing:
            return "当前系统未找到 macOS 原生 Aerial 清单 entries.json"
        case .manifestEmpty:
            return "系统 Aerial 清单为空，无法分配锁屏槽位"
        case .encodingFailed(let msg):
            return "无法将视频转换为 macOS 原生锁屏格式 (.mov)：\(msg)"
        case .plistFailed(let msg):
            return "更新系统锁屏配置 Index.plist 失败：\(msg)"
        }
    }
}

public struct AerialSlotMeta: Codable, Equatable, Sendable {
    public var assetId: String
    public var sourceUrl: String?
    public var allocatedAt: Double?
    public var originalThumbBackupPath: String?
    public var originalVideoBackupPath: String?
    public var encodingVersion: Int?
    public var lastAppliedAt: Double?

    public init(
        assetId: String,
        sourceUrl: String? = nil,
        allocatedAt: Double? = nil,
        originalThumbBackupPath: String? = nil,
        originalVideoBackupPath: String? = nil,
        encodingVersion: Int? = 0,
        lastAppliedAt: Double? = nil
    ) {
        self.assetId = assetId
        self.sourceUrl = sourceUrl
        self.allocatedAt = allocatedAt
        self.originalThumbBackupPath = originalThumbBackupPath
        self.originalVideoBackupPath = originalVideoBackupPath
        self.encodingVersion = encodingVersion
        self.lastAppliedAt = lastAppliedAt
    }
}

public struct LockScreenApplyResult: Equatable, Sendable {
    public let applied: Bool
    public let aerialAssetId: String?
    public let activeTitle: String?
}

public final class LockScreenManager {
    public static let encodingVersion = 3

    public let homeDir: URL
    public let userDataDir: URL
    public let indexPlistURL: URL
    public let aerialsRootURL: URL
    public let aerialsManifestURL: URL
    public let aerialsVideosURL: URL
    public let aerialsThumbsURL: URL
    public let backupPlistURL: URL
    public let aerialSlotMetaURL: URL
    public let posterDirURL: URL
    public let aerialCacheDirURL: URL

    private let processRunner: ProcessRunning
    private let ffmpegFinder: () -> String?
    private let inFlightLock = NSLock()
    private var inFlightEncodes: [String: Task<(movURL: URL, cacheKey: String), Error>] = [:]

    public init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        userDataDir: URL = MediaUtils.userDataDirectory(),
        processRunner: ProcessRunning = SystemProcessRunner(),
        ffmpegFinder: @escaping () -> String? = MediaUtils.findFFmpegBinary
    ) {
        self.homeDir = homeDir
        self.userDataDir = userDataDir
        self.processRunner = processRunner
        self.ffmpegFinder = ffmpegFinder

        let appleRoot = homeDir
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("com.apple.wallpaper", isDirectory: true)
        self.indexPlistURL = appleRoot
            .appendingPathComponent("Store", isDirectory: true)
            .appendingPathComponent("Index.plist")
        self.aerialsRootURL = appleRoot.appendingPathComponent("aerials", isDirectory: true)
        self.aerialsManifestURL = aerialsRootURL
            .appendingPathComponent("manifest", isDirectory: true)
            .appendingPathComponent("entries.json")
        self.aerialsVideosURL = aerialsRootURL.appendingPathComponent("videos", isDirectory: true)
        self.aerialsThumbsURL = aerialsRootURL.appendingPathComponent("thumbnails", isDirectory: true)

        self.backupPlistURL = userDataDir.appendingPathComponent("system-index-plist.backup")
        self.aerialSlotMetaURL = userDataDir.appendingPathComponent("aerial-slot.json")
        self.posterDirURL = userDataDir.appendingPathComponent("lockscreen_assets", isDirectory: true)
        self.aerialCacheDirURL = userDataDir.appendingPathComponent("lockscreen_aerial_cache", isDirectory: true)
    }

    public func isNativeAerialSupported() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: aerialsManifestURL.path),
              fm.fileExists(atPath: aerialsVideosURL.path) else {
            return false
        }
        return fm.isWritableFile(atPath: aerialsVideosURL.path)
    }

    public func getAllocatedAerialSlotMeta() -> AerialSlotMeta? {
        guard FileManager.default.fileExists(atPath: aerialSlotMetaURL.path),
              let data = try? Data(contentsOf: aerialSlotMetaURL),
              let meta = try? JSONDecoder().decode(AerialSlotMeta.self, from: data),
              !meta.assetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return meta
    }

    public func getStatus() -> LockScreenStatus {
        let slot = getAllocatedAerialSlotMeta()
        return LockScreenStatus(
            supported: isNativeAerialSupported(),
            aerialSlotAssetId: slot?.assetId,
            encodingVersion: slot?.encodingVersion ?? 0,
            hasBackup: FileManager.default.fileExists(atPath: backupPlistURL.path),
            indexPlistExists: FileManager.default.fileExists(atPath: indexPlistURL.path),
            ffmpegAvailable: ffmpegFinder() != nil
        )
    }

    @discardableResult
    public func ensureBackupExists() -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: backupPlistURL.path),
              fm.fileExists(atPath: indexPlistURL.path) else {
            return false
        }
        try? fm.createDirectory(at: backupPlistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fm.copyItem(at: indexPlistURL, to: backupPlistURL)
            return true
        } catch {
            return false
        }
    }

    private func writeJSONAtomic<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try enc.encode(value)
        let tmp = url.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier).\(Int(Date().timeIntervalSince1970 * 1000))")
        try data.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
    }

    private func clearImmutableFlag(at url: URL) async {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        _ = try? await processRunner.run(executable: "/usr/bin/chflags", arguments: ["nouchg", url.path])
    }

    private func stampNativeAerialXattrs(at url: URL, sourceURL: String?, contentTag: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        if let sourceURL, !sourceURL.isEmpty {
            let bytes = Array(sourceURL.utf8)
            _ = bytes.withUnsafeBytes { rawBuf in
                setxattr(url.path, "SourceURL", rawBuf.baseAddress, rawBuf.count, 0, 0)
            }
        }
        if !contentTag.isEmpty {
            let quoted = "\"\(contentTag)\""
            let bytes = Array(quoted.utf8)
            _ = bytes.withUnsafeBytes { rawBuf in
                setxattr(url.path, "LastETag", rawBuf.baseAddress, rawBuf.count, 0, 0)
            }
        }
    }

    private func lookupManifestSourceURL(assetId: String) -> String {
        guard let data = try? Data(contentsOf: aerialsManifestURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]] else {
            return ""
        }
        guard let found = assets.first(where: { ($0["id"] as? String) == assetId }) else {
            return ""
        }
        return (found["url-4K-SDR-240FPS"] as? String)
            ?? (found["url-4K-SDR-120FPS"] as? String)
            ?? ""
    }

    public func getOrAllocateAerialSlot() throws -> AerialSlotMeta {
        if var existing = getAllocatedAerialSlotMeta() {
            if (existing.sourceUrl ?? "").isEmpty {
                existing.sourceUrl = lookupManifestSourceURL(assetId: existing.assetId)
                try writeJSONAtomic(existing, to: aerialSlotMetaURL)
            }
            return existing
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: aerialsManifestURL.path) else {
            throw LockScreenError.manifestMissing
        }

        let data = try Data(contentsOf: aerialsManifestURL)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = json["assets"] as? [[String: Any]],
              !assets.isEmpty else {
            throw LockScreenError.manifestEmpty
        }

        // Prefer an official asset ID whose .mov has not yet been downloaded
        var chosen = assets.first { item in
            guard let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return !fm.fileExists(atPath: aerialsVideosURL.appendingPathComponent("\(id).mov").path)
        }

        var originalVideoBackupPath: String?
        if chosen == nil {
            chosen = assets.first { item in
                guard let id = item["id"] as? String else { return false }
                return !id.trimmingCharacters(in: .whitespaces).isEmpty
            }
            if let id = chosen?["id"] as? String {
                let existingVideo = aerialsVideosURL.appendingPathComponent("\(id).mov")
                if fm.fileExists(atPath: existingVideo.path) {
                    let backupURL = userDataDir.appendingPathComponent("aerial-orig-\(id).mov")
                    if !fm.fileExists(atPath: backupURL.path) {
                        try fm.createDirectory(at: userDataDir, withIntermediateDirectories: true)
                        try fm.copyItem(at: existingVideo, to: backupURL)
                    }
                    originalVideoBackupPath = backupURL.path
                }
            }
        }

        guard let selected = chosen, let assetId = selected["id"] as? String else {
            throw LockScreenError.manifestEmpty
        }

        let sourceUrl = (selected["url-4K-SDR-240FPS"] as? String)
            ?? (selected["url-4K-SDR-120FPS"] as? String)
            ?? ""

        var originalThumbBackupPath: String?
        let origThumb = aerialsThumbsURL.appendingPathComponent("\(assetId).png")
        if fm.fileExists(atPath: origThumb.path) {
            let backupThumb = userDataDir.appendingPathComponent("aerial-thumb-\(assetId).backup.png")
            if !fm.fileExists(atPath: backupThumb.path) {
                try fm.createDirectory(at: userDataDir, withIntermediateDirectories: true)
                try fm.copyItem(at: origThumb, to: backupThumb)
            }
            originalThumbBackupPath = backupThumb.path
        }

        let meta = AerialSlotMeta(
            assetId: assetId,
            sourceUrl: sourceUrl,
            allocatedAt: Date().timeIntervalSince1970 * 1000,
            originalThumbBackupPath: originalThumbBackupPath,
            originalVideoBackupPath: originalVideoBackupPath,
            encodingVersion: 0
        )
        try writeJSONAtomic(meta, to: aerialSlotMetaURL)
        return meta
    }

    private func encodeVideoForNativeAerial(sourcePath: String, playbackRate: Double) async throws -> (movURL: URL, cacheKey: String) {
        try FileManager.default.createDirectory(at: aerialCacheDirURL, withIntermediateDirectories: true)
        let sourceURL = URL(fileURLWithPath: sourcePath)
        let fileHash = try CacheManager.computeFileHash(at: sourceURL)
        let rate = MediaUtils.clamp(playbackRate, min: 0.25, max: 2.0)

        // Keep exact cache key format from v1.1.0 to reuse existing encoded .mov cache
        let keyInput = "\(fileHash)|rate=\(String(format: "%.2f", rate))|aerial-cgop-x265-v2"
        let digest = SHA256.hash(data: Data(keyInput.utf8))
        let cacheKey = String(digest.map { String(format: "%02x", $0) }.joined().prefix(20))
        let cachedMov = aerialCacheDirURL.appendingPathComponent("\(cacheKey).mov")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: cachedMov.path),
           let size = attrs[.size] as? Int64, size > 0 {
            return (cachedMov, cacheKey)
        }

        if let existingTask = getInFlightEncode(for: cacheKey) {
            return try await existingTask.value
        }

        let encodeTask = Task<(movURL: URL, cacheKey: String), Error> { [processRunner, ffmpegFinder] in
            let tmpMov = self.aerialCacheDirURL.appendingPathComponent(
                "\(cacheKey).\(ProcessInfo.processInfo.processIdentifier).\(Int(Date().timeIntervalSince1970 * 1000)).part.mov"
            )
            defer { try? FileManager.default.removeItem(at: tmpMov) }

            if let ffmpeg = ffmpegFinder() {
                var vfParts: [String] = []
                if abs(rate - 1.0) > 0.01 {
                    vfParts.append("setpts=\(String(format: "%.4f", 1.0 / rate))*PTS")
                }
                vfParts.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
                let vf = vfParts.joined(separator: ",")

                let attempts: [[String]] = [
                    // 1. Strict Closed-GOP HEVC via libx265 (clean single track, no tmcd)
                    [
                        "-y", "-i", sourcePath,
                        "-map", "0:v:0",
                        "-dn", "-sn", "-an",
                        "-vf", vf,
                        "-c:v", "libx265",
                        "-preset", "ultrafast",
                        "-crf", "22",
                        "-tag:v", "hvc1",
                        "-pix_fmt", "yuv420p",
                        "-g", "60",
                        "-keyint_min", "60",
                        "-flags", "+cgop",
                        "-x265-params", "open-gop=0:keyint=60:min-keyint=60:scenecut=0:bframes=0:repeat-headers=1:log-level=error",
                        "-write_tmcd", "0",
                        "-movflags", "+faststart",
                        tmpMov.path
                    ],
                    // 2. Fallback: Apple Silicon hardware HEVC
                    [
                        "-y", "-i", sourcePath,
                        "-map", "0:v:0",
                        "-dn", "-sn", "-an",
                        "-vf", vf,
                        "-c:v", "hevc_videotoolbox",
                        "-tag:v", "hvc1",
                        "-pix_fmt", "yuv420p",
                        "-b:v", "12M",
                        "-g", "60",
                        "-bf", "0",
                        "-allow_sw", "1",
                        "-write_tmcd", "0",
                        "-movflags", "+faststart",
                        tmpMov.path
                    ]
                ]

                for args in attempts {
                    if let res = try? await processRunner.run(executable: ffmpeg, arguments: args),
                       res.exitCode == 0,
                       let attrs = try? FileManager.default.attributesOfItem(atPath: tmpMov.path),
                       let size = attrs[.size] as? Int64, size > 0 {
                        if FileManager.default.fileExists(atPath: cachedMov.path) {
                            _ = try FileManager.default.replaceItemAt(cachedMov, withItemAt: tmpMov)
                        } else {
                            try FileManager.default.moveItem(at: tmpMov, to: cachedMov)
                        }
                        return (cachedMov, cacheKey)
                    }
                    try? FileManager.default.removeItem(at: tmpMov)
                }
            }

            // Built-in macOS fallback: /usr/bin/avconvert
            let res = try await processRunner.run(
                executable: "/usr/bin/avconvert",
                arguments: [
                    "--source", sourcePath,
                    "--output", tmpMov.path,
                    "--preset", "PresetHEVC1920x1080",
                    "--replace"
                ]
            )
            if res.exitCode == 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: tmpMov.path),
               let size = attrs[.size] as? Int64, size > 0 {
                if FileManager.default.fileExists(atPath: cachedMov.path) {
                    _ = try FileManager.default.replaceItemAt(cachedMov, withItemAt: tmpMov)
                } else {
                    try FileManager.default.moveItem(at: tmpMov, to: cachedMov)
                }
                return (cachedMov, cacheKey)
            }

            throw LockScreenError.encodingFailed(res.stderr.isEmpty ? "视频转码输出为空" : String(res.stderr.prefix(200)))
        }

        setInFlightEncode(encodeTask, for: cacheKey)

        defer {
            removeInFlightEncode(for: cacheKey)
        }

        return try await encodeTask.value
    }

    private func getInFlightEncode(for key: String) -> Task<(movURL: URL, cacheKey: String), Error>? {
        inFlightLock.withLock { inFlightEncodes[key] }
    }

    private func setInFlightEncode(_ task: Task<(movURL: URL, cacheKey: String), Error>, for key: String) {
        inFlightLock.withLock { inFlightEncodes[key] = task }
    }

    private func removeInFlightEncode(for key: String) {
        inFlightLock.withLock { _ = inFlightEncodes.removeValue(forKey: key) }
    }

    public static func extractVideoPosterPNG(videoURL: URL, outputURL: URL) -> Bool {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let candidateTimes = [
            CMTime(seconds: 0.5, preferredTimescale: 600),
            CMTime(seconds: 0.0, preferredTimescale: 600)
        ]

        var cgImage: CGImage?
        for time in candidateTimes {
            if let img = try? generator.copyCGImage(at: time, actualTime: nil) {
                cgImage = img
                break
            }
        }
        guard let image = cgImage else { return false }

        do {
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmpURL = outputURL.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier)")
            guard let dest = CGImageDestinationCreateWithURL(tmpURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else {
                try? FileManager.default.removeItem(at: tmpURL)
                return false
            }
            if FileManager.default.fileExists(atPath: outputURL.path) {
                _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: tmpURL)
            } else {
                try FileManager.default.moveItem(at: tmpURL, to: outputURL)
            }
            return true
        } catch {
            return false
        }
    }

    private static func makeAerialChoice(assetId: String) throws -> [String: Any] {
        let configData = try PropertyListSerialization.data(
            fromPropertyList: ["assetID": assetId],
            format: .binary,
            options: 0
        )
        return [
            "Configuration": configData,
            "Files": [] as [Any],
            "Provider": "com.apple.wallpaper.choice.aerials"
        ]
    }

    private static func applyLinkedAerial(_ node: inout [String: Any], aerialChoice: [String: Any], now: Date) {
        node["Type"] = "linked"
        node.removeValue(forKey: "Desktop")
        node.removeValue(forKey: "Idle")
        node["Linked"] = [
            "Content": [
                "Choices": [aerialChoice],
                "EncodedOptionValues": "$null",
                "Shuffle": "$null"
            ],
            "LastSet": now,
            "LastUse": now
        ] as [String: Any]
    }

    public static func applyAerialToIndexPlist(indexURL: URL, aerialAssetId: String) throws {
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            throw LockScreenError.plistFailed("Index.plist 不存在：\(indexURL.path)")
        }
        let rawData = try Data(contentsOf: indexURL)
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard var root = try PropertyListSerialization.propertyList(
            from: rawData,
            options: [.mutableContainersAndLeaves],
            format: &format
        ) as? [String: Any] else {
            throw LockScreenError.plistFailed("Index.plist 根节点不是字典")
        }

        let aerialChoice = try makeAerialChoice(assetId: aerialAssetId)
        let now = Date()

        if var sysDefault = root["SystemDefault"] as? [String: Any] {
            applyLinkedAerial(&sysDefault, aerialChoice: aerialChoice, now: now)
            root["SystemDefault"] = sysDefault
        }
        if var allSpaces = root["AllSpacesAndDisplays"] as? [String: Any] {
            applyLinkedAerial(&allSpaces, aerialChoice: aerialChoice, now: now)
            root["AllSpacesAndDisplays"] = allSpaces
        }
        if var displays = root["Displays"] as? [String: Any] {
            for (key, val) in displays {
                if var node = val as? [String: Any] {
                    applyLinkedAerial(&node, aerialChoice: aerialChoice, now: now)
                    displays[key] = node
                }
            }
            root["Displays"] = displays
        }
        if var spaces = root["Spaces"] as? [String: Any] {
            for (spaceKey, spaceVal) in spaces {
                if var spaceNode = spaceVal as? [String: Any] {
                    if var defNode = spaceNode["Default"] as? [String: Any] {
                        applyLinkedAerial(&defNode, aerialChoice: aerialChoice, now: now)
                        spaceNode["Default"] = defNode
                    }
                    if var spaceDisplays = spaceNode["Displays"] as? [String: Any] {
                        for (dispKey, dispVal) in spaceDisplays {
                            if var dispNode = dispVal as? [String: Any] {
                                applyLinkedAerial(&dispNode, aerialChoice: aerialChoice, now: now)
                                spaceDisplays[dispKey] = dispNode
                            }
                        }
                        spaceNode["Displays"] = spaceDisplays
                    }
                    spaces[spaceKey] = spaceNode
                }
            }
            root["Spaces"] = spaces
        }

        let outData = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        let tmpURL = indexURL.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try outData.write(to: tmpURL, options: .atomic)
        _ = try FileManager.default.replaceItemAt(indexURL, withItemAt: tmpURL)
    }

    @discardableResult
    public func restartWallpaperAgent() async -> Bool {
        // Always restart WallpaperAgent (never WallpaperAerialsExtension alone)
        // so launchd respawns both WallpaperAgent and WallpaperAerialsExtension cleanly.
        let res = try? await processRunner.run(executable: "/usr/bin/killall", arguments: ["WallpaperAgent"])
        return res?.exitCode == 0
    }

    public func apply(lockConfig: LockScreenConfig, resolvedEntry: WallpaperEntry?) async throws -> LockScreenApplyResult {
        guard isNativeAerialSupported() else {
            throw LockScreenError.unsupportedOS
        }
        guard lockConfig.enabled else {
            return LockScreenApplyResult(applied: false, aerialAssetId: nil, activeTitle: nil)
        }
        guard let entry = resolvedEntry, !entry.path.isEmpty else {
            throw LockScreenError.missingVideo
        }
        guard entry.type == .video else {
            throw LockScreenError.videoOnly
        }
        guard FileManager.default.fileExists(atPath: entry.path) else {
            throw LockScreenError.sourceNotFound(entry.path)
        }

        ensureBackupExists()

        let encoded = try await encodeVideoForNativeAerial(
            sourcePath: entry.path,
            playbackRate: lockConfig.playbackRate
        )

        var slot = try getOrAllocateAerialSlot()
        let destVideoURL = aerialsVideosURL.appendingPathComponent("\(slot.assetId).mov")

        await clearImmutableFlag(at: destVideoURL)
        let tmpDest = destVideoURL.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: tmpDest)
        try FileManager.default.copyItem(at: encoded.movURL, to: tmpDest)
        if FileManager.default.fileExists(atPath: destVideoURL.path) {
            _ = try FileManager.default.replaceItemAt(destVideoURL, withItemAt: tmpDest)
        } else {
            try FileManager.default.moveItem(at: tmpDest, to: destVideoURL)
        }
        stampNativeAerialXattrs(at: destVideoURL, sourceURL: slot.sourceUrl, contentTag: encoded.cacheKey)

        // Update preview thumbnail in macOS System Settings
        let thumbURL = posterDirURL.appendingPathComponent("lockscreen-thumb.png")
        if Self.extractVideoPosterPNG(videoURL: encoded.movURL, outputURL: thumbURL),
           FileManager.default.fileExists(atPath: aerialsThumbsURL.path) {
            let destThumb = aerialsThumbsURL.appendingPathComponent("\(slot.assetId).png")
            await clearImmutableFlag(at: destThumb)
            try? FileManager.default.removeItem(at: destThumb)
            try? FileManager.default.copyItem(at: thumbURL, to: destThumb)
        }

        // Write native Type=linked Aerial configuration into Index.plist directly in-process
        if FileManager.default.fileExists(atPath: indexPlistURL.path) {
            try Self.applyAerialToIndexPlist(indexURL: indexPlistURL, aerialAssetId: slot.assetId)
        }

        slot.encodingVersion = Self.encodingVersion
        slot.lastAppliedAt = Date().timeIntervalSince1970 * 1000
        try writeJSONAtomic(slot, to: aerialSlotMetaURL)

        _ = await restartWallpaperAgent()

        return LockScreenApplyResult(
            applied: true,
            aerialAssetId: slot.assetId,
            activeTitle: entry.title
        )
    }

    @discardableResult
    public func cleanupNativeAerialSlot() async -> Bool {
        guard let slot = getAllocatedAerialSlotMeta() else { return false }
        let fm = FileManager.default

        let destVideoURL = aerialsVideosURL.appendingPathComponent("\(slot.assetId).mov")
        await clearImmutableFlag(at: destVideoURL)
        if let origBackup = slot.originalVideoBackupPath, fm.fileExists(atPath: origBackup) {
            try? fm.removeItem(at: destVideoURL)
            try? fm.copyItem(at: URL(fileURLWithPath: origBackup), to: destVideoURL)
            try? fm.removeItem(atPath: origBackup)
        } else if fm.fileExists(atPath: destVideoURL.path) {
            try? fm.removeItem(at: destVideoURL)
        }

        if let origThumb = slot.originalThumbBackupPath, fm.fileExists(atPath: origThumb) {
            let destThumb = aerialsThumbsURL.appendingPathComponent("\(slot.assetId).png")
            await clearImmutableFlag(at: destThumb)
            try? fm.removeItem(at: destThumb)
            try? fm.copyItem(at: URL(fileURLWithPath: origThumb), to: destThumb)
            try? fm.removeItem(atPath: origThumb)
        }

        try? fm.removeItem(at: aerialSlotMetaURL)
        return true
    }

    @discardableResult
    public func restoreSystemDefault() async -> Bool {
        _ = await cleanupNativeAerialSlot()

        let fm = FileManager.default
        guard fm.fileExists(atPath: backupPlistURL.path) else {
            _ = await restartWallpaperAgent()
            return false
        }

        let tmpURL = indexPlistURL.appendingPathExtension("restore.\(ProcessInfo.processInfo.processIdentifier)")
        try? fm.removeItem(at: tmpURL)
        do {
            try fm.copyItem(at: backupPlistURL, to: tmpURL)
            if fm.fileExists(atPath: indexPlistURL.path) {
                _ = try fm.replaceItemAt(indexPlistURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: indexPlistURL)
            }
            _ = await restartWallpaperAgent()
            return true
        } catch {
            try? fm.removeItem(at: tmpURL)
            return false
        }
    }

    public func previewNativeLockScreen() async throws {
        let res = try await processRunner.run(executable: "/usr/bin/open", arguments: ["-a", "ScreenSaverEngine"])
        if res.exitCode != 0 {
            throw LockScreenError.plistFailed("无法启动系统锁屏预览：\(res.stderr)")
        }
    }
}
