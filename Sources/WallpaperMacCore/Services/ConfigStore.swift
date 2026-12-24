import Foundation

public final class ConfigStore {
    public static let maxHistoryItems = 80

    public let configURL: URL
    private(set) public var data: WallpaperConfig

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return enc
    }()

    public init(configURL: URL) {
        self.configURL = configURL
        self.data = Self.load(from: configURL)
    }

    private static func load(from url: URL) -> WallpaperConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .default
        }

        do {
            let rawData = try Data(contentsOf: url)
            var decoded = try JSONDecoder().decode(WallpaperConfig.self, from: rawData)

            // Deduplicate & cap history
            var seen = Set<String>()
            var cleanHistory: [WallpaperEntry] = []
            for item in decoded.history {
                if !seen.contains(item.path) {
                    seen.insert(item.path)
                    cleanHistory.append(item)
                }
                if cleanHistory.count >= maxHistoryItems { break }
            }
            decoded.history = cleanHistory
            decoded.version = WallpaperConfig.currentVersion
            return decoded
        } catch {
            // Backup corrupt config before resetting to defaults
            let corruptURL = url.appendingPathExtension("corrupt.\(Int(Date().timeIntervalSince1970 * 1000))")
            try? FileManager.default.copyItem(at: url, to: corruptURL)
            return .default
        }
    }

    public func save() throws {
        let dir = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let payload = try encoder.encode(data)
        let tempURL = configURL.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier).\(Int(Date().timeIntervalSince1970 * 1000))")
        do {
            try payload.write(to: tempURL, options: .atomic)
            if FileManager.default.fileExists(atPath: configURL.path) {
                _ = try FileManager.default.replaceItemAt(configURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: configURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    public func getCurrent() -> [String: WallpaperEntry] {
        data.current
    }

    public func getDisplayWallpaper(_ displayId: String) -> WallpaperEntry? {
        data.current[displayId]
    }

    @discardableResult
    public func setDisplayWallpaper(displayId: String, entry rawEntry: WallpaperEntry) throws -> WallpaperEntry {
        let existingHistory = data.history.first(where: { $0.path == rawEntry.path })
        let normalized = WallpaperEntry(
            path: rawEntry.path,
            type: rawEntry.type,
            fit: rawEntry.fit,
            volume: rawEntry.volume,
            playbackRate: rawEntry.playbackRate,
            title: rawEntry.title.isEmpty ? existingHistory?.title : rawEntry.title,
            timestamp: Date().timeIntervalSince1970 * 1000,
            sourceUrl: rawEntry.sourceUrl ?? existingHistory?.sourceUrl
        )

        data.current[displayId] = normalized
        upsertHistory(normalized)
        try save()
        return normalized
    }

    @discardableResult
    public func updateDisplayOptions(
        displayId: String,
        fit: FitMode? = nil,
        volume: Double? = nil,
        playbackRate: Double? = nil
    ) throws -> WallpaperEntry? {
        guard var existing = data.current[displayId] else { return nil }
        if let fit { existing.fit = fit }
        if let volume { existing.volume = MediaUtils.clamp(volume, min: 0, max: 1) }
        if let playbackRate { existing.playbackRate = MediaUtils.clamp(playbackRate, min: 0.25, max: 2.0) }

        data.current[displayId] = existing
        if let idx = data.history.firstIndex(where: { $0.path == existing.path }) {
            data.history[idx].fit = existing.fit
            data.history[idx].volume = existing.volume
            data.history[idx].playbackRate = existing.playbackRate
        }
        try save()
        return existing
    }

    @discardableResult
    public func clearDisplayWallpaper(_ displayId: String) throws -> Bool {
        guard data.current.removeValue(forKey: displayId) != nil else { return false }
        try save()
        return true
    }

    public func getHistory() -> [WallpaperEntry] {
        data.history
    }

    @discardableResult
    public func deleteHistoryItem(path: String) throws -> [WallpaperEntry] {
        let before = data.history.count
        data.history.removeAll(where: { $0.path == path })
        if data.history.count != before {
            try save()
        }
        return data.history
    }

    public func clearHistory() throws {
        data.history.removeAll()
        try save()
    }

    public func getSettings() -> AppSettings {
        data.settings
    }

    @discardableResult
    public func updateSettings(_ mutate: (inout AppSettings) -> Void) throws -> AppSettings {
        let before = data.settings
        mutate(&data.settings)
        if data.settings != before {
            try save()
        }
        return data.settings
    }

    public func getLockScreen() -> LockScreenConfig {
        data.lockScreen
    }

    @discardableResult
    public func updateLockScreen(
        enabled: Bool? = nil,
        mode: LockScreenMode? = nil,
        playbackRate: Double? = nil
    ) throws -> LockScreenConfig {
        let before = data.lockScreen
        if let enabled { data.lockScreen.enabled = enabled }
        if let mode { data.lockScreen.mode = mode }
        if let playbackRate {
            data.lockScreen.playbackRate = MediaUtils.clamp(playbackRate, min: 0.25, max: 2.0)
        }
        if data.lockScreen != before {
            try save()
        }
        return data.lockScreen
    }

    @discardableResult
    public func setLockScreenCustomWallpaper(_ entry: WallpaperEntry) throws -> LockScreenConfig {
        guard entry.type == .video else {
            throw MediaValidationError.unsupportedMediaType("动态锁屏仅支持视频文件")
        }
        let normalized = WallpaperEntry(
            path: entry.path,
            type: .video,
            fit: entry.fit,
            volume: entry.volume,
            playbackRate: entry.playbackRate,
            title: entry.title,
            timestamp: Date().timeIntervalSince1970 * 1000,
            sourceUrl: entry.sourceUrl
        )
        data.lockScreen.customWallpaper = normalized
        data.lockScreen.mode = .custom
        upsertHistory(normalized)
        try save()
        return data.lockScreen
    }

    @discardableResult
    public func clearLockScreenCustomWallpaper() throws -> LockScreenConfig {
        guard data.lockScreen.customWallpaper != nil else { return data.lockScreen }
        data.lockScreen.customWallpaper = nil
        try save()
        return data.lockScreen
    }

    public func referencedPaths() -> Set<String> {
        var refs = Set<String>()
        for entry in data.current.values where !entry.isRemoteURL {
            refs.insert(URL(fileURLWithPath: entry.path).standardizedFileURL.path)
        }
        for entry in data.history where !entry.isRemoteURL {
            refs.insert(URL(fileURLWithPath: entry.path).standardizedFileURL.path)
        }
        if let custom = data.lockScreen.customWallpaper, !custom.isRemoteURL {
            refs.insert(URL(fileURLWithPath: custom.path).standardizedFileURL.path)
        }
        return refs
    }

    public func isPathInUse(_ filePath: String) -> Bool {
        let target = URL(fileURLWithPath: filePath).standardizedFileURL.path
        if data.current.values.contains(where: { !$0.isRemoteURL && URL(fileURLWithPath: $0.path).standardizedFileURL.path == target }) {
            return true
        }
        if let custom = data.lockScreen.customWallpaper,
           !custom.isRemoteURL,
           URL(fileURLWithPath: custom.path).standardizedFileURL.path == target {
            return true
        }
        return false
    }

    private func upsertHistory(_ entry: WallpaperEntry) {
        data.history.removeAll(where: { $0.path == entry.path })
        data.history.insert(entry, at: 0)
        if data.history.count > Self.maxHistoryItems {
            data.history = Array(data.history.prefix(Self.maxHistoryItems))
        }
    }
}
