import AppKit
import SwiftUI

@MainActor
protocol StrongReminderAlertPresenting: AnyObject {
    func present(store: StrongReminderStore)
    func refresh(store: StrongReminderStore)
}

@MainActor
final class StrongReminderAlertCoordinator: NSObject, NSWindowDelegate, StrongReminderAlertPresenting {
    private(set) var window: NSWindow?
    private weak var store: StrongReminderStore?
    private let tonePlayer: any ReminderTonePlaying
    private var attentionRequest: Int?
    private var isHandlingWindowClose = false

    init(tonePlayer: (any ReminderTonePlaying)? = nil) {
        self.tonePlayer = tonePlayer ?? RandomClockReminderTonePlayer()
        super.init()
    }

    func present(store: StrongReminderStore) {
        guard !store.activeItems.isEmpty else { return }
        self.store = store
        if window == nil {
            let host = NSHostingController(rootView: StrongReminderAlertView(store: store))
            let window = NSWindow(contentViewController: host)
            window.title = "强力提醒 · 到期事项"
            window.styleMask = [.titled, .closable]
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.level = .modalPanel
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setContentSize(NSSize(width: 440, height: 500))
            window.delegate = self
            window.center()
            self.window = window
        }
        bringAlarmToFront()
        refresh(store: store)
    }

    func refresh(store: StrongReminderStore) {
        if store.activeItems.isEmpty {
            // When AppKit is already closing the window, windowWillClose owns cleanup.
            guard !isHandlingWindowClose else { return }
            tonePlayer.stopRinging()
            cancelAttentionRequest()
            window?.delegate = nil
            window?.orderOut(nil)
            window?.close()
            window = nil
            self.store = nil
            return
        }
        // A hidden or externally closed window must not swallow an active reminder.
        guard let window else {
            present(store: store)
            return
        }
        if !window.isVisible { bringAlarmToFront() }
        if store.activeItems.contains(where: { $0.strongAlert }) {
            tonePlayer.startRinging()
        } else {
            tonePlayer.stopRinging()
        }
    }

    private func bringAlarmToFront() {
        let application = NSApplication.shared
        application.unhide(nil)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        application.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        cancelAttentionRequest()
        attentionRequest = application.requestUserAttention(.criticalRequest)
    }

    private func cancelAttentionRequest() {
        if let attentionRequest {
            NSApplication.shared.cancelUserAttentionRequest(attentionRequest)
            self.attentionRequest = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        tonePlayer.stopRinging()
        cancelAttentionRequest()
        window?.delegate = nil
        window = nil
        store = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing is explicitly equivalent to snoozing, never silently losing an alert.
        isHandlingWindowClose = true
        defer { isHandlingWindowClose = false }
        guard let store else { return true }
        return store.snooze(ids: store.activeIDs)
    }
}

private struct StrongReminderAlertView: View {
    @ObservedObject var store: StrongReminderStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                ReminderRingingIcon(accent: StrongReminderStyle.accent, size: 32)
                    .frame(width: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(store.activeItems.count) 项提醒已到期")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("弹窗不会自动关闭，可完成事项或稍后再提醒。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(store.activeItems) { item in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.displayTitle).font(.system(size: 16, weight: .semibold))
                            if let dueDate = item.dueDate() {
                                Label(dueDate.formatted(.dateTime.year().month().day().hour().minute()),
                                      systemImage: "calendar.badge.clock")
                                    .font(.caption).foregroundStyle(StrongReminderStyle.accent)
                            }
                            if !item.notes.isEmpty {
                                Text(item.notes).font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            HStack {
                                Button { store.snooze(ids: [item.id]) } label: {
                                    Label("稍后 5 分钟", systemImage: "clock.arrow.circlepath")
                                }
                                .buttonStyle(StrongReminderButtonStyle(tone: .orange))
                                Spacer()
                                Button { store.setCompleted(id: item.id, completed: true) } label: {
                                    Label("标记已完成", systemImage: "checkmark")
                                }
                                .buttonStyle(StrongReminderButtonStyle(tone: .green, emphasis: .prominent))
                            }
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("关闭窗口会将全部延后 5 分钟").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    ForEach([5, 15, 30, 60], id: \.self) { minutes in
                        Button("\(minutes) 分钟后") { store.snooze(ids: store.activeIDs, minutes: minutes) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("全部稍后提醒")
                        Image(systemName: "chevron.down").imageScale(.small)
                    }
                    .modifier(StrongReminderControlSurface(tone: .orange, size: .compact))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityHint("将所有到期事项延后所选时长")
            }
        }
        .padding(24).frame(width: 440, height: 500)
        .background(WorkbenchSurface())
        .tint(StrongReminderStyle.accent)
        .environment(\.controlActiveState, .active)
    }
}
