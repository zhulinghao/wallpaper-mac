import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import WallpaperMacCore

@MainActor
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 240
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 80 * 1024 * 1024)
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func clearMemoryCache() {
        cache.removeAllObjects()
    }

    func loadRemoteThumbnail(urlString: String) async -> NSImage? {
        if let hit = cache.object(forKey: urlString as NSString) {
            return hit
        }
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.setValue(MediaUtils.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(MediaUtils.referer(for: url), forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            if let image = Self.downsampledImage(data: data, maxPixelSize: 640) {
                cache.setObject(image, forKey: urlString as NSString, cost: data.count)
                return image
            }
        } catch {
            return nil
        }
        return nil
    }

    func loadLocalThumbnail(path: String, type: MediaType) async -> NSImage? {
        let cacheKey = "local:\(type.rawValue):\(path)"
        if let hit = cache.object(forKey: cacheKey as NSString) {
            return hit
        }
        guard !MediaUtils.isHttpURL(path), FileManager.default.fileExists(atPath: path) else {
            return nil
        }

        let image: NSImage? = await Task.detached(priority: .utility) {
            let fileURL = URL(fileURLWithPath: path)
            switch type {
            case .image:
                return Self.downsampledImage(fileURL: fileURL, maxPixelSize: 720)
            case .video:
                return Self.videoPosterImage(fileURL: fileURL, maxSize: CGSize(width: 720, height: 405))
            case .html:
                return nil
            }
        }.value

        if let image {
            cache.setObject(image, forKey: cacheKey as NSString, cost: 512 * 1024)
        }
        return image
    }

    private nonisolated static func downsampledImage(data: Data, maxPixelSize: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        return makeThumbnail(from: src, maxPixelSize: maxPixelSize) ?? NSImage(data: data)
    }

    private nonisolated static func downsampledImage(fileURL: URL, maxPixelSize: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            return NSImage(contentsOf: fileURL)
        }
        return makeThumbnail(from: src, maxPixelSize: maxPixelSize) ?? NSImage(contentsOf: fileURL)
    }

    private nonisolated static func makeThumbnail(from src: CGImageSource, maxPixelSize: Int) -> NSImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
    }

    private nonisolated static func videoPosterImage(fileURL: URL, maxSize: CGSize) -> NSImage? {
        let asset = AVURLAsset(url: fileURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = maxSize
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity

        for sec in [0.5, 0.0] {
            let t = CMTime(seconds: sec, preferredTimescale: 600)
            if let cg = try? gen.copyCGImage(at: t, actualTime: nil) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        return nil
    }
}

/// Strictly bounded 16:9 image canvas that never leaks scaledToFill geometry to parent grids/stacks.
struct RemoteThumbnailView: View {
    let urlString: String
    var aspectRatio: CGFloat = 16.0 / 9.0

    @State private var image: NSImage?
    @State private var didFail: Bool = false

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                        .transition(.opacity.animation(.easeInOut(duration: 0.16)))
                } else if didFail {
                    VStack(spacing: 5) {
                        Image(systemName: "photo")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                        Text("预览不可用")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .allowsHitTesting(false)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(false)
            .task(id: urlString) {
                didFail = false
                if let cached = ThumbnailLoader.shared.cachedImage(for: urlString) {
                    image = cached
                    return
                }
                image = nil
                let loaded = await ThumbnailLoader.shared.loadRemoteThumbnail(urlString: urlString)
                if !Task.isCancelled {
                    image = loaded
                    didFail = (loaded == nil)
                }
            }
    }
}

/// Strictly bounded 16:9 local media preview canvas (images, video posters, web URL artwork, empty drop cue).
struct LocalMediaThumbnailView: View {
    let entry: WallpaperEntry?
    var aspectRatio: CGFloat = 16.0 / 9.0
    var emptyHint: String = "未设置壁纸 · 可直接拖拽文件到此处"

    @State private var image: NSImage?

    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.03)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let entry {
                    if entry.type == .html {
                        ZStack {
                            LinearGradient(
                                colors: [Color.blue.opacity(0.18), Color.indigo.opacity(0.12)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            VStack(spacing: 8) {
                                Image(systemName: "globe")
                                    .font(.system(size: 30, weight: .light))
                                    .foregroundStyle(.blue)
                                Text(entry.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 16)
                            }
                        }
                    } else if !entry.fileExists {
                        VStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            Text("源文件已丢失")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text(emptyHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .allowsHitTesting(false)
            .task(id: "\(entry?.path ?? "")|\(entry?.type.rawValue ?? "")") {
                image = nil
                guard let entry, entry.type != .html, entry.fileExists else { return }
                let loaded = await ThumbnailLoader.shared.loadLocalThumbnail(path: entry.path, type: entry.type)
                if !Task.isCancelled {
                    image = loaded
                }
            }
    }
}
