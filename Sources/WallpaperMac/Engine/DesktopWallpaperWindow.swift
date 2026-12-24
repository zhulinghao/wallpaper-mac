import AppKit
import AVFoundation
import ImageIO
import QuartzCore
import WallpaperMacCore
import WebKit

@MainActor
final class DesktopWallpaperContentView: NSView {
    private var currentEntry: WallpaperEntry?
    private var playbackState: PlaybackState = PlaybackState()
    private var isOccludedPaused: Bool = false

    // Video components (zero WebView!)
    private var queuePlayer: AVQueuePlayer?
    private var playerLooper: AVPlayerLooper?
    private var playerLayer: AVPlayerLayer?

    // Image / GIF components
    private var imageLayer: CALayer?
    private var animatedImageView: NSImageView?

    // On-demand WebKit component (ONLY instantiated when type == .html; nil otherwise -> 0 RAM)
    private var webView: WKWebView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer?.frame = bounds
        imageLayer?.frame = bounds
        CATransaction.commit()
        animatedImageView?.frame = bounds
        webView?.frame = bounds
    }

    func apply(entry: WallpaperEntry?, playback: PlaybackState, occludedPaused: Bool) {
        let previous = currentEntry
        currentEntry = entry
        playbackState = playback
        isOccludedPaused = occludedPaused

        guard let entry else {
            clearAllMedia()
            return
        }

        if !entry.isRemoteURL && !FileManager.default.fileExists(atPath: entry.path) {
            clearAllMedia()
            return
        }

        // Fast-path: same source & type -> update fit/volume/rate/pause in place with zero stutter
        if let prev = previous, prev.path == entry.path, prev.type == entry.type {
            updatePlaybackAndFitInPlace(entry: entry)
            return
        }

        clearAllMedia()

        switch entry.type {
        case .video:
            setupVideo(entry: entry)
        case .image:
            setupImage(entry: entry)
        case .html:
            setupWebWallpaper(entry: entry)
        }
    }

    func updatePlaybackState(_ playback: PlaybackState, occludedPaused: Bool) {
        playbackState = playback
        isOccludedPaused = occludedPaused
        guard let entry = currentEntry else { return }
        updatePlaybackAndFitInPlace(entry: entry)
    }

    func clearAllMedia() {
        if let player = queuePlayer {
            player.pause()
            player.removeAllItems()
        }
        playerLooper?.disableLooping()
        playerLooper = nil
        queuePlayer = nil
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil

        imageLayer?.removeFromSuperlayer()
        imageLayer = nil

        animatedImageView?.animates = false
        animatedImageView?.removeFromSuperview()
        animatedImageView = nil

        if let web = webView {
            web.stopLoading()
            web.removeFromSuperview()
            webView = nil
        }
    }

    private var shouldPausePlayback: Bool {
        playbackState.effectivelyPaused || isOccludedPaused
    }

    private func setupVideo(entry: WallpaperEntry) {
        let url = entry.isRemoteURL
            ? URL(string: entry.path)!
            : URL(fileURLWithPath: entry.path)

        let asset = AVURLAsset(url: url)
        let templateItem = AVPlayerItem(asset: asset)
        let player = AVQueuePlayer()
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false

        let looper = AVPlayerLooper(player: player, templateItem: templateItem)

        let layer = AVPlayerLayer(player: player)
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.videoGravity = videoGravity(for: entry.fit)
        layer.backgroundColor = NSColor.black.cgColor
        self.layer?.addSublayer(layer)

        self.queuePlayer = player
        self.playerLooper = looper
        self.playerLayer = layer

        applyVideoAudioAndPlayback(player: player, entry: entry)
    }

    private func setupImage(entry: WallpaperEntry) {
        let fileURL = URL(fileURLWithPath: entry.path)
        let isAnimated = Self.isAnimatedImage(url: fileURL)

        if isAnimated, let image = NSImage(contentsOf: fileURL) {
            let iv = NSImageView(frame: bounds)
            iv.autoresizingMask = [.width, .height]
            iv.image = image
            iv.animates = !shouldPausePlayback
            iv.imageScaling = imageScaling(for: entry.fit)
            iv.wantsLayer = true
            iv.layer?.backgroundColor = NSColor.black.cgColor
            addSubview(iv)
            self.animatedImageView = iv
            return
        }

        guard let image = NSImage(contentsOf: fileURL) else { return }
        let imgLayer = CALayer()
        imgLayer.frame = bounds
        imgLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        imgLayer.contents = image
        imgLayer.contentsGravity = contentsGravity(for: entry.fit)
        imgLayer.backgroundColor = NSColor.black.cgColor
        imgLayer.masksToBounds = true
        self.layer?.addSublayer(imgLayer)
        self.imageLayer = imgLayer
    }

    private func setupWebWallpaper(entry: WallpaperEntry) {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        addSubview(web)
        self.webView = web

        if entry.isRemoteURL, let url = URL(string: entry.path) {
            web.load(URLRequest(url: url))
        } else {
            let fileURL = URL(fileURLWithPath: entry.path)
            web.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
    }

    private func updatePlaybackAndFitInPlace(entry: WallpaperEntry) {
        switch entry.type {
        case .video:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer?.videoGravity = videoGravity(for: entry.fit)
            CATransaction.commit()
            if let player = queuePlayer {
                applyVideoAudioAndPlayback(player: player, entry: entry)
            }
        case .image:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer?.contentsGravity = contentsGravity(for: entry.fit)
            CATransaction.commit()
            if let iv = animatedImageView {
                iv.imageScaling = imageScaling(for: entry.fit)
                iv.animates = !shouldPausePlayback
            }
        case .html:
            break
        }
    }

    private func applyVideoAudioAndPlayback(player: AVQueuePlayer, entry: WallpaperEntry) {
        let effectiveMuted = playbackState.globalMuted || entry.volume <= 0.001
        player.isMuted = effectiveMuted
        player.volume = Float(entry.volume)

        if shouldPausePlayback {
            player.pause()
        } else {
            let targetRate = Float(MediaUtils.clamp(entry.playbackRate, min: 0.25, max: 2.0))
            if abs(player.rate - targetRate) > 0.01 {
                player.rate = targetRate
            }
        }
    }

    private func videoGravity(for fit: FitMode) -> AVLayerVideoGravity {
        switch fit {
        case .cover: return .resizeAspectFill
        case .contain: return .resizeAspect
        case .fill: return .resize
        }
    }

    private func contentsGravity(for fit: FitMode) -> CALayerContentsGravity {
        switch fit {
        case .cover: return .resizeAspectFill
        case .contain: return .resizeAspect
        case .fill: return .resize
        }
    }

    private func imageScaling(for fit: FitMode) -> NSImageScaling {
        switch fit {
        case .cover: return .scaleProportionallyUpOrDown
        case .contain: return .scaleProportionallyDown
        case .fill: return .scaleAxesIndependently
        }
    }

    private static func isAnimatedImage(url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }
}

@MainActor
final class DesktopWallpaperWindow: NSWindow {
    let displayId: String
    let wallpaperContentView: DesktopWallpaperContentView

    init(screen: NSScreen, displayId: String, interactiveHtml: Bool) {
        self.displayId = displayId
        self.wallpaperContentView = DesktopWallpaperContentView(frame: NSRect(origin: .zero, size: screen.frame.size))

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        // Sit directly above macOS system wallpaper (kCGDesktopWindowLevel) and strictly below desktop icons
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        self.level = NSWindow.Level(rawValue: desktopLevel + 1)
        self.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenAuxiliary
        ]
        self.isReleasedWhenClosed = false
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        self.ignoresMouseEvents = !interactiveHtml
        self.contentView = wallpaperContentView
        self.setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
