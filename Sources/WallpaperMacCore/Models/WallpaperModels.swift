import Foundation

public enum MediaType: String, Codable, CaseIterable, Sendable {
    case image
    case video
    case html

    public var displayName: String {
        switch self {
        case .image: return "图片"
        case .video: return "视频"
        case .html: return "网页"
        }
    }

    public var systemImage: String {
        switch self {
        case .image: return "photo"
        case .video: return "film"
        case .html: return "globe"
        }
    }
}

public enum FitMode: String, Codable, CaseIterable, Sendable {
    case cover
    case contain
    case fill

    public var displayName: String {
        switch self {
        case .cover: return "铺满"
        case .contain: return "适应"
        case .fill: return "拉伸"
        }
    }
}

public enum LockScreenMode: String, Codable, CaseIterable, Sendable {
    case followPrimary = "follow-primary"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .followPrimary: return "跟随主屏视频"
        case .custom: return "独立指定视频"
        }
    }
}

public struct WallpaperEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var type: MediaType
    public var fit: FitMode
    public var volume: Double
    public var playbackRate: Double
    public var title: String
    public var timestamp: Double
    public var sourceUrl: String?

    public init(
        path: String,
        type: MediaType? = nil,
        fit: FitMode = .cover,
        volume: Double = 0,
        playbackRate: Double = 1,
        title: String? = nil,
        timestamp: Double = Date().timeIntervalSince1970 * 1000,
        sourceUrl: String? = nil
    ) {
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        self.path = cleanPath
        self.type = type ?? MediaUtils.inferMediaType(cleanPath)
        self.fit = fit
        self.volume = MediaUtils.clamp(volume, min: 0, max: 1)
        self.playbackRate = MediaUtils.clamp(playbackRate, min: 0.25, max: 2.0)
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            self.title = t
        } else {
            self.title = MediaUtils.deriveDefaultTitle(cleanPath)
        }
        self.timestamp = timestamp.isFinite ? timestamp : Date().timeIntervalSince1970 * 1000
        if let src = sourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines), MediaUtils.isHttpURL(src) {
            self.sourceUrl = src
        } else {
            self.sourceUrl = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case path, type, fit, volume, playbackRate, title, timestamp, sourceUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPath = try container.decode(String.self, forKey: .path).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: container, debugDescription: "Empty wallpaper path")
        }
        let decodedType = (try? container.decodeIfPresent(MediaType.self, forKey: .type)) ?? nil
        let decodedFit = (try? container.decodeIfPresent(FitMode.self, forKey: .fit)) ?? .cover
        let decodedVolume = (try? container.decodeIfPresent(Double.self, forKey: .volume)) ?? 0
        let decodedRate = (try? container.decodeIfPresent(Double.self, forKey: .playbackRate)) ?? 1
        let decodedTitle = (try? container.decodeIfPresent(String.self, forKey: .title)) ?? nil
        let decodedTimestamp = (try? container.decodeIfPresent(Double.self, forKey: .timestamp)) ?? (Date().timeIntervalSince1970 * 1000)
        let decodedSourceUrl = (try? container.decodeIfPresent(String.self, forKey: .sourceUrl)) ?? nil

        self.init(
            path: rawPath,
            type: decodedType,
            fit: decodedFit,
            volume: decodedVolume,
            playbackRate: decodedRate,
            title: decodedTitle,
            timestamp: decodedTimestamp,
            sourceUrl: decodedSourceUrl
        )
    }

    public var isRemoteURL: Bool {
        MediaUtils.isHttpURL(path)
    }

    public var fileExists: Bool {
        isRemoteURL || FileManager.default.fileExists(atPath: path)
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var paused: Bool
    public var globalMuted: Bool
    public var pauseOnBattery: Bool
    public var pauseOnScreenLock: Bool
    public var pauseOnFullscreen: Bool
    public var launchAtLogin: Bool
    public var hideDockIcon: Bool
    public var interactiveHtml: Bool

    public static let `default` = AppSettings(
        paused: false,
        globalMuted: true,
        pauseOnBattery: true,
        pauseOnScreenLock: true,
        pauseOnFullscreen: true,
        launchAtLogin: false,
        hideDockIcon: false,
        interactiveHtml: false
    )

    public init(
        paused: Bool = false,
        globalMuted: Bool = true,
        pauseOnBattery: Bool = true,
        pauseOnScreenLock: Bool = true,
        pauseOnFullscreen: Bool = true,
        launchAtLogin: Bool = false,
        hideDockIcon: Bool = false,
        interactiveHtml: Bool = false
    ) {
        self.paused = paused
        self.globalMuted = globalMuted
        self.pauseOnBattery = pauseOnBattery
        self.pauseOnScreenLock = pauseOnScreenLock
        self.pauseOnFullscreen = pauseOnFullscreen
        self.launchAtLogin = launchAtLogin
        self.hideDockIcon = hideDockIcon
        self.interactiveHtml = interactiveHtml
    }

    enum CodingKeys: String, CodingKey {
        case paused, globalMuted, pauseOnBattery, pauseOnScreenLock
        case pauseOnFullscreen, launchAtLogin, hideDockIcon, interactiveHtml
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.paused = (try? c.decodeIfPresent(Bool.self, forKey: .paused)) ?? false
        self.globalMuted = (try? c.decodeIfPresent(Bool.self, forKey: .globalMuted)) ?? true
        self.pauseOnBattery = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery)) ?? true
        self.pauseOnScreenLock = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnScreenLock)) ?? true
        self.pauseOnFullscreen = (try? c.decodeIfPresent(Bool.self, forKey: .pauseOnFullscreen)) ?? true
        self.launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        self.hideDockIcon = (try? c.decodeIfPresent(Bool.self, forKey: .hideDockIcon)) ?? false
        self.interactiveHtml = (try? c.decodeIfPresent(Bool.self, forKey: .interactiveHtml)) ?? false
    }
}

public struct LockScreenConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var mode: LockScreenMode
    public var playbackRate: Double
    public var customWallpaper: WallpaperEntry?

    public static let `default` = LockScreenConfig(
        enabled: false,
        mode: .followPrimary,
        playbackRate: 1.0,
        customWallpaper: nil
    )

    public init(
        enabled: Bool = false,
        mode: LockScreenMode = .followPrimary,
        playbackRate: Double = 1.0,
        customWallpaper: WallpaperEntry? = nil
    ) {
        self.enabled = enabled
        self.mode = mode
        self.playbackRate = MediaUtils.clamp(playbackRate, min: 0.25, max: 2.0)
        if let custom = customWallpaper, custom.type == .video {
            self.customWallpaper = custom
        } else {
            self.customWallpaper = nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case enabled, mode, playbackRate, customWallpaper
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        let mode = (try? c.decodeIfPresent(LockScreenMode.self, forKey: .mode)) ?? .followPrimary
        let rate = (try? c.decodeIfPresent(Double.self, forKey: .playbackRate)) ?? 1.0
        let custom = (try? c.decodeIfPresent(WallpaperEntry.self, forKey: .customWallpaper)) ?? nil
        self.init(enabled: enabled, mode: mode, playbackRate: rate, customWallpaper: custom)
    }
}

public struct WallpaperConfig: Codable, Equatable, Sendable {
    public static let currentVersion = 2

    public var version: Int
    public var current: [String: WallpaperEntry]
    public var history: [WallpaperEntry]
    public var settings: AppSettings
    public var lockScreen: LockScreenConfig

    public static let `default` = WallpaperConfig(
        version: currentVersion,
        current: [:],
        history: [],
        settings: .default,
        lockScreen: .default
    )

    public init(
        version: Int = currentVersion,
        current: [String: WallpaperEntry] = [:],
        history: [WallpaperEntry] = [],
        settings: AppSettings = .default,
        lockScreen: LockScreenConfig = .default
    ) {
        self.version = version
        self.current = current
        self.history = history
        self.settings = settings
        self.lockScreen = lockScreen
    }

    enum CodingKeys: String, CodingKey {
        case version, current, history, settings, lockScreen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.currentVersion
        self.current = (try? c.decodeIfPresent([String: WallpaperEntry].self, forKey: .current)) ?? [:]
        self.history = (try? c.decodeIfPresent([WallpaperEntry].self, forKey: .history)) ?? []
        self.settings = (try? c.decodeIfPresent(AppSettings.self, forKey: .settings)) ?? .default
        self.lockScreen = (try? c.decodeIfPresent(LockScreenConfig.self, forKey: .lockScreen)) ?? .default
    }
}

public struct DisplayInfo: Equatable, Identifiable, Sendable {
    public let id: String
    public let numericId: UInt32
    public let label: String
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    public let scaleFactor: Double
    public let isPrimary: Bool

    public init(
        id: String,
        numericId: UInt32,
        label: String,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        scaleFactor: Double,
        isPrimary: Bool
    ) {
        self.id = id
        self.numericId = numericId
        self.label = label
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scaleFactor = scaleFactor
        self.isPrimary = isPrimary
    }

    public var resolutionText: String {
        let pixelW = Int((Double(width) * scaleFactor).rounded())
        let pixelH = Int((Double(height) * scaleFactor).rounded())
        if scaleFactor > 1.01 {
            return "\(width) × \(height) (\(pixelW) × \(pixelH) Retina)"
        }
        return "\(width) × \(height)"
    }
}

public enum SystemPauseReason: String, CaseIterable, Hashable, Sendable {
    case onBattery = "on-battery"
    case screenLocked = "screen-locked"
    case suspended = "suspended"
    case occluded = "occluded"

    public var displayName: String {
        switch self {
        case .onBattery: return "电池供电节能"
        case .screenLocked: return "锁屏暂停"
        case .suspended: return "系统休眠"
        case .occluded: return "全屏遮挡节能"
        }
    }
}

public struct PlaybackState: Equatable, Sendable {
    public let userPaused: Bool
    public let systemPauseReasons: Set<SystemPauseReason>
    public let globalMuted: Bool

    public var effectivelyPaused: Bool {
        userPaused || !systemPauseReasons.isEmpty
    }

    public init(
        userPaused: Bool = false,
        systemPauseReasons: Set<SystemPauseReason> = [],
        globalMuted: Bool = true
    ) {
        self.userPaused = userPaused
        self.systemPauseReasons = systemPauseReasons
        self.globalMuted = globalMuted
    }
}

public struct OnlineWallpaperItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { url }
    public let title: String
    public let type: MediaType
    public let url: String
    public let category: String
    public let thumbnail: String

    public init(title: String, type: MediaType, url: String, category: String, thumbnail: String) {
        self.title = title
        self.type = type
        self.url = url
        self.category = category
        self.thumbnail = thumbnail
    }

    enum CodingKeys: String, CodingKey {
        case title, type, url, category, thumbnail
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "未命名壁纸"
        self.url = try c.decode(String.self, forKey: .url)
        self.type = (try? c.decode(MediaType.self, forKey: .type)) ?? MediaUtils.inferMediaType(url)
        self.category = (try? c.decode(String.self, forKey: .category)) ?? "其他"
        self.thumbnail = (try? c.decode(String.self, forKey: .thumbnail)) ?? url
    }
}

public struct CacheStats: Equatable, Sendable {
    public let cacheDir: URL
    public let totalFiles: Int
    public let totalBytes: Int64
    public let unusedFiles: Int
    public let unusedBytes: Int64

    public init(
        cacheDir: URL,
        totalFiles: Int = 0,
        totalBytes: Int64 = 0,
        unusedFiles: Int = 0,
        unusedBytes: Int64 = 0
    ) {
        self.cacheDir = cacheDir
        self.totalFiles = totalFiles
        self.totalBytes = totalBytes
        self.unusedFiles = unusedFiles
        self.unusedBytes = unusedBytes
    }
}

public struct DownloadProgress: Equatable, Sendable {
    public let downloadId: String
    public let url: String
    public let receivedBytes: Int64
    public let totalBytes: Int64
    public let percent: Int?
    public let cached: Bool

    public init(
        downloadId: String,
        url: String,
        receivedBytes: Int64,
        totalBytes: Int64,
        percent: Int?,
        cached: Bool
    ) {
        self.downloadId = downloadId
        self.url = url
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.percent = percent
        self.cached = cached
    }
}

public struct LockScreenStatus: Equatable, Sendable {
    public let supported: Bool
    public let aerialSlotAssetId: String?
    public let encodingVersion: Int
    public let hasBackup: Bool
    public let indexPlistExists: Bool
    public let ffmpegAvailable: Bool

    public init(
        supported: Bool = false,
        aerialSlotAssetId: String? = nil,
        encodingVersion: Int = 0,
        hasBackup: Bool = false,
        indexPlistExists: Bool = false,
        ffmpegAvailable: Bool = false
    ) {
        self.supported = supported
        self.aerialSlotAssetId = aerialSlotAssetId
        self.encodingVersion = encodingVersion
        self.hasBackup = hasBackup
        self.indexPlistExists = indexPlistExists
        self.ffmpegAvailable = ffmpegAvailable
    }
}
