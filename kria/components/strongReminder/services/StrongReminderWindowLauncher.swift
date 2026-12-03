import AppKit
import Combine
import SwiftUI

nonisolated enum StrongReminderDockLayout {
    static func childFrame(beside parent: NSRect, width: CGFloat = 440) -> NSRect {
        NSRect(x: parent.maxX, y: parent.minY, width: width, height: parent.height)
    }

    static func fittedParent(_ parent: NSRect, in screen: NSRect, childWidth: CGFloat) -> NSRect {
        guard screen.width >= 920 + childWidth else { return parent }
        var frame = parent
        frame.size.width = min(parent.width, screen.width - childWidth)
        frame.origin.x = min(max(parent.minX, screen.minX), screen.maxX - frame.width - childWidth)
        return frame
    }

    static func visibleChildFrame(beside parent: NSRect, in screen: NSRect, width: CGFloat) -> NSRect {
        var frame = childFrame(beside: parent, width: width)
        // Tiny displays/full screen cannot fit both panes. Keep the editor visible on the right.
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - width)
        return frame
    }
}

@MainActor
final class StrongReminderDetailsSession: ObservableObject {
    @Published private(set) var selectedID: UUID?
    @Published private(set) var entry: StrongReminderScheduleEntry?
    @Published var draft = StrongReminderItem()
    @Published var editorWidth: CGFloat = 440
    @Published var usesInlineDetails = false
    private var original: StrongReminderItem?
    private let store: StrongReminderStore

    init(store: StrongReminderStore) { self.store = store }

    func select(_ item: StrongReminderItem, entry: StrongReminderScheduleEntry? = nil) {
        if selectedID != item.id {
            commit()
            original = item
            draft = item
            selectedID = item.id
        }
        self.entry = entry
        if entry != nil {
            if !draft.hasDate { draft.date = Date().addingTimeInterval(3600) }
            draft.hasDate = true
            if entry == .time { draft.hasTime = true }
        }
    }

    func close() {
        commit()
        selectedID = nil
        entry = nil
        original = nil
    }

    private func commit() {
        guard let original, let id = selectedID, var latest = store.item(id: id) else { return }
        // A newer edit in the list wins a conflict; merge only fields unchanged since opening.
        func merge<Value: Equatable>(_ keyPath: WritableKeyPath<StrongReminderItem, Value>) {
            if draft[keyPath: keyPath] != original[keyPath: keyPath] &&
                latest[keyPath: keyPath] == original[keyPath: keyPath] {
                latest[keyPath: keyPath] = draft[keyPath: keyPath]
            }
        }
        merge(\.title)
        merge(\.notes)
        merge(\.priority)
        merge(\.isFlagged)
        merge(\.strongAlert)
        merge(\.repetition)
        let scheduleEdited = draft.date != original.date || draft.hasDate != original.hasDate || draft.hasTime != original.hasTime
        let scheduleUnchanged = latest.date == original.date && latest.hasDate == original.hasDate && latest.hasTime == original.hasTime
        if scheduleEdited && scheduleUnchanged {
            latest.date = draft.date
            latest.hasDate = draft.hasDate
            latest.hasTime = draft.hasDate && draft.hasTime
            let concurrentSnooze = latest.snoozedUntil != original.snoozedUntil ? latest.snoozedUntil : nil
            latest.snoozedUntil = nil
            latest.recurrenceAnchor = nil
            if !draft.hasDate { latest.repetition = .never }
            if latest.hasDate && latest.hasTime { latest.setReminderDateTime(draft.date) }
            if latest.hasDate { latest.snoozedUntil = concurrentSnooze }
        }
        if latest != store.item(id: id) { store.update(latest) }
    }
}

nonisolated enum StrongReminderDetailsLayout {
    static let width: CGFloat = 350
    static let pointerWidth: CGFloat = 10
    static let pointerHeight: CGFloat = 18

    static func usesInlineDetails(parent: NSRect, in screen: NSRect, editorWidth: CGFloat,
                                  isFullScreen: Bool) -> Bool {
        isFullScreen || parent.width + editorWidth + width > screen.width
    }

    static func detailsFrame(beside editor: NSRect) -> NSRect {
        NSRect(x: editor.maxX, y: editor.minY, width: width, height: editor.height)
    }

    static func fittedParent(_ parent: NSRect, in screen: NSRect, editorWidth: CGFloat) -> NSRect {
        var frame = parent
        // Use inline details instead of moving the workbench past the visible screen.
        guard !usesInlineDetails(parent: parent, in: screen, editorWidth: editorWidth, isFullScreen: false) else {
            return frame
        }
        frame.origin.x = min(max(parent.minX, screen.minX), screen.maxX - parent.width - editorWidth - width)
        return frame
    }

    static func pointerY(source: CGRect, visibleList: CGRect, height: CGFloat) -> CGFloat? {
        let visibleSource = source.intersection(visibleList)
        guard !visibleSource.isNull, visibleSource.width > 0, visibleSource.height > 0 else { return nil }
        let inset = min(pointerHeight / 2, visibleList.height / 2)
        let y = min(max(source.midY, visibleList.minY + inset), visibleList.maxY - inset)
        return pointerY(sourceY: y, height: height)
    }

    static func pointerY(sourceY: CGFloat, height: CGFloat) -> CGFloat {
        let inset = min(24, height / 2)
        return min(max(sourceY, inset), max(inset, height - inset))
    }
}

@MainActor
private final class StrongReminderDockedWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    // Keep the workbench as the main window while the sidebar accepts keyboard input.
    override var canBecomeMain: Bool { false }
    var onRequestClose: (() -> Void)?
    override func performClose(_ sender: Any?) {
        if let onRequestClose { onRequestClose() } else { close() }
    }
}

@MainActor
final class StrongReminderWindowLauncher: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = StrongReminderWindowLauncher()
    @Published private(set) var editorWindow: NSWindow?
    private weak var workbenchWindow: NSWindow?
    private var originalParentShadow: Bool?
    private let store: StrongReminderStore
    let detailsSession: StrongReminderDetailsSession
    private var editorWidth: CGFloat = 440
    private var syncing = false
    private var splitPosition: (originalX: CGFloat, fittedX: CGFloat)?

    init(store: StrongReminderStore? = nil) {
        let store = store ?? .shared
        self.store = store
        detailsSession = StrongReminderDetailsSession(store: store)
        super.init()
    }

    func isShowing(attachedTo parent: NSWindow) -> Bool {
        workbenchWindow === parent && editorWindow != nil
    }

    func buttonTitle(attachedTo parent: NSWindow?) -> String {
        guard let parent else { return "查看提醒" }
        return isShowing(attachedTo: parent) ? "收起提醒" : "查看提醒"
    }

    func toggleWindow(attachedTo parent: NSWindow) {
        if isShowing(attachedTo: parent) {
            // Collapse the entire editor, even when its details pane is open.
            closeWindow()
        } else {
            showWindow(attachedTo: parent)
        }
    }

    func showWindow(attachedTo parent: NSWindow) {
        // Scheduling already starts at app launch; this is only an idempotent fallback.
        store.start()
        if editorWindow == nil {
            let host = NSHostingController(rootView: StrongReminderEditorView(store: store,
                detailsSession: detailsSession, onClose: { [weak self] in self?.requestClose() },
                onDetailsChanged: { [weak self] in self?.syncFrame() }))
            let window = StrongReminderDockedWindow(contentRect: .zero, styleMask: .borderless,
                                                    backing: .buffered, defer: false)
            window.onRequestClose = { [weak self] in self?.requestClose() }
            window.contentViewController = host
            window.title = "强力提醒"
            // A docked editing pane is not a second floating card/titlebar.
            window.hasShadow = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView?.wantsLayer = true
            window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
            window.isMovable = false
            window.collectionBehavior = [.fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            window.delegate = self
            editorWindow = window
        }
        guard let editorWindow else { return }
        if workbenchWindow !== parent {
            // Reattaching an existing editor also changes each workbench's button state.
            objectWillChange.send()
            syncing = true
            restorePositionAfterDetails()
            syncing = false
        }
        detach()
        workbenchWindow = parent
        originalParentShadow = parent.hasShadow
        parent.hasShadow = false
        if parent.isMiniaturized { parent.deminiaturize(nil) }
        syncFrame()
        parent.addChildWindow(editorWindow, ordered: .above)
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didChangeScreenNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(parentGeometryChanged), name: name, object: parent)
        }
        center.addObserver(self, selector: #selector(parentClosed), name: NSWindow.willCloseNotification, object: parent)
        center.addObserver(self, selector: #selector(parentMiniaturized), name: NSWindow.didMiniaturizeNotification, object: parent)
        parent.makeKeyAndOrderFront(nil)
        editorWindow.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func closeWindow() {
        editorWindow?.close()
    }

    private func requestClose() {
        if detailsSession.selectedID != nil {
            detailsSession.close()
            syncFrame()
        } else {
            closeWindow()
        }
    }

    private func detach() {
        if let workbenchWindow {
            NotificationCenter.default.removeObserver(self, name: nil, object: workbenchWindow)
            if let editorWindow { workbenchWindow.removeChildWindow(editorWindow) }
            if let originalParentShadow { workbenchWindow.hasShadow = originalParentShadow }
        }
        originalParentShadow = nil
        workbenchWindow = nil
    }

    private func syncFrame() {
        guard !syncing, let workbenchWindow, let editorWindow else { return }
        syncing = true
        defer { syncing = false }
        let isFullScreen = workbenchWindow.styleMask.contains(.fullScreen)
        let visibleFrame = workbenchWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        if let visibleFrame {
            editorWidth = min(440, max(360, visibleFrame.width - 920), visibleFrame.width)
        }
        if detailsSession.editorWidth != editorWidth { detailsSession.editorWidth = editorWidth }
        let inline = visibleFrame.map {
            StrongReminderDetailsLayout.usesInlineDetails(parent: workbenchWindow.frame, in: $0,
                                                          editorWidth: editorWidth, isFullScreen: isFullScreen)
        } ?? true
        if detailsSession.usesInlineDetails != inline { detailsSession.usesInlineDetails = inline }
        let showsSplitDetails = detailsSession.selectedID != nil && !inline
        if !showsSplitDetails { restorePositionAfterDetails() }
        var frame = StrongReminderDockLayout.childFrame(beside: workbenchWindow.frame, width: editorWidth)
        if let visibleFrame {
            if showsSplitDetails {
                let current = workbenchWindow.frame
                let fitted = StrongReminderDetailsLayout.fittedParent(current, in: visibleFrame, editorWidth: editorWidth)
                if let position = splitPosition, abs(current.minX - position.fittedX) > 1 {
                    // Preserve an explicit move instead of snapping back to the original position.
                    splitPosition = (current.minX, fitted.minX)
                } else {
                    splitPosition = (splitPosition?.originalX ?? current.minX, fitted.minX)
                }
                if fitted != current { workbenchWindow.setFrame(fitted, display: true) }
                frame = StrongReminderDockLayout.childFrame(beside: workbenchWindow.frame, width: editorWidth)
                frame = frame.union(StrongReminderDetailsLayout.detailsFrame(beside: frame))
            } else {
                if detailsSession.selectedID == nil && !isFullScreen {
                    let fitted = StrongReminderDockLayout.fittedParent(workbenchWindow.frame, in: visibleFrame,
                                                                      childWidth: editorWidth)
                    if fitted != workbenchWindow.frame { workbenchWindow.setFrame(fitted, display: true) }
                }
                frame = StrongReminderDockLayout.visibleChildFrame(beside: workbenchWindow.frame, in: visibleFrame,
                                                                    width: editorWidth)
            }
        }
        if editorWindow.frame != frame { editorWindow.setFrame(frame, display: true) }
    }

    private func restorePositionAfterDetails() {
        let position = splitPosition
        splitPosition = nil
        guard let position, let parent = workbenchWindow, let screen = parent.screen,
              !parent.styleMask.contains(.fullScreen), abs(parent.frame.minX - position.fittedX) <= 1 else { return }
        let visible = screen.visibleFrame
        var restored = parent.frame
        restored.origin.x = max(visible.minX, min(position.originalX, visible.maxX - restored.width))
        if restored != parent.frame { parent.setFrame(restored, display: true) }
    }

    @objc private func parentGeometryChanged(_ notification: Notification) {
        syncFrame()
        if workbenchWindow?.isMiniaturized == false { editorWindow?.orderFront(nil) }
    }

    @objc private func parentMiniaturized(_ notification: Notification) {
        editorWindow?.orderOut(nil)
    }

    @objc private func parentClosed(_ notification: Notification) {
        editorWindow?.close()
    }

    func windowWillClose(_ notification: Notification) {
        syncing = true
        defer { syncing = false }
        detailsSession.close()
        restorePositionAfterDetails()
        detach()
        editorWindow?.delegate = nil
        editorWindow = nil
    }
}
