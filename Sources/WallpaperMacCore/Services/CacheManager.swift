import CryptoKit
import Foundation

public enum CacheError: LocalizedError {
    case missingSource
    case sourceNotFound(String)
    case httpError(Int)
    case disallowedContentType(String)
    case emptyDownload
    case cancelled
    case unsupportedVideoFormat(String)

    public var errorDescription: String? {
        switch self {
        case .missingSource:
            return "缺少媒体文件路径"
        case .sourceNotFound(let path):
            return "找不到所选文件：\(path)"
        case .httpError(let code):
            return "下载失败 (HTTP \(code))"
        case .disallowedContentType(let mime):
            return "远端资源已失效或受防盗链限制（返回类型：\(mime)）"
        case .emptyDownload:
            return "下载的文件为空"
        case .cancelled:
            return "已取消下载"
        case .unsupportedVideoFormat(let detail):
            return detail
        }
    }
}

public struct DownloadResult: Equatable, Sendable {
    public let filePath: String
    public let cached: Bool
    public let downloadId: String
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate {
    private let validURL: URL
    private let downloadId: String
    private let cacheDir: URL
    private let onProgress: (@Sendable (DownloadProgress) -> Void)?
    private let onTempURLCreated: (URL) -> Void

    private var continuation: CheckedContinuation<DownloadResult, Error>?
    private var fileHandle: FileHandle?
    private var tempURL: URL?
    private var destURL: URL?
    private var expectedLength: Int64 = 0
    private var receivedBytes: Int64 = 0
    private var lastEmit = Date.distantPast
    private var settled = false
    private let stateLock = NSLock()

    init(
        validURL: URL,
        downloadId: String,
        cacheDir: URL,
        onProgress: (@Sendable (DownloadProgress) -> Void)?,
        onTempURLCreated: @escaping (URL) -> Void,
        continuation: CheckedContinuation<DownloadResult, Error>
    ) {
        self.validURL = validURL
        self.downloadId = downloadId
        self.cacheDir = cacheDir
        self.onProgress = onProgress
        self.onTempURLCreated = onTempURLCreated
        self.continuation = continuation
    }

    private func finish(with result: Result<DownloadResult, Error>) {
        stateLock.lock()
        guard !settled else {
            stateLock.unlock()
            return
        }
        settled = true
        let cont = continuation
        continuation = nil
        let handle = fileHandle
        fileHandle = nil
        let tmp = tempURL
        stateLock.unlock()

        try? handle?.close()
        if case .failure = result, let tmp {
            try? FileManager.default.removeItem(at: tmp)
        }
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(with: .failure(CacheError.httpError(0)))
            return
        }
        guard (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(with: .failure(CacheError.httpError(http.statusCode)))
            return
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")
        if let blockedMime = MediaUtils.isDisallowedMediaMime(contentType) {
            completionHandler(.cancel)
            finish(with: .failure(CacheError.disallowedContentType(blockedMime)))
            return
        }

        expectedLength = http.expectedContentLength > 0 ? http.expectedContentLength : 0

        let finalURL = http.url ?? validURL
        let rawName = finalURL.lastPathComponent.isEmpty || finalURL.lastPathComponent == "/"
            ? (validURL.lastPathComponent.isEmpty || validURL.lastPathComponent == "/" ? "wallpaper" : validURL.lastPathComponent)
            : finalURL.lastPathComponent
        var safeName = MediaUtils.sanitizeFilename(rawName, fallback: "wallpaper.jpg")
        if URL(fileURLWithPath: safeName).pathExtension.isEmpty {
            let inferredExt = MediaUtils.extensionForContentType(contentType)
            safeName += inferredExt.isEmpty ? ".jpg" : inferredExt
        }

        let hash = CacheManager.hashString(validURL.absoluteString)
        let dest = cacheDir.appendingPathComponent("dl_\(hash)_\(safeName)")
        let tmp = cacheDir.appendingPathComponent(
            "dl_\(hash)_\(safeName).\(ProcessInfo.processInfo.processIdentifier).\(Int(Date().timeIntervalSince1970 * 1000)).part"
        )

        do {
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmp)
            stateLock.lock()
            self.destURL = dest
            self.tempURL = tmp
            self.fileHandle = handle
            stateLock.unlock()
            onTempURLCreated(tmp)
            completionHandler(.allow)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            completionHandler(.cancel)
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        stateLock.lock()
        guard !settled, let handle = fileHandle else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        do {
            try handle.write(contentsOf: data)
            receivedBytes += Int64(data.count)
            let now = Date()
            if now.timeIntervalSince(lastEmit) >= 0.08 {
                lastEmit = now
                let pct = expectedLength > 0 ? min(99, Int((Double(receivedBytes) / Double(expectedLength)) * 100.0)) : nil
                onProgress?(DownloadProgress(
                    downloadId: downloadId,
                    url: validURL.absoluteString,
                    receivedBytes: receivedBytes,
                    totalBytes: expectedLength,
                    percent: pct,
                    cached: false
                ))
            }
        } catch {
            dataTask.cancel()
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                finish(with: .failure(CacheError.cancelled))
            } else {
                finish(with: .failure(error))
            }
            return
        }

        stateLock.lock()
        let handle = fileHandle
        fileHandle = nil
        let tmp = tempURL
        let dest = destURL
        stateLock.unlock()

        try? handle?.close()

        guard receivedBytes > 0, let tmp, let dest else {
            if let tmp { try? FileManager.default.removeItem(at: tmp) }
            finish(with: .failure(CacheError.emptyDownload))
            return
        }

        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: dest)
            }
            onProgress?(DownloadProgress(
                downloadId: downloadId,
                url: validURL.absoluteString,
                receivedBytes: receivedBytes,
                totalBytes: expectedLength > 0 ? expectedLength : receivedBytes,
                percent: 100,
                cached: false
            ))
            finish(with: .success(DownloadResult(filePath: dest.path, cached: false, downloadId: downloadId)))
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            finish(with: .failure(error))
        }
    }
}

public final class CacheManager {
    public let cacheDir: URL
    private let sessionConfiguration: URLSessionConfiguration
    private let lock = NSLock()
    private var activeTasks: [String: (task: URLSessionDataTask, tempURL: URL?)] = [:]

    public init(cacheDir: URL, sessionConfiguration: URLSessionConfiguration? = nil) {
        self.cacheDir = cacheDir.standardizedFileURL
        if let sessionConfiguration {
            self.sessionConfiguration = sessionConfiguration
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 600
            cfg.waitsForConnectivity = false
            self.sessionConfiguration = cfg
        }
        ensureCacheDir()
    }

    public func ensureCacheDir() {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    public static func hashString(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    public static func computeFileHash(at fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    public func isInsideCache(_ targetPath: String) -> Bool {
        let trimmed = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !MediaUtils.isHttpURL(trimmed) else { return false }
        let resolved = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let root = cacheDir.path.hasSuffix("/") ? cacheDir.path : cacheDir.path + "/"
        return resolved.hasPrefix(root)
    }

    public func cacheLocalResource(sourcePath: String, type: MediaType) async throws -> String {
        let trimmed = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CacheError.missingSource }

        if MediaUtils.isHttpURL(trimmed) || type == .html {
            return trimmed
        }

        let sourceURL = URL(fileURLWithPath: trimmed).standardizedFileURL
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CacheError.sourceNotFound(sourceURL.path)
        }

        if type == .video && MediaUtils.requiresVideoTranscode(sourceURL.path) {
            return try await transcodeNonNativeVideoToCachedMP4(sourceURL: sourceURL)
        }

        if isInsideCache(sourceURL.path) {
            return sourceURL.path
        }

        ensureCacheDir()
        let contentHash = try Self.computeFileHash(at: sourceURL)
        let safeBase = MediaUtils.sanitizeFilename(sourceURL.lastPathComponent, fallback: "media.bin")
        let destURL = cacheDir.appendingPathComponent("\(contentHash)_\(safeBase)")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path),
           let size = attrs[.size] as? Int64, size > 0 {
            return destURL.path
        }

        let tempURL = cacheDir.appendingPathComponent(
            ".\(destURL.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(Int(Date().timeIntervalSince1970 * 1000)).part"
        )
        do {
            try FileManager.default.copyItem(at: sourceURL, to: tempURL)
            if FileManager.default.fileExists(atPath: destURL.path) {
                _ = try FileManager.default.replaceItemAt(destURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: destURL)
            }
            return destURL.path
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private func transcodeNonNativeVideoToCachedMP4(sourceURL: URL) async throws -> String {
        ensureCacheDir()
        let contentHash = try Self.computeFileHash(at: sourceURL)
        let baseNoExt = URL(fileURLWithPath: MediaUtils.sanitizeFilename(sourceURL.lastPathComponent, fallback: "video.mp4"))
            .deletingPathExtension().lastPathComponent
        let destURL = cacheDir.appendingPathComponent("\(contentHash)_\(baseNoExt).mp4")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path),
           let size = attrs[.size] as? Int64, size > 0 {
            return destURL.path
        }

        guard let ffmpeg = MediaUtils.findFFmpegBinary() else {
            throw CacheError.unsupportedVideoFormat(
                "原生视频引擎直接支持 MP4 / MOV / M4V；如需导入 WebM / MKV，请先安装 ffmpeg（brew install ffmpeg）以自动转码。"
            )
        }

        let tempURL = cacheDir.appendingPathComponent(".\(contentHash)_\(baseNoExt).part.mp4")
        try? FileManager.default.removeItem(at: tempURL)

        let args = [
            "-y", "-i", sourceURL.path,
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "20",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "192k",
            "-movflags", "+faststart",
            tempURL.path
        ]

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: ffmpeg)
                proc.arguments = args
                let stderrPipe = Pipe()
                proc.standardError = stderrPipe
                proc.standardOutput = Pipe()
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        let errMsg = String(data: errData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
                        cont.resume(throwing: CacheError.unsupportedVideoFormat("视频转码失败：\(errMsg.suffix(200))"))
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        if FileManager.default.fileExists(atPath: destURL.path) {
            _ = try FileManager.default.replaceItemAt(destURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destURL)
        }
        return destURL.path
    }

    public func getCachedPath(for rawURL: String) -> String? {
        guard let validURL = try? MediaUtils.validateRemoteURL(rawURL) else { return nil }
        let prefix = "dl_\(Self.hashString(validURL.absoluteString))_"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else {
            return nil
        }
        for name in entries where name.hasPrefix(prefix) && !name.hasSuffix(".part") {
            let full = cacheDir.appendingPathComponent(name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: full.path),
               let size = attrs[.size] as? Int64, size > 0 {
                return full.path
            }
        }
        return nil
    }

    public func cachedURLHashSet() -> Set<String> {
        var result = Set<String>()
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else {
            return result
        }
        for name in entries where name.hasPrefix("dl_") && !name.hasSuffix(".part") {
            let afterPrefix = name.dropFirst(3)
            if let underscoreIdx = afterPrefix.firstIndex(of: "_") {
                let hash = String(afterPrefix[..<underscoreIdx])
                if hash.count == 16 {
                    result.insert(hash)
                }
            }
        }
        return result
    }

    public func urlHash(for rawURL: String) -> String {
        guard let valid = try? MediaUtils.validateRemoteURL(rawURL) else { return "" }
        return Self.hashString(valid.absoluteString)
    }

    @discardableResult
    public func cancelDownload(downloadId: String) -> Bool {
        lock.lock()
        let entry = activeTasks[downloadId]
        lock.unlock()
        guard let entry else { return false }
        entry.task.cancel()
        return true
    }

    public func downloadRemoteResource(
        rawURL: String,
        downloadId: String? = nil,
        onProgress: (@Sendable (DownloadProgress) -> Void)? = nil
    ) async throws -> DownloadResult {
        let validURL = try MediaUtils.validateRemoteURL(rawURL)
        let id = downloadId ?? "dl_\(Int(Date().timeIntervalSince1970 * 1000))_\(UUID().uuidString.prefix(6))"
        ensureCacheDir()

        if let existing = getCachedPath(for: validURL.absoluteString) {
            let size = ((try? FileManager.default.attributesOfItem(atPath: existing)[.size] as? Int64) ?? 0)
            onProgress?(DownloadProgress(
                downloadId: id,
                url: validURL.absoluteString,
                receivedBytes: size,
                totalBytes: size,
                percent: 100,
                cached: true
            ))
            return DownloadResult(filePath: existing, cached: true, downloadId: id)
        }

        defer {
            removeActiveTask(for: id)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = StreamingDownloadDelegate(
                    validURL: validURL,
                    downloadId: id,
                    cacheDir: cacheDir,
                    onProgress: onProgress,
                    onTempURLCreated: { [weak self] tmpURL in
                        self?.setTempURL(tmpURL, for: id)
                    },
                    continuation: continuation
                )
                let session = URLSession(configuration: sessionConfiguration, delegate: delegate, delegateQueue: nil)
                var request = URLRequest(url: validURL)
                request.setValue(MediaUtils.defaultUserAgent, forHTTPHeaderField: "User-Agent")
                request.setValue(MediaUtils.referer(for: validURL), forHTTPHeaderField: "Referer")

                let dataTask = session.dataTask(with: request)
                self.lock.lock()
                self.activeTasks[id] = (task: dataTask, tempURL: nil)
                self.lock.unlock()
                dataTask.resume()
            }
        } onCancel: {
            self.cancelDownload(downloadId: id)
        }
    }

    private func removeActiveTask(for id: String) {
        lock.withLock {
            _ = activeTasks.removeValue(forKey: id)
        }
    }

    private func setTempURL(_ tempURL: URL, for id: String) {
        lock.withLock {
            if let entry = activeTasks[id] {
                activeTasks[id] = (task: entry.task, tempURL: tempURL)
            }
        }
    }

    private func activeTempPaths() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(activeTasks.values.compactMap { $0.tempURL?.standardizedFileURL.path })
    }

    public func getCacheStats(referencedPaths: Set<String> = []) -> CacheStats {
        ensureCacheDir()
        let activeTemps = activeTempPaths()
        var totalFiles = 0
        var totalBytes: Int64 = 0
        var unusedFiles = 0
        var unusedBytes: Int64 = 0

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else {
            return CacheStats(cacheDir: cacheDir)
        }

        for name in entries {
            let full = cacheDir.appendingPathComponent(name).standardizedFileURL
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: full.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  let size = attrs[.size] as? Int64 else {
                continue
            }

            totalFiles += 1
            totalBytes += size

            let isActive = activeTemps.contains(full.path)
            let isProtected = referencedPaths.contains(full.path)
            if !isActive && (!isProtected || name.hasSuffix(".part")) {
                unusedFiles += 1
                unusedBytes += size
            }
        }

        return CacheStats(
            cacheDir: cacheDir,
            totalFiles: totalFiles,
            totalBytes: totalBytes,
            unusedFiles: unusedFiles,
            unusedBytes: unusedBytes
        )
    }

    public func cleanupUnusedCache(referencedPaths: Set<String> = []) -> (removedCount: Int, freedBytes: Int64) {
        ensureCacheDir()
        let activeTemps = activeTempPaths()
        var removedCount = 0
        var freedBytes: Int64 = 0

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else {
            return (0, 0)
        }

        for name in entries {
            let full = cacheDir.appendingPathComponent(name).standardizedFileURL
            if activeTemps.contains(full.path) { continue }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: full.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  let size = attrs[.size] as? Int64 else {
                continue
            }

            if name.hasSuffix(".part") || !referencedPaths.contains(full.path) {
                do {
                    try FileManager.default.removeItem(at: full)
                    removedCount += 1
                    freedBytes += size
                } catch {
                    // ignore locked file
                }
            }
        }

        return (removedCount, freedBytes)
    }

    @discardableResult
    public func removeFileIfCachedAndUnused(_ filePath: String, isInUse: Bool) -> Bool {
        guard !isInUse, isInsideCache(filePath) else { return false }
        do {
            if FileManager.default.fileExists(atPath: filePath) {
                try FileManager.default.removeItem(atPath: filePath)
                return true
            }
        } catch {
            return false
        }
        return false
    }
}
