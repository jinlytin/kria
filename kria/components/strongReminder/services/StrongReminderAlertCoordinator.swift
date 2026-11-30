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
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing is explicitly equivalent to snoozing, never silently losing an alert.
        if let store { store.snooze(ids: store.activeIDs) }
        return false
    }
}

private struct StrongReminderAlertView: View {
    @ObservedObject var store: StrongReminderStore

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Spacer()
                ReminderRingingIcon(accent: StrongReminderStyle.accent)
                Spacer()
            }
            Text("提醒时间到了！").font(.system(size: 26, weight: .bold))
            Text("不会自动关闭；完成或稍后提醒后停止响铃。")
                .font(.system(size: 13)).foregroundStyle(.secondary)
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
                                    Label("完成", systemImage: "checkmark")
                                }
                                .buttonStyle(StrongReminderButtonStyle(tone: .green, emphasis: .prominent))
                            }
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("关闭窗口 = 稍后 5 分钟").font(.caption).foregroundStyle(.secondary)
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
            }
        }
        .padding(24).frame(width: 440, height: 500)
        .background(WorkbenchSurface(keepsActiveAppearance: true))
        .tint(StrongReminderStyle.accent)
        .environment(\.controlActiveState, .active)
    }
}
