import AppKit
import AVFoundation

extension Notification.Name {
    static let strongReminderVisibilityChanged = Notification.Name("KriaStrongReminderVisibilityChanged")
}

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
private final class DynamicThemeWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DynamicThemePlayerView: NSView {
    let playerLayer = AVPlayerLayer()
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
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds.insetBy(dx: 12, dy: 8)
        CATransaction.commit()
    }
}

// A decorative child window, not a floating desktop pet. It never takes focus or mouse input.
@MainActor
final class DynamicThemeWindowController: NSObject {
    private(set) var themeWindow: NSWindow?
    private(set) var player: AVQueuePlayer?
    private(set) var isCoveredByReminder = false
    private weak var parentWindow: NSWindow?
    private var looper: AVPlayerLooper?
    private var syncing = false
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
        let player = AVQueuePlayer()
        player.isMuted = true
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: assetURL))
        let window = DynamicThemeWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.title = "动态主题"
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isMovable = false
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.contentView = DynamicThemePlayerView(player: player)
        self.player = player
        self.looper = looper
        themeWindow = window
        parentWindow = parent
        isCoveredByReminder = StrongReminderWindowLauncher.shared.isShowing(attachedTo: parent)
        // Reserve the same sidebar footprint as the reminder, without altering workbench size.
        if let screen = parent.screen?.visibleFrame, !parent.styleMask.contains(.fullScreen) {
            let fitted = StrongReminderDockLayout.fittedParent(parent.frame, in: screen, childWidth: sidebarWidth)
            if fitted != parent.frame { parent.setFrame(fitted, display: true) }
        }
        // Above the workbench even when the screen edge clamps the sidebar inward.
        // The reminder still wins by explicitly hiding this decorative window.
        parent.addChildWindow(window, ordered: .above)
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(geometryChanged), name: name, object: parent)
        }
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didBecomeKeyNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: parent)
        }
        center.addObserver(self, selector: #selector(reminderChanged), name: .strongReminderVisibilityChanged, object: parent)
        center.addObserver(self, selector: #selector(parentClosed), name: NSWindow.willCloseNotification, object: parent)
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSApplication.didHideNotification, object: nil)
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSApplication.didUnhideNotification, object: nil)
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
        let frame: NSRect
        if let screen = parentWindow.screen?.visibleFrame {
            frame = StrongReminderDockLayout.visibleChildFrame(beside: parentWindow.frame, in: screen, width: sidebarWidth)
        } else {
            frame = StrongReminderDockLayout.childFrame(beside: parentWindow.frame, width: sidebarWidth)
        }
        if themeWindow.frame != frame { themeWindow.setFrame(frame, display: true) }
    }

    private func refreshVisibility() {
        guard let parentWindow, let themeWindow else { return }
        let visible = parentWindow.isVisible && !parentWindow.isMiniaturized && !NSApplication.shared.isHidden
            && !isCoveredByReminder
        if visible {
            // AppKit can detach a child on orderOut; reattach when restoring it.
            if themeWindow.parent !== parentWindow { parentWindow.addChildWindow(themeWindow, ordered: .above) }
            if !themeWindow.isVisible { themeWindow.orderFront(nil) }
            // Occlusion flags may not become visible for borderless alpha-only child windows.
            // Explicit workbench/reminder state is the authority for automatic playback.
            if player?.rate == 0 { player?.play() }
        } else {
            player?.pause()
            if themeWindow.isVisible { themeWindow.orderOut(nil) }
        }
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        player?.pause()
        looper?.disableLooping()
        player?.removeAllItems()
        if let themeWindow {
            parentWindow?.removeChildWindow(themeWindow)
            (themeWindow.contentView as? DynamicThemePlayerView)?.playerLayer.player = nil
            themeWindow.close()
        }
        themeWindow = nil
        player = nil
        looper = nil
        parentWindow = nil
        isCoveredByReminder = false
    }

    @objc private func geometryChanged(_ notification: Notification) {
        syncFrame()
        refreshVisibility()
    }

    @objc private func visibilityChanged(_ notification: Notification) { refreshVisibility() }

    @objc private func reminderChanged(_ notification: Notification) {
        isCoveredByReminder = notification.userInfo?["isVisible"] as? Bool ?? false
        syncFrame()
        refreshVisibility()
    }

    @objc private func parentClosed(_ notification: Notification) { close() }
}
