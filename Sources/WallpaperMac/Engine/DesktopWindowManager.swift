import AppKit
import Foundation
import WallpaperMacCore

@MainActor
final class DesktopWindowManager {
    private var windows: [String: DesktopWallpaperWindow] = [:]
    private var occlusionObservers: [String: NSObjectProtocol] = [:]
    private var occludedDisplayIds: Set<String> = []

    private var currentEntries: [String: WallpaperEntry] = [:]
    private var playbackState: PlaybackState = PlaybackState()
    private var pauseOnFullscreen: Bool = true
    private var interactiveHtml: Bool = false

    var onOcclusionChanged: ((_ anyOccluded: Bool) -> Void)?

    func currentDisplays() -> [DisplayInfo] {
        let screens = NSScreen.screens
        let mainDisplayId = Self.displayId(for: NSScreen.main) ?? Self.displayId(for: screens.first)

        return screens.enumerated().map { idx, screen in
            let numericId = Self.displayId(for: screen) ?? UInt32(idx + 1)
            let isPrimary = numericId == mainDisplayId || (idx == 0 && mainDisplayId == nil)
            let localized = screen.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = localized.isEmpty ? (isPrimary ? "主显示器" : "显示器 \(idx + 1)") : localized
            return DisplayInfo(
                id: String(numericId),
                numericId: numericId,
                label: label,
                x: Int(screen.frame.origin.x.rounded()),
                y: Int(screen.frame.origin.y.rounded()),
                width: Int(screen.frame.size.width.rounded()),
                height: Int(screen.frame.size.height.rounded()),
                scaleFactor: Double(screen.backingScaleFactor),
                isPrimary: isPrimary
            )
        }
    }

    func primaryDisplayId() -> String? {
        if let main = Self.displayId(for: NSScreen.main) {
            return String(main)
        }
        if let first = Self.displayId(for: NSScreen.screens.first) {
            return String(first)
        }
        return nil
    }

    func syncDisplays(
        entries: [String: WallpaperEntry],
        playback: PlaybackState,
        pauseOnFullscreen: Bool,
        interactiveHtml: Bool
    ) {
        self.currentEntries = entries
        self.playbackState = playback
        self.pauseOnFullscreen = pauseOnFullscreen
        self.interactiveHtml = interactiveHtml

        let screens = NSScreen.screens
        var activeIds = Set<String>()

        for (idx, screen) in screens.enumerated() {
            let numericId = Self.displayId(for: screen) ?? UInt32(idx + 1)
            let displayId = String(numericId)
            activeIds.insert(displayId)

            let entry = entries[displayId]

            if let existing = windows[displayId] {
                if existing.frame != screen.frame {
                    existing.setFrame(screen.frame, display: true)
                }
                existing.ignoresMouseEvents = !interactiveHtml
                if entry != nil {
                    existing.orderFrontRegardless()
                    existing.wallpaperContentView.apply(
                        entry: entry,
                        playback: playback,
                        occludedPaused: isDisplayOccludedPaused(displayId)
                    )
                } else {
                    existing.wallpaperContentView.clearAllMedia()
                    existing.orderOut(nil)
                }
            } else {
                let win = DesktopWallpaperWindow(
                    screen: screen,
                    displayId: displayId,
                    interactiveHtml: interactiveHtml
                )
                windows[displayId] = win
                installOcclusionObserver(for: win)
                if entry != nil {
                    win.orderFrontRegardless()
                    win.wallpaperContentView.apply(
                        entry: entry,
                        playback: playback,
                        occludedPaused: isDisplayOccludedPaused(displayId)
                    )
                }
            }
        }

        // Destroy orphaned windows for disconnected displays
        for (displayId, win) in windows where !activeIds.contains(displayId) {
            removeOcclusionObserver(for: displayId)
            occludedDisplayIds.remove(displayId)
            win.wallpaperContentView.clearAllMedia()
            win.orderOut(nil)
            win.close()
            windows.removeValue(forKey: displayId)
        }
    }

    func updateDisplay(displayId: String, entry: WallpaperEntry?) {
        if let entry {
            currentEntries[displayId] = entry
        } else {
            currentEntries.removeValue(forKey: displayId)
        }

        guard let win = windows[displayId] else {
            syncDisplays(
                entries: currentEntries,
                playback: playbackState,
                pauseOnFullscreen: pauseOnFullscreen,
                interactiveHtml: interactiveHtml
            )
            return
        }

        if let entry {
            win.ignoresMouseEvents = !interactiveHtml
            win.orderFrontRegardless()
            win.wallpaperContentView.apply(
                entry: entry,
                playback: playbackState,
                occludedPaused: isDisplayOccludedPaused(displayId)
            )
        } else {
            win.wallpaperContentView.clearAllMedia()
            win.orderOut(nil)
        }
    }

    func updatePlaybackState(_ playback: PlaybackState, pauseOnFullscreen: Bool) {
        self.playbackState = playback
        self.pauseOnFullscreen = pauseOnFullscreen
        for (displayId, win) in windows where currentEntries[displayId] != nil {
            win.wallpaperContentView.updatePlaybackState(
                playback,
                occludedPaused: isDisplayOccludedPaused(displayId)
            )
        }
    }

    func updateInteractiveHtml(_ interactive: Bool) {
        self.interactiveHtml = interactive
        for win in windows.values {
            win.ignoresMouseEvents = !interactive
        }
    }

    func reassertWindows() {
        for (displayId, win) in windows where currentEntries[displayId] != nil {
            win.collectionBehavior = [
                .canJoinAllSpaces,
                .stationary,
                .ignoresCycle,
                .fullScreenAuxiliary
            ]
            win.orderFrontRegardless()
        }
    }

    func teardownAll() {
        for displayId in Array(windows.keys) {
            removeOcclusionObserver(for: displayId)
        }
        occludedDisplayIds.removeAll()
        for win in windows.values {
            win.wallpaperContentView.clearAllMedia()
            win.orderOut(nil)
            win.close()
        }
        windows.removeAll()
    }

    private func isDisplayOccludedPaused(_ displayId: String) -> Bool {
        pauseOnFullscreen && occludedDisplayIds.contains(displayId)
    }

    private func installOcclusionObserver(for window: DesktopWallpaperWindow) {
        let displayId = window.displayId
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            guard let self, let window else { return }
            Task { @MainActor in
                let isVisible = window.occlusionState.contains(.visible)
                if isVisible {
                    self.occludedDisplayIds.remove(displayId)
                } else if self.currentEntries[displayId] != nil {
                    self.occludedDisplayIds.insert(displayId)
                }
                window.wallpaperContentView.updatePlaybackState(
                    self.playbackState,
                    occludedPaused: self.isDisplayOccludedPaused(displayId)
                )
                self.onOcclusionChanged?(!self.occludedDisplayIds.isEmpty)
            }
        }
        occlusionObservers[displayId] = token
    }

    private func removeOcclusionObserver(for displayId: String) {
        if let token = occlusionObservers.removeValue(forKey: displayId) {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private static func displayId(for screen: NSScreen?) -> UInt32? {
        guard let screen,
              let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return num.uint32Value
    }
}
