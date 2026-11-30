import AppKit
import AVFoundation

@MainActor
private final class DynamicThemeResourceLocator: NSObject {}

@MainActor
enum DynamicThemeAsset {
    static var url: URL? {
        let bundles = [Bundle.main, Bundle(for: DynamicThemeResourceLocator.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: "workbench-character", withExtension: "mov") { return url }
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
final class DynamicThemePlayerView: NSView {
    let playerLayer = AVPlayerLayer()
    var onActivate: (() -> Void)?
    var onPlay: (() -> Void)?
    var onMove: ((NSPoint) -> Void)?
    private struct MouseInteraction {
        let screenPoint: NSPoint
        let windowOrigin: NSPoint
        let clickCount: Int
        var isDragging = false
    }
    private var interaction: MouseInteraction?
    var contentScale: CGFloat = 1
    override var isOpaque: Bool { false }

    init(player: AVPlayer) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        playerLayer.player = player
        playerLayer.backgroundColor = NSColor.clear.cgColor
        playerLayer.isOpaque = false
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("桌宠")
        setAccessibilityHelp("单击播放动画，双击唤醒工作台，按住拖动调整位置")
        toolTip = "单击播放 · 双击唤醒工作台 · 按住拖动"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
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

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds.insetBy(dx: 12 * contentScale, dy: 8 * contentScale)
        CATransaction.commit()
    }
}

// The workbench supplies initial placement and lifecycle only; component panels never control the pet.
@MainActor
final class DynamicThemeWindowController: NSObject {
    static let footprintScale: CGFloat = sqrt(0.5)
    private(set) var themeWindow: NSWindow?
    private(set) var player: AVPlayer?
    private(set) var isPlayingAnimation = false
    private weak var parentWindow: NSWindow?
    private var needsInitialPlayback = true
    private var isSeeking = false
    private var needsWorkbenchActivation = false
    private var playbackGeneration = UUID()
    private var activationGeneration = UUID()
    private var attachmentGeneration = UUID()
    private var syncing = false
    private var playbackEndObserver: NSObjectProtocol?
    private let assetURL: URL?

    convenience override init() {
        self.init(assetURL: DynamicThemeAsset.url)
    }

    init(assetURL: URL?) {
        self.assetURL = assetURL
        super.init()
    }

    func attach(to parent: NSWindow) {
        guard parentWindow !== parent else { return }
        close()
        guard let assetURL else { return }
        let item = AVPlayerItem(url: assetURL)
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
        window.ignoresMouseEvents = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = DynamicThemePlayerView(player: player)
        view.contentScale = Self.footprintScale
        view.onActivate = { [weak self] in self?.activatePet() }
        view.onPlay = { [weak self] in self?.playAnimationOnce() }
        view.onMove = { [weak self] origin in self?.movePet(to: origin) }
        window.contentView = view
        self.player = player
        themeWindow = window
        parentWindow = parent
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(geometryChanged), name: name, object: parent)
        }
        center.addObserver(self, selector: #selector(parentWillMiniaturize), name: NSWindow.willMiniaturizeNotification,
                           object: parent)
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didBecomeKeyNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: parent)
        }
        let attachment = attachmentGeneration
        playbackEndObserver = center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item,
                                                queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.attachmentGeneration == attachment else { return }
                self.animationEnded()
            }
        }
        center.addObserver(self, selector: #selector(parentClosed), name: NSWindow.willCloseNotification, object: parent)
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSApplication.didHideNotification, object: nil)
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSApplication.didUnhideNotification, object: nil)
        center.addObserver(self, selector: #selector(geometryChanged), name: NSApplication.didChangeScreenParametersNotification,
                           object: nil)
        syncFrame()
        refreshVisibility()
    }

    private var sidebarWidth: CGFloat {
        guard let screen = parentWindow?.screen?.visibleFrame else { return 440 }
        return min(440, max(360, screen.width - 920))
    }

    private func syncFrame() {
        guard !syncing, let parentWindow, let themeWindow else { return }
        syncing = true
        defer { syncing = false }
        // After initial placement, parent geometry changes must not move or resize the pet.
        if themeWindow.frame.width > 0 && themeWindow.frame.height > 0 {
            let frame = Self.constrainedDesktopFrame(themeWindow.frame,
                                                     visibleFrames: NSScreen.screens.map(\.visibleFrame))
            if themeWindow.frame != frame { themeWindow.setFrame(frame, display: true) }
            return
        }
        let scale = Self.footprintScale
        // NSWindow aligns its frame to desktop points; round explicitly to avoid fractional drift.
        let width = (sidebarWidth * scale).rounded()
        let height = (parentWindow.frame.height * scale).rounded()
        var frame = NSRect(x: parentWindow.frame.maxX, y: parentWindow.frame.minY, width: width, height: height)
        if let screen = parentWindow.screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, screen.minX), max(screen.minX, screen.maxX - width))
            frame.origin.y = min(max(frame.minY, screen.minY), max(screen.minY, screen.maxY - height))
        }
        if themeWindow.frame != frame { themeWindow.setFrame(frame, display: true) }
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

    private var shouldShowPet: Bool {
        guard let parentWindow else { return false }
        return !NSApplication.shared.isHidden
            && (parentWindow.isMiniaturized || parentWindow.isVisible)
    }

    private func refreshVisibility() {
        guard let themeWindow else { return }
        if shouldShowPet {
            if !themeWindow.isVisible { themeWindow.orderFront(nil) }
            if needsInitialPlayback {
                needsInitialPlayback = false
                isPlayingAnimation = true
            }
            if isPlayingAnimation && !isSeeking && player?.rate == 0 { player?.play() }
        } else {
            player?.pause()
            if themeWindow.isVisible { themeWindow.orderOut(nil) }
        }
    }

    // Only a double click (or explicit accessibility activation) wakes the workbench.
    func activatePet() {
        guard let parentWindow else { return }
        NSApplication.shared.unhide(nil)
        needsWorkbenchActivation = needsWorkbenchActivation || parentWindow.isMiniaturized
        if parentWindow.isMiniaturized { parentWindow.deminiaturize(nil) }
        NSApplication.shared.activate(ignoringOtherApps: true)
        parentWindow.makeKeyAndOrderFront(nil)
        playAnimationOnce()
    }

    // A single click replays without activating the app or restoring a minimized window.
    func playAnimationOnce() {
        guard let player else { return }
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
        syncFrame()
        refreshVisibility()
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        playbackEndObserver = nil
        playbackGeneration = UUID()
        activationGeneration = UUID()
        attachmentGeneration = UUID()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        if let themeWindow {
            themeWindow.parent?.removeChildWindow(themeWindow)
            let view = themeWindow.contentView as? DynamicThemePlayerView
            view?.onActivate = nil
            view?.onPlay = nil
            view?.onMove = nil
            view?.playerLayer.player = nil
            themeWindow.close()
        }
        themeWindow = nil
        player = nil
        parentWindow = nil
        isPlayingAnimation = false
        isSeeking = false
        needsWorkbenchActivation = false
        needsInitialPlayback = true
    }

    @objc private func geometryChanged(_ notification: Notification) {
        syncFrame()
        refreshVisibility()
        if notification.name == NSWindow.didDeminiaturizeNotification && needsWorkbenchActivation {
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
    }

    @objc private func parentWillMiniaturize(_ notification: Notification) {
        activationGeneration = UUID()
        needsWorkbenchActivation = false
    }

    @objc private func visibilityChanged(_ notification: Notification) {
        if notification.name == NSApplication.didHideNotification {
            activationGeneration = UUID()
            needsWorkbenchActivation = false
        }
        refreshVisibility()
    }

    private func animationEnded() {
        guard !isSeeking, let player, let item = player.currentItem else { return }
        let duration = CMTimeGetSeconds(item.duration)
        let position = CMTimeGetSeconds(item.currentTime())
        // A late end notification from the previous run must not pause a new click/seek run.
        guard duration.isFinite, position.isFinite, duration > 0, position >= duration - 0.01 else { return }
        isPlayingAnimation = false
        player.pause()
    }

    @objc private func parentClosed(_ notification: Notification) { close() }
}
