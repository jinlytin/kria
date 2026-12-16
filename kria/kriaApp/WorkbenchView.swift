import AppKit
import Combine
import SwiftUI

public struct WorkbenchView: View {
    @ObservedObject private var desktopPet: DynamicThemeWindowController
    @AppStorage(WorkbenchTheme.storageKey) private var theme = WorkbenchTheme.none
    @State private var paletteState = PaletteState.closed
    @AppStorage(ReminderAssistant.enabledKey) private var assistantEnabled = true
    @ObservedObject private var modelSettings = WorkbenchModelSettings.shared
    @StateObject private var assistantSession: ReminderAssistantSession
    @StateObject private var windowReference: AssistantWindowReference
    @State private var showsSettings = false
    @State private var reminderUnavailable = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let reopenWorkbench: () -> Void

    private enum PaletteState { case closed, palette, themes }

    public init() {
        self.init(desktopPet: .shared, reopenWorkbench: KriaWorkbenchLauncher.showWorkbenchWindow)
    }

    init(desktopPet: DynamicThemeWindowController, reopenWorkbench: @escaping () -> Void = {}) {
        self.desktopPet = desktopPet
        self.reopenWorkbench = reopenWorkbench
        let reference = AssistantWindowReference()
        _windowReference = StateObject(wrappedValue: reference)
        _assistantSession = StateObject(wrappedValue: ReminderAssistantSession(
            assistant: ReminderAssistant(store: .shared), openWorkspace: { [weak reference] skill in
                guard let reference else { throw WorkbenchModelError.workspaceUnavailable }
                try reference.open(skill)
            }, modelConnection: { try WorkbenchModelSettings.shared.conversationConnection() }))
    }

    public var body: some View {
        GeometryReader { geometry in
            let cardWidth = geometry.size.width - 2 * WorkbenchPaletteLayout.contentInset
            VStack(alignment: .leading, spacing: WorkbenchPaletteLayout.sectionSpacing) {
                header
                ZStack {
                    toolList(cardWidth: cardWidth)
                        .opacity(assistantSession.isExpanded ? 0 : 1)
                        .allowsHitTesting(!assistantSession.isExpanded)
                        .accessibilityHidden(assistantSession.isExpanded)
                        .disabled(assistantSession.isExpanded)
                    if assistantEnabled {
                        ReminderAssistantView(session: assistantSession, modelConfiguration: modelSettings.configuration,
                                              onCollapse: collapseAssistant, openReminder: openSelectedReminder,
                                              openSettings: { showsSettings = true })
                            .padding(.horizontal, WorkbenchPaletteLayout.contentInset)
                            .padding(.bottom, WorkbenchPaletteLayout.contentInset)
                            .opacity(assistantSession.isExpanded ? 1 : 0)
                            .allowsHitTesting(assistantSession.isExpanded)
                            .accessibilityHidden(!assistantSession.isExpanded)
                            .disabled(!assistantSession.isExpanded)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.top, WorkbenchPaletteLayout.contentInset)
        }
        .frame(minWidth: 920, minHeight: 720, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkbenchSurface(theme: theme))
        .environment(\.controlActiveState, .active)
        .scrollContentBackground(.hidden)
        .background(WorkbenchWindowConfigurator(desktopPet: desktopPet, reopenWorkbench: reopenWorkbench))
        .overlayPreferenceValue(WorkbenchPaletteAnchor.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let menu = WorkbenchPaletteLayout.menuFrame(relativeTo: geometry[anchor])
                    if paletteState != .closed {
                        Rectangle().fill(.clear)
                            .contentShape(Rectangle())
                            .onTapGesture { paletteState = .closed }
                            .accessibilityHidden(true)
                    }
                    WorkbenchPalette(isExpanded: paletteState != .closed, petToggleTitle: desktopPet.toggleTitle,
                                     isPetEnabled: desktopPet.isPetEnabled, isThemePickerOpen: paletteState == .themes,
                                     onToggle: { paletteState = paletteState == .closed ? .palette : .closed },
                                     onSelect: {
                                         desktopPet.setPetEnabled(!desktopPet.isPetEnabled)
                                         paletteState = .closed
                                     }, onToggleThemePicker: toggleThemePicker,
                                     onOpenManual: {
                                         paletteState = .closed
                                         WorkbenchManualWindow.show()
                                     }, onOpenSettings: {
                                         paletteState = .closed
                                         showsSettings = true
                                     })
                        .position(x: menu.midX, y: menu.midY)
                    if paletteState == .themes {
                        let row = WorkbenchPaletteLayout.themeRowFrame(relativeTo: menu)
                        WorkbenchThemeSwatchRow(selection: $theme)
                            .position(x: row.midX, y: row.midY)
                            .transition(.offset(x: WorkbenchPaletteLayout.themeSwatchSide / 2).combined(with: .opacity))
                    }
                }
            }
        }
        .onExitCommand {
            if paletteState != .closed { paletteState = .closed }
            else if assistantSession.isExpanded { collapseAssistant() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            paletteState = .closed
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            paletteState = .closed
        }
        .background(StrongReminderWindowReader { windowReference.window = $0 })
        .onChange(of: assistantEnabled) { _, enabled in
            if !enabled { animateAssistant { assistantSession.disable() } }
        }
        .onChange(of: modelSettings.contextID) { _, _ in assistantSession.modelConfigurationChanged() }
        .sheet(isPresented: $showsSettings) {
            WorkbenchModelSettingsView(settings: modelSettings)
        }
        .alert("无法打开这条提醒", isPresented: $reminderUnavailable) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text("提醒可能已被删除，或工作台窗口尚未就绪。")
        }
        .onAppear { StrongReminderStore.shared.start() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("工作台")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(0.5)
                    .accessibilityAddTraits(.isHeader)
                Text("轻盈、专注的效率工具集合")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: WorkbenchPaletteLayout.headerMinHeight, alignment: .topLeading)
            Spacer()
            Color.clear
                .frame(width: WorkbenchPaletteLayout.menuSize.width, height: WorkbenchPaletteLayout.triggerSize)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .anchorPreference(key: WorkbenchPaletteAnchor.self, value: .bounds) { $0 }
        }
        .padding(.horizontal, WorkbenchPaletteLayout.contentInset)
    }

    private func toolList(cardWidth: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkbenchPaletteLayout.sectionSpacing) {
                if assistantEnabled {
                    ReminderAssistantCard(session: assistantSession, onOpen: expandAssistant)
                }
                ForEach(WorkbenchSkill.allCases, id: \.self) { skill in
                    switch skill {
                    case .batchAccess: BatchAccessFeatureView()
                    case .customs: CustomsFeatureView()
                    case .randomClock: RandomClockFeatureView(showsDetailsOnRight: cardWidth >= 960)
                    case .reminder: StrongReminderFeatureView()
                    }
                }
            }
            .padding(.horizontal, WorkbenchPaletteLayout.contentInset)
            .padding(.top, 2)
            .padding(.bottom, WorkbenchPaletteLayout.contentInset)
        }
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, _ in paletteState = .closed }
    }

    private func expandAssistant() {
        guard assistantEnabled else { return }
        paletteState = .closed
        if let window = windowReference.window, StrongReminderWindowLauncher.shared.isShowing(attachedTo: window) {
            StrongReminderWindowLauncher.shared.closeWindow()
        }
        animateAssistant { assistantSession.expand() }
    }

    private func collapseAssistant() {
        if paletteState != .closed {
            paletteState = .closed
            return
        }
        animateAssistant { assistantSession.collapse() }
    }

    private func animateAssistant(_ update: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18), update)
    }

    private func openSelectedReminder(_ id: UUID) {
        guard let item = StrongReminderStore.shared.item(id: id), let window = windowReference.window else {
            reminderUnavailable = true
            return
        }
        animateAssistant { assistantSession.collapse() }
        let launcher = StrongReminderWindowLauncher.shared
        launcher.showWindow(attachedTo: window)
        launcher.detailsSession.select(item)
    }

    private func toggleThemePicker() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.19)) {
            paletteState = paletteState == .themes ? .palette : .themes
        }
    }
}

@MainActor
private final class AssistantWindowReference: ObservableObject {
    weak var window: NSWindow?

    func open(_ skill: WorkbenchSkill) throws {
        guard let window, window.isVisible else { throw WorkbenchModelError.workspaceUnavailable }
        switch skill {
        case .batchAccess: BatchAccessWindowLauncher.showWindow()
        case .customs: CustomsWindowLauncher.showWindow()
        case .reminder: StrongReminderWindowLauncher.shared.showWindow(attachedTo: window)
        case .randomClock: throw WorkbenchModelError.workspaceUnavailable
        }
    }
}

private enum WorkbenchPaletteAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

enum WorkbenchTheme: String, CaseIterable {
    case none, silverBlue, creamYellow, mistBlue, mintGreen, lavender, cherryPink, peachOrange

    static let storageKey = "workbench.backgroundTheme"

    var title: String {
        switch self {
        case .none: "恢复默认背景"
        case .silverBlue: "银蓝灰"
        case .creamYellow: "奶油黄"
        case .mistBlue: "雾蓝"
        case .mintGreen: "薄荷绿"
        case .lavender: "浅紫"
        case .cherryPink: "樱粉"
        case .peachOrange: "蜜桃橙"
        }
    }

    var tint: Color {
        switch self {
        case .none: .clear
        case .silverBlue: workbenchColor(0x9AAFC2)
        case .creamYellow: Color(red: 1.00, green: 0.84, blue: 0.47)
        case .mistBlue: Color(red: 0.51, green: 0.72, blue: 0.96)
        case .mintGreen: Color(red: 0.48, green: 0.81, blue: 0.68)
        case .lavender: Color(red: 0.70, green: 0.63, blue: 0.92)
        case .cherryPink: Color(red: 0.96, green: 0.65, blue: 0.76)
        case .peachOrange: Color(red: 0.99, green: 0.72, blue: 0.52)
        }
    }
}

nonisolated enum WorkbenchPaletteLayout {
    static let tileWidth: CGFloat = 36
    static let menuGap: CGFloat = 5
    static let menuSize = size(tileWidth: tileWidth, gap: menuGap)
    static let triggerSize: CGFloat = 44
    static let miniatureTileWidth: CGFloat = 11
    static let miniatureGap: CGFloat = 2.2
    static let verticalLift: CGFloat = 4
    static let themeSwatchSide: CGFloat = 32
    static let themeSwatchSpacing: CGFloat = 8
    static let themeRowGap: CGFloat = 12
    static let contentInset: CGFloat = 24
    static let sectionSpacing: CGFloat = 20
    static let menuClearance: CGFloat = 8

    // The centered palette can extend into the surrounding empty space, instead of dictating the full header height.
    static let headerMinHeight = max(triggerSize, menuSize.height - 2 * (min(contentInset, sectionSpacing) - menuClearance))

    static func menuFrame(relativeTo anchor: CGRect) -> CGRect {
        CGRect(x: anchor.midX - menuSize.width / 2, y: anchor.midY - menuSize.height / 2 - verticalLift,
               width: menuSize.width, height: menuSize.height)
    }

    static func themeRowFrame(relativeTo menu: CGRect) -> CGRect {
        let yellow = position(of: .themePicker, isExpanded: true)
        let count = CGFloat(WorkbenchTheme.allCases.count)
        let width = count * themeSwatchSide + (count - 1) * themeSwatchSpacing
        return CGRect(x: menu.minX + yellow.x - tileWidth / 2 - themeRowGap - width,
                      y: menu.minY + yellow.y - themeSwatchSide / 2,
                      width: width, height: themeSwatchSide)
    }

    static func tileSize(isExpanded: Bool) -> CGSize {
        hexagonSize(width: isExpanded ? tileWidth : miniatureTileWidth)
    }

    static func position(of slot: Slot, isExpanded: Bool) -> CGPoint {
        let pitch = isExpanded ? tileWidth + menuGap : miniatureTileWidth + miniatureGap
        let offset = slot.offset(pitch: pitch)
        return CGPoint(x: menuSize.width / 2 + offset.width, y: menuSize.height / 2 + offset.height)
    }

    enum Slot: CaseIterable, Hashable {
        case center, themePicker, settings, manual, desktopPet, lowerRight, lowerLeft

        var theme: WorkbenchTheme {
            switch self {
            case .center: .silverBlue
            case .themePicker: .creamYellow
            case .settings: .mistBlue
            case .manual: .mintGreen
            case .desktopPet: .lavender
            case .lowerRight: .cherryPink
            case .lowerLeft: .peachOrange
            }
        }

        func offset(pitch: CGFloat) -> CGSize {
            let row = pitch * sqrt(3) / 2
            switch self {
            case .center: return .zero
            case .themePicker: return CGSize(width: -pitch, height: 0)
            case .settings: return CGSize(width: -pitch / 2, height: -row)
            case .manual: return CGSize(width: pitch / 2, height: -row)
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

struct WorkbenchPalette: View {
    static let name = "调色盘"
    let isExpanded: Bool
    let petToggleTitle: String
    let isPetEnabled: Bool
    var isThemePickerOpen = false
    let onToggle: () -> Void
    let onSelect: () -> Void
    var onToggleThemePicker: () -> Void = {}
    var onOpenManual: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    @State private var centerHovered = false
    @State private var petHovered = false
    @State private var themePickerHovered = false
    @State private var manualHovered = false
    @State private var settingsHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let tile = WorkbenchPaletteLayout.tileSize(isExpanded: isExpanded)
        let center = WorkbenchPaletteLayout.position(of: .center, isExpanded: isExpanded)
        let centerTitle = (isExpanded ? "收起" : "展开") + Self.name
        let triggerSize = WorkbenchPaletteLayout.triggerSize
        ZStack {
            ZStack {
                ForEach(WorkbenchPaletteLayout.Slot.allCases, id: \.self) { slot in
                    WorkbenchPaletteTile(tint: slot.theme.tint, symbol: symbol(for: slot), isExpanded: isExpanded,
                                         isHovered: isHovered(slot))
                        .frame(width: tile.width, height: tile.height)
                        .position(WorkbenchPaletteLayout.position(of: slot, isExpanded: isExpanded))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: isExpanded)

            Button(action: onToggle) {
                Color.clear
                    .frame(width: isExpanded ? tile.width : triggerSize, height: isExpanded ? tile.height : triggerSize)
                    .contentShape(isExpanded ? AnyShape(WorkbenchPaletteHexagon()) : AnyShape(Rectangle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(centerTitle)
            .accessibilityValue(isExpanded ? "已展开" : "已收起")
            .help("\(centerTitle)：背景主题色、设置、桌宠和操作手册")
            .onHover { centerHovered = $0 }
            .position(center)

            if isExpanded {
                let themePickerTitle = isThemePickerOpen ? "收起背景主题色" : "展开背景主题色"
                Button(action: onToggleThemePicker) {
                    Color.clear.frame(width: tile.width, height: tile.height)
                        .contentShape(WorkbenchPaletteHexagon())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(themePickerTitle)
                .help(themePickerTitle)
                .onHover { themePickerHovered = $0 }
                .onDisappear { themePickerHovered = false }
                .position(WorkbenchPaletteLayout.position(of: .themePicker, isExpanded: true))

                Button(action: onOpenSettings) {
                    Color.clear.frame(width: tile.width, height: tile.height)
                        .contentShape(WorkbenchPaletteHexagon())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("设置")
                .accessibilityIdentifier("workbench.palette.settings")
                .help("设置 · AI 模型")
                .onHover { settingsHovered = $0 }
                .onDisappear { settingsHovered = false }
                .position(WorkbenchPaletteLayout.position(of: .settings, isExpanded: true))

                Button(action: onOpenManual) {
                    Color.clear.frame(width: tile.width, height: tile.height)
                        .contentShape(WorkbenchPaletteHexagon())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(WorkbenchManualView.title)
                .help(WorkbenchManualView.title)
                .onHover { manualHovered = $0 }
                .onDisappear { manualHovered = false }
                .position(WorkbenchPaletteLayout.position(of: .manual, isExpanded: true))

                Button(action: onSelect) {
                    Color.clear.frame(width: tile.width, height: tile.height)
                        .contentShape(WorkbenchPaletteHexagon())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(petToggleTitle)
                .help(petToggleTitle)
                .onHover { petHovered = $0 }
                .onDisappear { petHovered = false }
                .position(WorkbenchPaletteLayout.position(of: .desktopPet, isExpanded: true))
            }
        }
        .frame(width: WorkbenchPaletteLayout.menuSize.width, height: WorkbenchPaletteLayout.menuSize.height)
    }

    private func isHovered(_ slot: WorkbenchPaletteLayout.Slot) -> Bool {
        if !isExpanded { return centerHovered }
        return switch slot {
        case .center: centerHovered
        case .themePicker: themePickerHovered || isThemePickerOpen
        case .settings: settingsHovered
        case .manual: manualHovered
        case .desktopPet: petHovered
        default: false
        }
    }

    private func symbol(for slot: WorkbenchPaletteLayout.Slot) -> String? {
        guard isExpanded else { return nil }
        return switch slot {
        case .themePicker: isThemePickerOpen ? "chevron.right" : "chevron.left"
        case .settings: "gearshape"
        case .manual: "book.closed"
        case .desktopPet: isPetEnabled ? "eye.slash" : "eye"
        default: nil
        }
    }
}

struct WorkbenchThemeSwatchRow: View {
    @Binding var selection: WorkbenchTheme

    var body: some View {
        HStack(spacing: WorkbenchPaletteLayout.themeSwatchSpacing) {
            ForEach(WorkbenchTheme.allCases, id: \.self) { theme in
                WorkbenchThemeSwatch(theme: theme, isSelected: theme == selection) {
                    selection = theme
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("背景主题色")
    }
}

private struct WorkbenchThemeSwatch: View {
    let theme: WorkbenchTheme
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let side = WorkbenchPaletteLayout.themeSwatchSide
        Button(action: action) {
            ZStack {
                if theme == .none {
                    WorkbenchSurface()
                        .clipShape(shape)
                    Image(systemName: "nosign")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    shape.fill(theme.tint)
                        .overlay { shape.fill(WorkbenchPaletteFinish.reflection) }
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(workbenchColor(0x212733))
                    }
                }
            }
            .frame(width: side, height: side)
            .overlay {
                shape.strokeBorder(.primary.opacity(isHovered ? 0.65 : 0.22))
                if isSelected {
                    shape.strokeBorder(.primary.opacity(0.9), lineWidth: 1.5)
                        .padding(-3)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(theme.title)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

private enum WorkbenchPaletteFinish {
    private static let highlightStart = 0.52
    private static let highlightEnd = 0.15

    static var reflection: LinearGradient {
        LinearGradient(colors: [.white.opacity(highlightStart), .white.opacity(highlightEnd)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func representativeColor(for tint: Color) -> Color {
        // Use the midpoint of the reflection instead of the undiluted base tint.
        tint.mix(with: .white, by: (highlightStart + highlightEnd) / 2, in: .device)
    }
}

private struct WorkbenchPaletteTile: View {
    let tint: Color
    let symbol: String?
    let isExpanded: Bool
    let isHovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = WorkbenchPaletteHexagon()
        let glowOpacity = isExpanded ? (isHovered ? 0.53 : 0.29) : (isHovered ? 0.85 : 0.65)
        shape.fill(tint)
            .shadow(color: tint.opacity(reduceTransparency ? 0 : glowOpacity), radius: isHovered ? 6 : 4)
            .overlay { shape.fill(WorkbenchPaletteFinish.reflection) }
            .overlay {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(red: 0.26, green: 0.20, blue: 0.46))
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

enum WorkbenchAccent {
    case batchAccess, customs, randomClock, strongReminder, action

    func color(in scheme: ColorScheme) -> Color {
        let hex: UInt32 = switch (self, scheme) {
        case (.batchAccess, .dark): 0x8ABDFF
        case (.batchAccess, _): 0x255DAF
        case (.customs, .dark): 0x72D8C3
        case (.customs, _): 0x117568
        case (.randomClock, .dark): 0xBEAEFB
        case (.randomClock, _): 0x6647AD
        case (.strongReminder, .dark): 0xAFB6C0
        case (.strongReminder, _): 0x5F6B7A
        case (.action, .dark): 0x9EC7FF
        case (.action, _): 0x24569C
        }
        return workbenchColor(hex)
    }
}

private func workbenchColor(_ hex: UInt32) -> Color {
    Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255,
          green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
}

struct WorkbenchIconTile<Content: View>: View {
    let tone: WorkbenchAccent
    @ViewBuilder var content: (CGFloat, Color) -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let scale = side / WorkbenchIconMetrics.size
            let shape = RoundedRectangle(cornerRadius: WorkbenchIconMetrics.cornerRadius * scale)
            let accent = tone.color(in: colorScheme)
            let dark = colorScheme == .dark
            ZStack {
                shape.fill(dark ? workbenchColor(0x252A33) : .white)
                shape.fill(LinearGradient(colors: [accent.opacity(dark ? 0.08 : 0.02), accent.opacity(dark ? 0.20 : 0.13)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                content(scale, accent)
                    .accessibilityHidden(true)
            }
            .frame(width: side, height: side)
            .overlay { shape.strokeBorder(dark ? .white.opacity(0.16) : accent.opacity(0.18)) }
            .shadow(color: .black.opacity(dark ? 0.22 : 0.07), radius: WorkbenchIconMetrics.shadowRadius * scale,
                    y: 2 * scale)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

struct WorkbenchActionStyle: ViewModifier {
    let tone: WorkbenchAccent
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .buttonStyle(WorkbenchActionButtonStyle(tone: tone, isHovered: isHovered, isFocused: isFocused))
            .focused($isFocused)
            .focusEffectDisabled()
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
    }
}

private struct WorkbenchActionButtonStyle: ButtonStyle {
    let tone: WorkbenchAccent
    let isHovered: Bool
    let isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 12)
            .frame(minWidth: 56, minHeight: 28)
            .background {
                WorkbenchActionChrome(tone: tone, isHighlighted: isEnabled && (isHovered || configuration.isPressed),
                                      isPressed: isEnabled && configuration.isPressed, isFocused: isEnabled && isFocused,
                                      showsHoverGlow: isEnabled && isHovered)
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.48)
    }
}

struct WorkbenchActionChrome: View {
    let tone: WorkbenchAccent
    var isHighlighted = false
    var isPressed = false
    var isFocused = false
    var showsHoverGlow = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = Capsule()
        let dark = colorScheme == .dark
        let increasedContrast = contrast == .increased
        let neutral = dark ? Color.white : Color.black
        let edge = isHighlighted
            ? tone.color(in: colorScheme).opacity(increasedContrast ? 1 : 0.64)
            : neutral.opacity(increasedContrast ? 0.68 : (dark ? 0.25 : 0.19))

        ZStack {
            if !reduceTransparency && !increasedContrast {
                shape.fill(LinearGradient(colors: [.white.opacity(dark ? 0.12 : 0.42), .clear],
                                          startPoint: .top, endPoint: .bottom))
            }
            if isPressed {
                shape.fill(neutral.opacity(0.08))
            }
            shape.strokeBorder(edge)
        }
        .background {
            if !reduceTransparency && !increasedContrast {
                // Clear the interior of the halo to keep the glass fill neutral.
                ZStack {
                    shape.strokeBorder(tone.color(in: colorScheme).opacity(dark ? 0.70 : 0.50), lineWidth: 2)
                        .blur(radius: 3.5)
                    shape.fill(.black).blendMode(.destinationOut)
                }
                .padding(8)
                .compositingGroup()
                .padding(-8)
                .opacity(showsHoverGlow ? 1 : 0)
            }
        }
        .overlay {
            if isFocused {
                shape.strokeBorder(WorkbenchAccent.action.color(in: colorScheme), lineWidth: 2)
                    .padding(-3)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct WorkbenchToolCard<Icon: View, Details: View, Action: View>: View {
    let title: String
    let summary: String
    var subtitle: String? = nil
    var onTitleClick: (() -> Void)? = nil
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var details: () -> Details
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkbenchToolHeading(title: title, subtitle: subtitle ?? summary, onTitleClick: onTitleClick,
                                 icon: icon, action: action)
            if subtitle != nil {
                Text(summary).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            details()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkbenchCardStyle())
    }
}

struct WorkbenchToolHeading<Icon: View, Action: View>: View {
    let title: String
    let subtitle: String
    var onTitleClick: (() -> Void)? = nil
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            if let onTitleClick {
                heading.contentShape(Rectangle()).onTapGesture(perform: onTitleClick)
            } else {
                heading
            }
            action().fixedSize()
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            icon()
                .frame(width: WorkbenchIconMetrics.size, height: WorkbenchIconMetrics.size)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
        }
    }
}

struct WorkbenchCardStyle: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            WorkbenchGlassSurface(shape: RoundedRectangle(cornerRadius: 18),
                                  isOpaque: reduceTransparency || contrast == .increased)
        }
    }
}

struct WorkbenchGlassSurface<S: InsettableShape>: View {
    let shape: S
    let isOpaque: Bool
    @Environment(\.colorScheme) private var colorScheme

    // The reflection is separate from the material so it never adds color to the content surface.
    static func reflection(in scheme: ColorScheme) -> LinearGradient {
        let dark = scheme == .dark
        return LinearGradient(stops: [
            .init(color: .white.opacity(dark ? 0.155 : 0.88), location: 0),
            .init(color: .white.opacity(dark ? 0.075 : 0.51), location: 0.32),
            .init(color: .white.opacity(dark ? 0.025 : 0.25), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        let dark = colorScheme == .dark
        ZStack {
            if isOpaque {
                shape.fill(dark ? workbenchColor(0x303640) : .white)
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Self.reflection(in: colorScheme))
            }
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [
                .white.opacity(dark ? (isOpaque ? 0.44 : 0.32) : 0.98),
                dark ? .white.opacity(isOpaque ? 0.29 : 0.10) : workbenchColor(0x65738A).opacity(isOpaque ? 0.36 : 0.24)
            ], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        }
        .shadow(color: .black.opacity(dark ? 0.30 : 0.09), radius: 11, y: 5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct WorkbenchSurface: View {
    var theme: WorkbenchTheme = .none
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let pastel = WorkbenchPaletteFinish.representativeColor(for: theme.tint)
        let tint = dark ? pastel.mix(with: .black, by: 0.59) : pastel
        LinearGradient(stops: [
            .init(color: themedColor(dark ? 0x2C323B : 0xF8FAFC, tint: tint, amount: dark ? 0.24 : 0.22), location: 0),
            .init(color: themedColor(dark ? 0x20252D : 0xEEF2F6, tint: tint, amount: dark ? 0.34 : 0.34), location: 0.38),
            .init(color: themedColor(dark ? 0x171B22 : 0xE3E9F0, tint: tint, amount: dark ? 0.40 : 0.43), location: 1)
        ], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func themedColor(_ hex: UInt32, tint: Color, amount: Double) -> Color {
        let base = workbenchColor(hex)
        return theme == .none ? base : base.mix(with: tint, by: amount)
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
