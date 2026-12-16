import AppKit
import SwiftUI

struct CustomsFeatureView: View {
    var body: some View {
        WorkbenchToolCard(title: WorkbenchSkill.customs.title, summary: "查看设备的请求与响应，检查请求头改写。",
                          subtitle: "网络代理 · 实时抓包 · Header 改写") {
            CustomsWorkbenchIcon()
        } details: {
            EmptyView()
        } action: {
            Button("打开抓包") { CustomsWindowLauncher.showWindow() }
                .modifier(WorkbenchActionStyle(tone: .customs))
                .accessibilityLabel("打开抓包代理工作区")
        }
    }
}

struct CustomsWorkbenchIcon: View {
    var body: some View {
        WorkbenchIconTile(tone: .customs) { _, accent in
            Canvas { context, size in
                let scale = min(size.width, size.height) / 256
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: scale, y: -scale)
                var shield = Path()
                shield.move(to: CGPoint(x: 128, y: 198))
                shield.addLine(to: CGPoint(x: 187, y: 175))
                shield.addLine(to: CGPoint(x: 187, y: 116))
                shield.addQuadCurve(to: CGPoint(x: 128, y: 58), control: CGPoint(x: 187, y: 77))
                shield.addQuadCurve(to: CGPoint(x: 69, y: 116), control: CGPoint(x: 69, y: 77))
                shield.addLine(to: CGPoint(x: 69, y: 175))
                shield.closeSubpath()
                context.stroke(shield, with: .color(accent), lineWidth: 9)
                for (y, direction) in [(148.0, 1.0), (114.0, -1.0)] {
                    let start = direction > 0 ? 97.0 : 159.0
                    let end = direction > 0 ? 159.0 : 97.0
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: start, y: y))
                    arrow.addLine(to: CGPoint(x: end, y: y))
                    arrow.move(to: CGPoint(x: end - direction * 13, y: y + 12))
                    arrow.addLine(to: CGPoint(x: end, y: y))
                    arrow.addLine(to: CGPoint(x: end - direction * 13, y: y - 12))
                    context.stroke(arrow, with: .color(accent),
                                   style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

@MainActor
enum CustomsWindowLauncher {
    private static var launching = false
    private static var window: NSWindow?
    private static var delegate: CustomsWindowDelegate?
    private static var viewModel: CustomsViewModel?

    static func showWindow() {
        guard !launching else { return }
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KriaCustoms.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else {
            showError("工作台内缺少海关组件，请重新编译或安装完整的 KriaWorkbench.app。"); return
        }
        launching = true
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = false; config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            Task { @MainActor in
                launching = false
                if let error { showError(error.localizedDescription) }
            }
        }
    }
    private static func showError(_ message: String) {
        let alert = NSAlert(); alert.messageText = "无法打开抓包代理"; alert.informativeText = message
        alert.alertStyle = .warning; alert.addButton(withTitle: "好"); alert.runModal()
    }
    static func showLocalWindow() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil); NSApplication.shared.activate(ignoringOtherApps: true); return
        }
        let model = CustomsViewModel()
        let host = NSHostingController(rootView: CustomsWorkspaceView(vm: model))
        let window = NSWindow(contentViewController: host)
        window.title = "海关 · 抓包代理"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("KriaCustomsWorkspaceWindow")
        window.minSize = NSSize(width: 1120, height: 780)
        window.setContentSize(NSSize(width: 1440, height: 920))
        window.center()
        let delegate = CustomsWindowDelegate()
        window.delegate = delegate
        self.delegate = delegate; self.window = window; self.viewModel = model
        window.makeKeyAndOrderFront(nil); NSApplication.shared.activate(ignoringOtherApps: true)
    }
    static func requestQuit() -> Bool {
        viewModel?.requestShutdown { CustomsProxyDisconnectAlert.confirm($0, quitting: true) } ?? true
    }

    static func shutdown() { viewModel?.shutdown() }
}

@MainActor
enum CustomsProxyDisconnectAlert {
    static let recovery = "请先到「系统设置 → 网络 → 当前网络 → 详细信息 → 代理」，关闭为海关开启的代理或恢复原配置。手机等设备也要恢复原来的 Wi-Fi 代理配置。"

    static func confirm(_ match: CustomsSystemProxyMatch, quitting: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = quitting ? "退出海关可能导致无法联网" : "停止代理可能导致无法联网"
        alert.informativeText = "macOS 的 \(match.protocols) 代理仍指向本机的 \(match.port) 端口。\(recovery) 海关不会修改系统设置。"
        alert.addButton(withTitle: "保持代理运行")
        let force = alert.addButton(withTitle: quitting ? "仍然退出" : "仍然停止")
        force.keyEquivalent = ""
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@MainActor
private final class CustomsWindowDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { CustomsWindowLauncher.requestQuit() }
    func windowWillClose(_ notification: Notification) { NSApplication.shared.terminate(nil) }
}

#if CUSTOMS_APP
@MainActor
final class CustomsApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        NSApplication.shared.applicationIconImage = CustomsIcon.image
        CustomsWindowLauncher.showLocalWindow()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        CustomsWindowLauncher.showLocalWindow(); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        CustomsWindowLauncher.requestQuit() ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { CustomsWindowLauncher.shutdown() }
    private func installMenu() {
        let menu = NSMenu()
        let app = NSMenuItem(); let appMenu = NSMenu(title: "Kria 海关")
        appMenu.addItem(withTitle: "隐藏海关", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出海关", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = appMenu; menu.addItem(app)
        let edit = NSMenuItem(); let editMenu = NSMenu(title: "编辑")
        for (title, action, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"),
                                     ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        edit.submenu = editMenu; menu.addItem(edit)
        let item = NSMenuItem(); let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        item.submenu = windowMenu; menu.addItem(item)
        NSApplication.shared.mainMenu = menu; NSApplication.shared.windowsMenu = windowMenu
    }
}
#endif
