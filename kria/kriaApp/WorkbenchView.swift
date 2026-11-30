import AppKit
import SwiftUI

public struct WorkbenchView: View {
    public init() {}

    public var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("工作台")
                                .font(.system(size: 30, weight: .bold))
                            Text("轻盈、专注的效率工具集合")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "circle.hexagongrid.fill")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.85))
                            .shadow(color: .blue.opacity(0.25), radius: 12)
                    }

                    BatchAccessFeatureView()
                    CustomsFeatureView()
                    RandomClockFeatureView()
                    StrongReminderFeatureView()
                }
                .padding(24)
                .frame(minWidth: 900, alignment: .topLeading)
            }
        }
        .frame(minWidth: 920, minHeight: 720, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkbenchSurface(keepsActiveAppearance: true))
        .environment(\.controlActiveState, .active)
        .scrollContentBackground(.hidden)
        .background(WorkbenchWindowConfigurator())
        .onAppear { StrongReminderStore.shared.start() }
    }
}

nonisolated enum WorkbenchIconMetrics {
    static let size: CGFloat = 44
    static let cornerRadius: CGFloat = 11
    static let symbolSize: CGFloat = 26
    static let shadowRadius: CGFloat = 5
}

struct WorkbenchIconTile<Content: View>: View {
    let accent: Color
    @ViewBuilder var content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let scale = side / WorkbenchIconMetrics.size
            let shape = RoundedRectangle(cornerRadius: WorkbenchIconMetrics.cornerRadius * scale)
            ZStack {
                shape.fill(LinearGradient(colors: [.white, Color(red: 0.85, green: 0.95, blue: 1)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                content(scale)
                    .accessibilityHidden(true)
            }
            .frame(width: side, height: side)
            .overlay(shape.strokeBorder(.white.opacity(0.65)))
            .shadow(color: accent.opacity(0.15), radius: WorkbenchIconMetrics.shadowRadius * scale,
                    y: 2 * scale)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

struct WorkbenchSurface: View {
    var keepsActiveAppearance = false

    var body: some View {
        ZStack {
            if keepsActiveAppearance {
                Color(nsColor: .windowBackgroundColor)
                WorkbenchActiveMaterial()
                Color(red: 0.78, green: 0.88, blue: 1.0).opacity(0.34)
            } else {
                Color(red: 0.78, green: 0.88, blue: 1.0).opacity(0.34)
                Rectangle().fill(.ultraThinMaterial)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct WorkbenchActiveMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        // Both docked panes use the same base, not two different desktop backdrops.
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = .active
    }
}

private struct WorkbenchWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = WorkbenchAttachmentView()
        view.configure = { configureWindow(for: $0) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configureWindow(for: nsView)
            (nsView as? WorkbenchAttachmentView)?.attachTheme()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? WorkbenchAttachmentView)?.themeController.close()
    }

    @MainActor
    final class WorkbenchAttachmentView: NSView {
        let themeController = DynamicThemeWindowController()
        var configure: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                configure?(self)
                attachTheme()
            }
        }

        func attachTheme() {
            if let window { themeController.attach(to: window) } else { themeController.close() }
        }
    }

    private func configureWindow(for view: NSView) {
        guard let window = view.window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = nil
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
    }
}

@MainActor
public enum KriaWorkbenchLauncher {
    private static var workbenchWindow: NSWindow?
    private static var windowDelegate: KriaWorkbenchWindowDelegate?

    public static func showWorkbenchWindow() {
        if let workbenchWindow {
            workbenchWindow.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            return
        }

        let host = NSHostingController(rootView: WorkbenchView())
        let window = NSWindow(contentViewController: host)
        window.title = "Kria"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = nil
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("KriaWorkbenchWindow")
        window.center()
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView?.superview?.wantsLayer = true
        window.contentView?.superview?.layer?.backgroundColor = NSColor.clear.cgColor

        let delegate = KriaWorkbenchWindowDelegate {
            workbenchWindow = nil
            windowDelegate = nil
        }
        window.delegate = delegate

        self.windowDelegate = delegate
        self.workbenchWindow = window

        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    public static func closeWorkbenchWindow() {
        guard let workbenchWindow else { return }
        self.workbenchWindow = nil
        windowDelegate = nil
        workbenchWindow.delegate = nil
        workbenchWindow.close()
    }
}

private final class KriaWorkbenchWindowDelegate: NSObject, NSWindowDelegate {
    private let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init()
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
