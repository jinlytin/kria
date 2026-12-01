import AppKit
import SwiftUI

public struct WorkbenchView: View {
    @ObservedObject private var desktopPet: DynamicThemeWindowController
    @State private var isPaletteOpen = false
    private let reopenWorkbench: () -> Void

    public init() {
        self.init(desktopPet: .shared, reopenWorkbench: KriaWorkbenchLauncher.showWorkbenchWindow)
    }

    init(desktopPet: DynamicThemeWindowController, reopenWorkbench: @escaping () -> Void = {}) {
        self.desktopPet = desktopPet
        self.reopenWorkbench = reopenWorkbench
    }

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
                        Button { isPaletteOpen.toggle() } label: {
                            WorkbenchPaletteGlyph()
                                .frame(width: WorkbenchPaletteLayout.triggerSize, height: WorkbenchPaletteLayout.triggerSize)
                                .background(Color.white.opacity(isPaletteOpen ? 0.28 : 0), in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(WorkbenchPalette.name)
                        .help(WorkbenchPalette.name)
                    }
                    .frame(minHeight: WorkbenchPaletteLayout.menuSize.height, alignment: .top)
                    .anchorPreference(key: WorkbenchPaletteAnchor.self, value: .bounds) { $0 }

                    BatchAccessFeatureView()
                    CustomsFeatureView()
                    RandomClockFeatureView()
                    StrongReminderFeatureView()
                }
                .padding(24)
                .frame(minWidth: 900, alignment: .topLeading)
            }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, _ in
                isPaletteOpen = false
            }
        }
        .frame(minWidth: 920, minHeight: 720, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkbenchSurface(keepsActiveAppearance: true))
        .environment(\.controlActiveState, .active)
        .scrollContentBackground(.hidden)
        .background(WorkbenchWindowConfigurator(desktopPet: desktopPet, reopenWorkbench: reopenWorkbench))
        .overlayPreferenceValue(WorkbenchPaletteAnchor.self) { anchor in
            if isPaletteOpen, let anchor {
                GeometryReader { geometry in
                    let menu = WorkbenchPaletteLayout.menuFrame(in: geometry[anchor])
                    Rectangle().fill(.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { isPaletteOpen = false }
                        .accessibilityHidden(true)
                    WorkbenchPalette(petToggleTitle: desktopPet.toggleTitle, isPetEnabled: desktopPet.isPetEnabled) {
                        desktopPet.setPetEnabled(!desktopPet.isPetEnabled)
                        isPaletteOpen = false
                    }
                    .position(x: menu.midX, y: menu.midY)
                }
            }
        }
        .onExitCommand { isPaletteOpen = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            isPaletteOpen = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            isPaletteOpen = false
        }
        .onAppear { StrongReminderStore.shared.start() }
    }
}

private enum WorkbenchPaletteAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

nonisolated enum WorkbenchPaletteLayout {
    static let tileWidth: CGFloat = 36
    static let menuGap: CGFloat = 5
    static let menuSize = size(tileWidth: tileWidth, gap: menuGap)
    static let triggerSize: CGFloat = 38
    static let triggerGap: CGFloat = 10

    static func menuFrame(in header: CGRect) -> CGRect {
        CGRect(x: header.maxX - triggerSize - triggerGap - menuSize.width,
               y: header.minY,
               width: menuSize.width, height: menuSize.height)
    }

    enum Slot: CaseIterable, Hashable {
        case center, left, upperLeft, upperRight, desktopPet, lowerRight, lowerLeft

        func offset(pitch: CGFloat) -> CGSize {
            let row = pitch * sqrt(3) / 2
            switch self {
            case .center: return .zero
            case .left: return CGSize(width: -pitch, height: 0)
            case .upperLeft: return CGSize(width: -pitch / 2, height: -row)
            case .upperRight: return CGSize(width: pitch / 2, height: -row)
            case .desktopPet: return CGSize(width: pitch, height: 0)
            case .lowerRight: return CGSize(width: pitch / 2, height: row)
            case .lowerLeft: return CGSize(width: -pitch / 2, height: row)
            }
        }
    }

    static func hexagonSize(width: CGFloat) -> CGSize {
        CGSize(width: width, height: width * 2 / sqrt(3))
    }

    static func size(tileWidth: CGFloat, gap: CGFloat) -> CGSize {
        let pitch = tileWidth + gap
        return CGSize(width: tileWidth + 2 * pitch, height: hexagonSize(width: tileWidth).height + sqrt(3) * pitch)
    }
}

private struct WorkbenchPaletteCluster<Content: View>: View {
    let tileWidth: CGFloat
    let gap: CGFloat
    @ViewBuilder var content: (WorkbenchPaletteLayout.Slot) -> Content

    var body: some View {
        let tileSize = WorkbenchPaletteLayout.hexagonSize(width: tileWidth)
        let size = WorkbenchPaletteLayout.size(tileWidth: tileWidth, gap: gap)
        ZStack {
            ForEach(WorkbenchPaletteLayout.Slot.allCases, id: \.self) { slot in
                let offset = slot.offset(pitch: tileWidth + gap)
                content(slot)
                    .frame(width: tileSize.width, height: tileSize.height)
                    .position(x: size.width / 2 + offset.width, y: size.height / 2 + offset.height)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

private struct WorkbenchPaletteGlyph: View {
    var body: some View {
        WorkbenchPaletteCluster(tileWidth: 8.5, gap: 1.2) { _ in
            WorkbenchPaletteHexagon().fill(.white.opacity(0.9))
        }
        .shadow(color: .blue.opacity(0.28), radius: 8, y: 2)
        .accessibilityHidden(true)
    }
}

struct WorkbenchPalette: View {
    static let name = "调色盘"
    let petToggleTitle: String
    let isPetEnabled: Bool
    let onSelect: () -> Void

    var body: some View {
        WorkbenchPaletteCluster(tileWidth: WorkbenchPaletteLayout.tileWidth, gap: WorkbenchPaletteLayout.menuGap) { slot in
            if slot == .desktopPet {
                WorkbenchPaletteTile(tint: tint(for: slot), symbol: isPetEnabled ? "eye.slash" : "eye", action: onSelect)
                    .accessibilityLabel(petToggleTitle)
                    .help(petToggleTitle)
            } else {
                WorkbenchPaletteTile(tint: tint(for: slot))
                    .focusable(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.name)
    }

    private func tint(for slot: WorkbenchPaletteLayout.Slot) -> Color {
        switch slot {
        case .center:     Color(red: 0.91, green: 0.94, blue: 0.98) // 珠白
        case .left:       Color(red: 1.00, green: 0.84, blue: 0.47) // 奶油黄
        case .upperLeft:  Color(red: 0.51, green: 0.72, blue: 0.96) // 雾蓝
        case .upperRight: Color(red: 0.48, green: 0.81, blue: 0.68) // 薄荷绿
        case .desktopPet: Color(red: 0.70, green: 0.63, blue: 0.92) // 浅紫
        case .lowerRight: Color(red: 0.96, green: 0.65, blue: 0.76) // 樱粉
        case .lowerLeft:  Color(red: 0.99, green: 0.72, blue: 0.52) // 蜜桃橙
        }
    }
}

struct WorkbenchPaletteHexagon: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width / sqrt(3), rect.height / 2)
        guard radius > 0 else { return Path() }

        let halfWidth = radius * sqrt(3) / 2
        let x = rect.midX
        let y = rect.midY
        let vertices = [
            CGPoint(x: x, y: y - radius),
            CGPoint(x: x + halfWidth, y: y - radius / 2),
            CGPoint(x: x + halfWidth, y: y + radius / 2),
            CGPoint(x: x, y: y + radius),
            CGPoint(x: x - halfWidth, y: y + radius / 2),
            CGPoint(x: x - halfWidth, y: y - radius / 2)
        ]
        let cornerRadius = radius * 0.16
        var path = Path()
        // Start on an edge so the closing segment matches the first tangent.
        path.move(to: CGPoint(x: x - halfWidth / 2, y: y - radius * 0.75))
        for (index, vertex) in vertices.enumerated() {
            path.addArc(tangent1End: vertex, tangent2End: vertices[(index + 1) % vertices.count], radius: cornerRadius)
        }
        path.closeSubpath()
        return path
    }
}

private struct WorkbenchPaletteTile: View {
    let tint: Color
    var symbol: String?
    var action: (() -> Void)?
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = WorkbenchPaletteHexagon()
        let size = WorkbenchPaletteLayout.hexagonSize(width: WorkbenchPaletteLayout.tileWidth)
        Button { action?() } label: {
            shape.fill(tint)
                .shadow(color: tint.opacity(isHovered ? 0.65 : 0.34), radius: isHovered ? 7 : 4)
                .overlay {
                    shape.fill(LinearGradient(colors: [.white.opacity(isHovered ? 0.68 : 0.52),
                                                       .white.opacity(isHovered ? 0.32 : 0.15)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .overlay {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(red: 0.26, green: 0.20, blue: 0.46))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                isHovered = shape.path(in: CGRect(origin: .zero, size: size)).contains(location)
            case .ended:
                isHovered = false
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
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
    let desktopPet: DynamicThemeWindowController
    let reopenWorkbench: () -> Void

    func makeNSView(context: Context) -> WorkbenchAttachmentView {
        let view = WorkbenchAttachmentView()
        view.configure = { window in
            configureWindow(window)
            desktopPet.attach(to: window, reopenWorkbench: reopenWorkbench)
        }
        return view
    }

    func updateNSView(_ nsView: WorkbenchAttachmentView, context: Context) {}

    @MainActor
    final class WorkbenchAttachmentView: NSView {
        var configure: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window else { return }
                configure?(window)
            }
        }
    }

    private func configureWindow(_ window: NSWindow) {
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
