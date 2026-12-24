import Foundation

public enum MediaValidationError: LocalizedError, Equatable {
    case emptyURL
    case invalidURLFormat
    case unsupportedScheme(String)
    case missingHost
    case unsupportedMediaType(String)

    public var errorDescription: String? {
        switch self {
        case .emptyURL:
            return "请输入有效的 URL 地址"
        case .invalidURLFormat:
            return "URL 格式无效，请输入完整的 http:// 或 https:// 地址"
        case .unsupportedScheme(let scheme):
            return "不支持的协议 \"\(scheme)\"，仅允许 http:// 或 https://"
        case .missingHost:
            return "URL 缺少有效主机名"
        case .unsupportedMediaType(let msg):
            return msg
        }
    }
}

public enum MediaUtils {
    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "avif", "bmp", "heic", "heif", "tiff", "tif", "svg"
    ]
    public static let nativeVideoExtensions: Set<String> = [
        "mp4", "mov", "m4v"
    ]
    public static let transcodeVideoExtensions: Set<String> = [
        "webm", "mkv"
    ]
    public static let videoExtensions: Set<String> = nativeVideoExtensions.union(transcodeVideoExtensions)
    public static let htmlExtensions: Set<String> = [
        "html", "htm"
    ]

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static func isHttpURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    public static func validateRemoteURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MediaValidationError.emptyURL
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            throw MediaValidationError.invalidURLFormat
        }
        guard scheme == "http" || scheme == "https" else {
            throw MediaValidationError.unsupportedScheme(scheme)
        }
        guard let host = url.host, !host.isEmpty else {
            throw MediaValidationError.missingHost
        }
        return url
    }

    public static func inferMediaType(_ pathOrURL: String, fallback: MediaType = .image) -> MediaType {
        let trimmed = pathOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let isRemote = isHttpURL(trimmed)
        let ext: String
        if isRemote, let url = URL(string: trimmed) {
            ext = url.pathExtension.lowercased()
        } else {
            ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        }

        if videoExtensions.contains(ext) { return .video }
        if imageExtensions.contains(ext) { return .image }
        if htmlExtensions.contains(ext) { return .html }
        return isRemote ? .html : fallback
    }

    public static func requiresVideoTranscode(_ filePath: String) -> Bool {
        let ext = URL(fileURLWithPath: filePath).pathExtension.lowercased()
        return transcodeVideoExtensions.contains(ext)
    }

    public static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        guard value.isFinite else { return lower }
        return Swift.min(upper, Swift.max(lower, value))
    }

    public static func deriveDefaultTitle(_ sourcePathOrURL: String) -> String {
        let trimmed = sourcePathOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "未命名壁纸" }

        if isHttpURL(trimmed), let url = URL(string: trimmed) {
            let last = url.lastPathComponent
            if !last.isEmpty && last != "/" {
                return last.removingPercentEncoding ?? last
            }
            return url.host ?? trimmed
        }

        let base = URL(fileURLWithPath: trimmed).lastPathComponent
        // Strip cache hash prefixes: dl_<16hex>_ or <16hex>_ or <13digits>_
        if let regex = try? NSRegularExpression(pattern: "^(?:dl_[a-f0-9]{16}_|[a-f0-9]{16}_|\\d{13}_)", options: [.caseInsensitive]) {
            let range = NSRange(base.startIndex..<base.endIndex, in: base)
            let stripped = regex.stringByReplacingMatches(in: base, options: [], range: range, withTemplate: "")
            if !stripped.isEmpty { return stripped }
        }
        return base.isEmpty ? "未命名壁纸" : base
    }

    public static func sanitizeFilename(_ rawName: String, fallback: String = "wallpaper.bin") -> String {
        let url = URL(fileURLWithPath: rawName)
        let rawExt = url.pathExtension.lowercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = rawExt.isEmpty ? "" : "." + String(rawExt.prefix(9))

        let rawBase = url.deletingPathExtension().lastPathComponent
        let base = rawBase.map { ch -> Character in
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-") {
                return ch
            }
            return "_"
        }
        var str = String(base)
        while str.contains("__") {
            str = str.replacingOccurrences(of: "__", with: "_")
        }
        str = str.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if str.count > 64 {
            str = String(str.prefix(64))
        }
        if str.isEmpty {
            return ext.isEmpty ? fallback : "file\(ext)"
        }
        return "\(str)\(ext)"
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var idx = 0
        while value >= 1024 && idx < units.count - 1 {
            value /= 1024
            idx += 1
        }
        if idx == 0 || value >= 100 {
            return String(format: "%.0f %@", value, units[idx])
        }
        return String(format: "%.1f %@", value, units[idx])
    }

    public static func referer(for url: URL) -> String {
        let host = (url.host ?? "").lowercased()
        if host.contains("miyoushe.com") || host.contains("mihoyo.com") {
            return "https://www.miyoushe.com/"
        }
        if host.contains("kurobbs.com") {
            return "https://www.kurobbs.com/"
        }
        if let scheme = url.scheme, let h = url.host {
            if let port = url.port {
                return "\(scheme)://\(h):\(port)/"
            }
            return "\(scheme)://\(h)/"
        }
        return "https://www.apple.com/"
    }

    public static func extensionForContentType(_ contentType: String?) -> String {
        guard let contentType else { return "" }
        let mime = contentType.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch mime {
        case "image/jpeg", "image/jpg": return ".jpg"
        case "image/png": return ".png"
        case "image/webp": return ".webp"
        case "image/gif": return ".gif"
        case "image/avif": return ".avif"
        case "image/heic": return ".heic"
        case "video/mp4": return ".mp4"
        case "video/webm": return ".webm"
        case "video/quicktime": return ".mov"
        case "video/x-matroska": return ".mkv"
        default: return ""
        }
    }

    public static func isDisallowedMediaMime(_ contentType: String?) -> String? {
        guard let contentType else { return nil }
        let mime = contentType.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let blocked: Set<String> = ["text/html", "application/xhtml+xml", "text/plain", "application/json"]
        return blocked.contains(mime) ? mime : nil
    }

    public static func userDataDirectory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        // Intentionally matches v1.1.0 Electron userData path for seamless zero-loss upgrade
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("wallpaper-mac", isDirectory: true)
    }

    public static func findFFmpegBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}
