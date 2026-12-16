import AppKit
import AVFoundation
import Combine
import VideoToolbox

@MainActor
private final class DynamicThemeResourceLocator: NSObject {}

@MainActor
enum DynamicThemeAsset: String, CaseIterable {
    case original = "workbench-character"
    case alternate = "workbench-character-2"

    var url: URL? {
        let bundles = [Bundle.main, Bundle(for: DynamicThemeResourceLocator.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: rawValue, withExtension: "mov") { return url }
        }
        return nil
    }
}

@MainActor
private final class DynamicThemeWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DynamicThemePlayerView: NSView, NSMenuItemValidation {
    private weak var player: AVPlayer?
    private weak var videoItem: AVPlayerItem?
    private let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    private var frameTimer: Timer?
    private var videoFrame: CGImage?
    var isReadyForDisplay: Bool { videoFrame != nil }
    var videoRect: NSRect {
        guard let videoFrame else { return .zero }
        return AVMakeRect(aspectRatio: NSSize(width: videoFrame.width, height: videoFrame.height),
                          insideRect: bounds.insetBy(dx: 12 * contentScale, dy: 8 * contentScale))
    }
    var onActivate: (() -> Void)?
    var onPlay: (() -> Void)?
    var onMove: ((NSPoint) -> Void)?
    var onHide: (() -> Void)?
    var onSwitch: (() -> Void)?
    private struct MouseInteraction {
        let screenPoint: NSPoint
        let windowOrigin: NSPoint
        let clickCount: Int
        var isDragging = false
    }
    private var interaction: MouseInteraction?
    private let onQuit: @MainActor () -> Void
    var contentScale: CGFloat = 1
    override var isOpaque: Bool { false }

    init(player: AVPlayer, onQuit: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }) {
        self.onQuit = onQuit
        self.player = player
        super.init(frame: .zero)
        setVideoItem(player.currentItem)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("桌宠")
        setAccessibilityHelp("单击播放动画，双击唤醒工作台，按住拖动调整位置，右键打开菜单")
        toolTip = "单击播放 · 双击唤醒工作台 · 按住拖动 · 右键菜单"
        menu = makeContextMenu()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Keep all pet menu entries here so future actions can be added independently of gestures.
    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: "桌宠")
        let actions = [
            ("切换桌宠", #selector(switchPet(_:))),
            ("隐藏桌宠", #selector(hidePet(_:))),
            ("退出 Kria 工作台", #selector(quitApplication(_:)))
        ]
        for (title, action) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action != #selector(switchPet(_:)) || onSwitch != nil
    }

    @objc private func switchPet(_ sender: NSMenuItem) {
        onSwitch?()
    }

    @objc private func hidePet(_ sender: NSMenuItem) {
        onHide?()
    }

    @objc private func quitApplication(_ sender: NSMenuItem) {
        onQuit()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // A context-menu gesture must not leave a pending left click or drag behind.
        interaction = nil
        window?.invalidateCursorRects(for: self)
        return menu
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        guard let window else { return }
        interaction = MouseInteraction(screenPoint: window.convertPoint(toScreen: event.locationInWindow),
                                       windowOrigin: window.frame.origin, clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, var interaction else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - interaction.screenPoint.x, dy = point.y - interaction.screenPoint.y
        if !interaction.isDragging && hypot(dx, dy) < 4 { return }
        interaction.isDragging = true
        self.interaction = interaction
        NSCursor.closedHand.set()
        onMove?(NSPoint(x: interaction.windowOrigin.x + dx, y: interaction.windowOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard let interaction else { return }
        self.interaction = nil
        window?.invalidateCursorRects(for: self)
        guard !interaction.isDragging else { return }
        if interaction.clickCount == 2 { onActivate?() }
        else if interaction.clickCount == 1 { onPlay?() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        interaction = nil
        super.viewWillMove(toWindow: newWindow)
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: interaction?.isDragging == true ? .closedHand : .openHand)
    }

    func setVideoItem(_ item: AVPlayerItem?) {
        if let videoItem { videoItem.remove(videoOutput) }
        videoItem = item
        item?.add(videoOutput)
        videoFrame = nil
        needsDisplay = true
    }

    func setRenderingActive(_ active: Bool, finalTime: CMTime? = nil) {
        if active {
            guard frameTimer == nil else { return }
            updateVideoFrame()
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.updateVideoFrame()
                }
            }
            frameTimer = timer
            // Keep the rendered shape in sync while AppKit tracks a drag or displays a menu.
            RunLoop.main.add(timer, forMode: .common)
        } else {
            if frameTimer != nil || finalTime != nil { updateVideoFrame(at: finalTime) }
            frameTimer?.invalidate()
            frameTimer = nil
        }
    }

    private func updateVideoFrame(at itemTime: CMTime? = nil) {
        guard let player, let videoItem, player.currentItem === videoItem else { return }
        let time = itemTime ?? player.currentTime()
        guard videoOutput.hasNewPixelBuffer(forItemTime: time),
              let buffer = videoOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr,
              let image else { return }
        videoFrame = image
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // AVPlayerLayer is composited separately and presents a rectangular hit region.
        // Drawing into the window backing lets WindowServer use the matching pixel alpha.
        context.clear(dirtyRect)
        if let videoFrame { context.draw(videoFrame, in: videoRect) }
    }
}

// The pet belongs to the application. The workbench only supplies initial placement and a target to activate.
@MainActor
final class DynamicThemeWindowController: NSObject, ObservableObject {
    static let shared = DynamicThemeWindowController()
    // Keep the previous half-area footprint as the baseline, then reduce both dimensions to two-thirds.
    private static let footprintScale: CGFloat = sqrt(0.5) * (2.0 / 3.0)
    @Published private(set) var isPetEnabled = true
    var toggleTitle: String { isPetEnabled ? "隐藏桌宠" : "显示桌宠" }
    private(set) var themeWindow: NSWindow?
    private(set) var player: AVPlayer?
    private(set) var isPlayingAnimation = false
    private weak var parentWindow: NSWindow?
    private var reopenWorkbench: (() -> Void)?
    private var needsInitialPlayback = true
    private var isSeeking = false
    private var needsWorkbenchActivation = false
    private var playbackGeneration = UUID()
    private var activationGeneration = UUID()
    private var itemGeneration = UUID()
    private var playbackEndObserver: NSObjectProtocol?
    private var playbackStatusObserver: NSKeyValueObservation?
    private let assetURLs: [URL]
    private var assetIndex = 0

    convenience override init() {
        self.init(assetURLs: DynamicThemeAsset.allCases.compactMap(\.url))
    }

    init(assetURLs: [URL]) {
        self.assetURLs = assetURLs
        super.init()
    }

    func attach(to parent: NSWindow, reopenWorkbench: (() -> Void)? = nil) {
        if let reopenWorkbench { self.reopenWorkbench = reopenWorkbench }
        guard parentWindow !== parent else { return }
        detachFromWorkbench()
        parentWindow = parent
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(workbenchRestored), name: NSWindow.didDeminiaturizeNotification, object: parent)
        center.addObserver(self, selector: #selector(parentWillMiniaturize), name: NSWindow.willMiniaturizeNotification, object: parent)
        center.addObserver(self, selector: #selector(parentClosed), name: NSWindow.willCloseNotification, object: parent)
        guard themeWindow == nil, !assetURLs.isEmpty else { return }
        let item = AVPlayerItem(url: assetURLs[assetIndex])
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        let window = DynamicThemeWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        window.title = "桌宠"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.canHide = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = DynamicThemePlayerView(player: player)
        view.contentScale = Self.footprintScale
        view.onActivate = { [weak self] in self?.activatePet() }
        view.onPlay = { [weak self] in self?.playAnimationOnce() }
        view.onMove = { [weak self] origin in self?.movePet(to: origin) }
        view.onHide = { [weak self] in self?.setPetEnabled(false) }
        if assetURLs.count > 1 { view.onSwitch = { [weak self] in self?.switchPet() } }
        window.contentView = view
        self.player = player
        themeWindow = window
        observePlayback(of: item)
        center.addObserver(self, selector: #selector(screenParametersChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationWillTerminate),
                           name: NSApplication.willTerminateNotification, object: nil)
        window.setFrame(initialFrame(beside: parent), display: true)
        refreshVisibility()
    }

    private func switchPet() {
        guard isPetEnabled, let player, assetURLs.count > 1 else { return }
        assetIndex = (assetIndex + 1) % assetURLs.count
        playbackGeneration = UUID() // Ignore any seek completing for the previous video.
        isSeeking = false
        needsInitialPlayback = false
        player.pause()
        let item = AVPlayerItem(url: assetURLs[assetIndex])
        observePlayback(of: item)
        (themeWindow?.contentView as? DynamicThemePlayerView)?.setVideoItem(item)
        player.replaceCurrentItem(with: item)
        isPlayingAnimation = true
        refreshVisibility() // A new item starts at zero; keep the same player and window position.
    }

    private func observePlayback(of item: AVPlayerItem) {
        stopObservingPlayback()
        let generation = itemGeneration
        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.itemGeneration == generation else { return }
                self.animationEnded()
            }
        }
        playbackStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.itemGeneration == generation else { return }
                self.playbackGeneration = UUID()
                self.isSeeking = false
                self.isPlayingAnimation = false
                self.refreshVisibility()
            }
        }
    }

    private func stopObservingPlayback() {
        itemGeneration = UUID()
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        playbackEndObserver = nil
        playbackStatusObserver?.invalidate()
        playbackStatusObserver = nil
    }

    private func initialFrame(beside parent: NSWindow) -> NSRect {
        let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let sidebarWidth = min(440, max(360, (screen?.width ?? 1360) - 920))
        let scale = Self.footprintScale
        // NSWindow aligns its frame to desktop points; round explicitly to avoid fractional drift.
        let frame = NSRect(x: parent.frame.maxX, y: parent.frame.minY,
                           width: (sidebarWidth * scale).rounded(), height: (parent.frame.height * scale).rounded())
        return Self.constrainedDesktopFrame(frame, visibleFrames: screen.map { [$0] } ?? [])
    }

    static func constrainedDesktopFrame(_ frame: NSRect, visibleFrames: [NSRect]) -> NSRect {
        guard frame.width > 0, frame.height > 0 else { return frame }
        let screens = visibleFrames.filter { $0.width > 0 && $0.height > 0 }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        func overlap(_ screen: NSRect) -> CGFloat {
            let intersection = frame.intersection(screen)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        func distance(_ screen: NSRect) -> CGFloat {
            let dx = max(screen.minX - center.x, 0, center.x - screen.maxX)
            let dy = max(screen.minY - center.y, 0, center.y - screen.maxY)
            return hypot(dx, dy)
        }
        // Prefer the screen under the pet, then actual overlap, then the nearest desktop edge.
        let overlapping = screens.max { overlap($0) < overlap($1) }
        let visibleFrame = screens.first { $0.contains(center) }
            ?? overlapping.flatMap { overlap($0) > 0 ? $0 : nil }
            ?? screens.min { distance($0) < distance($1) }
        guard let visibleFrame else { return frame }
        var result = frame
        let scale = min(1, visibleFrame.width / frame.width, visibleFrame.height / frame.height)
        if scale < 1 {
            result.size = NSSize(width: floor(frame.width * scale), height: floor(frame.height * scale))
        }
        result.origin.x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - result.width)
        result.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - result.height)
        return result
    }

    private func movePet(to origin: NSPoint) {
        guard let themeWindow else { return }
        let frame = Self.constrainedDesktopFrame(NSRect(origin: origin, size: themeWindow.frame.size),
                                                 visibleFrames: NSScreen.screens.map(\.visibleFrame))
        themeWindow.setFrame(frame, display: true)
    }

    func setPetEnabled(_ enabled: Bool) {
        guard isPetEnabled != enabled else { return }
        isPetEnabled = enabled
        refreshVisibility()
    }

    private func refreshVisibility() {
        guard let themeWindow else { return }
        let view = themeWindow.contentView as? DynamicThemePlayerView
        if isPetEnabled {
            if !themeWindow.isVisible { themeWindow.orderFrontRegardless() }
            if needsInitialPlayback {
                needsInitialPlayback = false
                isPlayingAnimation = true
            }
            view?.setRenderingActive(isPlayingAnimation)
            if isPlayingAnimation && !isSeeking && player?.rate == 0 { player?.play() }
        } else {
            view?.setRenderingActive(false)
            player?.pause()
            if themeWindow.isVisible { themeWindow.orderOut(nil) }
        }
    }

    // Only a double click (or explicit accessibility activation) wakes the workbench.
    func activatePet() {
        guard isPetEnabled, themeWindow != nil else { return }
        let app = NSApplication.shared
        app.unhide(nil)
        app.activate(ignoringOtherApps: true)
        if let parentWindow {
            needsWorkbenchActivation = needsWorkbenchActivation || parentWindow.isMiniaturized
            if parentWindow.isMiniaturized { parentWindow.deminiaturize(nil) }
            parentWindow.makeKeyAndOrderFront(nil)
        } else {
            reopenWorkbench?()
        }
        playAnimationOnce()
    }

    // A single click replays without activating the app or restoring a minimized window.
    func playAnimationOnce() {
        guard isPetEnabled, let player, let item = player.currentItem, item.status != .failed else { return }
        needsInitialPlayback = false
        isPlayingAnimation = true
        isSeeking = true
        playbackGeneration = UUID()
        let generation = playbackGeneration
        player.pause()
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                self.isSeeking = false
                if !finished { self.isPlayingAnimation = false }
                self.refreshVisibility()
            }
        }
        refreshVisibility()
    }

    private func detachFromWorkbench() {
        if let parentWindow { NotificationCenter.default.removeObserver(self, name: nil, object: parentWindow) }
        parentWindow = nil
        activationGeneration = UUID()
        needsWorkbenchActivation = false
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        stopObservingPlayback()
        playbackGeneration = UUID()
        player?.pause()
        if let themeWindow {
            themeWindow.parent?.removeChildWindow(themeWindow)
            let view = themeWindow.contentView as? DynamicThemePlayerView
            view?.onActivate = nil
            view?.onPlay = nil
            view?.onMove = nil
            view?.onHide = nil
            view?.onSwitch = nil
            view?.setRenderingActive(false)
            view?.setVideoItem(nil)
            themeWindow.close()
        }
        themeWindow = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        detachFromWorkbench()
        reopenWorkbench = nil
        isPlayingAnimation = false
        isSeeking = false
        needsInitialPlayback = true
    }

    @objc private func workbenchRestored(_ notification: Notification) {
        guard needsWorkbenchActivation else { return }
        needsWorkbenchActivation = false
        // Deminiaturization is asynchronous; request focus again after AppKit completes it.
        let generation = activationGeneration
        DispatchQueue.main.async { [weak self, weak parent = parentWindow] in
            guard let self, let parent, self.parentWindow === parent,
                  self.activationGeneration == generation, !parent.isMiniaturized,
                  !NSApplication.shared.isHidden else { return }
            NSApplication.shared.activate(ignoringOtherApps: true)
            parent.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func parentWillMiniaturize(_ notification: Notification) {
        activationGeneration = UUID()
        needsWorkbenchActivation = false
    }

    @objc private func screenParametersChanged(_ notification: Notification) {
        if let origin = themeWindow?.frame.origin { movePet(to: origin) }
    }

    @objc private func applicationWillTerminate(_ notification: Notification) { close() }

    private func animationEnded() {
        guard !isSeeking, let player, let item = player.currentItem else { return }
        let duration = CMTimeGetSeconds(item.duration)
        let position = CMTimeGetSeconds(item.currentTime())
        // A late end notification from the previous run must not pause a new click/seek run.
        guard duration.isFinite, position.isFinite, duration > 0, position >= duration - 0.01 else { return }
        isPlayingAnimation = false
        player.pause()
        // The video's end time is outside its last sample. Keep the final visible frame when polling stops.
        (themeWindow?.contentView as? DynamicThemePlayerView)?
            .setRenderingActive(false, finalTime: item.duration - CMTime(value: 1, timescale: 1000))
    }

    @objc private func parentClosed(_ notification: Notification) { detachFromWorkbench() }
}
