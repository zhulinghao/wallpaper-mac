import Foundation

public struct OnlineCategoryInfo: Equatable, Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let displayName: String
    public let count: Int
}

public final class OnlineGalleryService {
    public static let allCategoryKey = "__all__"

    public static let categoryLabels: [String: String] = [
        "Phantom Blade Zero": "影之刃零",
        "Zenless Zone Zero": "绝区零",
        "Genshin Impact": "原神",
        "Honkai: Star Rail": "崩坏：星穹铁道",
        "Wuthering Waves": "鸣潮"
    ]

    public private(set) var items: [OnlineWallpaperItem] = []

    public init(jsonURL: URL? = nil) {
        if let url = jsonURL ?? Self.resolveDefaultJSONURL(),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([OnlineWallpaperItem].self, from: data) {
            self.items = decoded
        }
    }

    public static func resolveDefaultJSONURL() -> URL? {
        // 1. Packaged .app Resources/online-wallpapers.json
        if let appURL = Bundle.main.url(forResource: "online-wallpapers", withExtension: "json") {
            return appURL
        }
        // 2. SwiftPM module resource bundle
        if let modURL = Bundle.module.url(forResource: "online-wallpapers", withExtension: "json") {
            return modURL
        }
        return nil
    }

    public func categories(filteredBy typeFilter: MediaType? = nil) -> [OnlineCategoryInfo] {
        let base = typeFilter == nil ? items : items.filter { $0.type == typeFilter }
        var order: [String] = []
        var counts: [String: Int] = [:]
        for item in base {
            if counts[item.category] == nil {
                order.append(item.category)
            }
            counts[item.category, default: 0] += 1
        }
        var result = [OnlineCategoryInfo(key: Self.allCategoryKey, displayName: "全部", count: base.count)]
        for key in order {
            result.append(OnlineCategoryInfo(
                key: key,
                displayName: Self.categoryLabels[key] ?? key,
                count: counts[key] ?? 0
            ))
        }
        return result
    }

    public func filter(
        category: String = allCategoryKey,
        mediaType: MediaType? = nil,
        searchQuery: String = ""
    ) -> [OnlineWallpaperItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if category != Self.allCategoryKey && item.category != category {
                return false
            }
            if let mediaType, item.type != mediaType {
                return false
            }
            if !trimmed.isEmpty {
                let localizedCat = (Self.categoryLabels[item.category] ?? "").lowercased()
                let match = item.title.lowercased().contains(trimmed)
                    || item.category.lowercased().contains(trimmed)
                    || localizedCat.contains(trimmed)
                if !match { return false }
            }
            return true
        }
    }
}
