import AppKit
import SwiftUI

struct StrongReminderFeatureView: View {
    @ObservedObject private var launcher = StrongReminderWindowLauncher.shared
    @State private var workbenchReference = StrongReminderWorkbenchReference()
    @State private var windowReady = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                StrongReminderIcon()
                    .frame(width: WorkbenchIconMetrics.size, height: WorkbenchIconMetrics.size)
                    .accessibilityLabel("强力提醒")
                VStack(alignment: .leading, spacing: 2) {
                    Text("强力提醒").font(.system(size: 22, weight: .semibold))
                    Text("事项编辑 · 定时提醒 · 重复计划")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(launcher.buttonTitle(attachedTo: workbenchReference.window)) {
                    if let workbenchWindow = workbenchReference.window {
                        launcher.toggleWindow(attachedTo: workbenchWindow)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(StrongReminderStyle.blue)
                .disabled(!windowReady)
            }
            Text("提醒默认开启，收起界面不影响到期提醒，直到完成或稍后处理。")
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StrongReminderPanelStyle())
        .tint(StrongReminderStyle.accent)
        .background(StrongReminderWindowReader {
            workbenchReference.window = $0
            windowReady = $0 != nil
        })
    }
}

enum StrongReminderStyle {
    static let accent = Color(red: 0.10, green: 0.48, blue: 0.62)
    static let green = Color(red: 0.20, green: 0.68, blue: 0.38)
    static let blue = Color(red: 0.18, green: 0.53, blue: 0.93)
    static let orange = Color(red: 0.96, green: 0.55, blue: 0.16)
}

enum StrongReminderButtonTone: CaseIterable {
    case blue, green, orange, neutral, destructive

    var color: Color {
        switch self {
        case .blue: return StrongReminderStyle.blue
        case .green: return StrongReminderStyle.green
        case .orange: return StrongReminderStyle.orange
        case .neutral: return Color(nsColor: .secondaryLabelColor)
        case .destructive: return Color(red: 0.82, green: 0.24, blue: 0.22)
        }
    }

    // Darker ink preserves contrast on the pale workbench surfaces.
    var ink: Color {
        switch self {
        case .blue: return Color(red: 0.12, green: 0.36, blue: 0.70)
        case .green: return Color(red: 0.10, green: 0.43, blue: 0.25)
        case .orange: return Color(red: 0.62, green: 0.32, blue: 0.07)
        case .neutral: return Color(nsColor: .secondaryLabelColor)
        case .destructive: return Color(red: 0.70, green: 0.18, blue: 0.17)
        }
    }

    var gradientStart: Color {
        switch self {
        case .blue: return Color(red: 0.16, green: 0.46, blue: 0.82)
        case .green: return Color(red: 0.13, green: 0.51, blue: 0.30)
        case .orange: return Color(red: 0.72, green: 0.39, blue: 0.10)
        case .neutral: return Color(red: 0.40, green: 0.47, blue: 0.54)
        case .destructive: return Color(red: 0.77, green: 0.23, blue: 0.22)
        }
    }
}

enum StrongReminderButtonEmphasis {
    case prominent, soft, quiet
}

enum StrongReminderButtonSize: CaseIterable {
    case regular, compact, icon, inline

    var height: CGFloat {
        switch self {
        case .regular: return 32
        case .compact: return 26
        case .icon: return 28
        case .inline: return 22
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: return 12
        case .compact: return 8
        case .icon: return 0
        case .inline: return 6
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .regular: return 13
        case .compact, .inline: return 11
        case .icon: return 14
        }
    }

    var cornerRadius: CGFloat { self == .inline ? 6 : 8 }
}

struct StrongReminderButtonStyle: ButtonStyle {
    var tone: StrongReminderButtonTone = .blue
    var emphasis: StrongReminderButtonEmphasis = .soft
    var size: StrongReminderButtonSize = .regular
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(StrongReminderControlSurface(tone: configuration.role == .destructive ? .destructive : tone,
                                                   emphasis: emphasis, size: size,
                                                   isSelected: isSelected, isPressed: configuration.isPressed))
    }
}

// Also decorates Menu labels without replacing their native keyboard/menu behavior.
struct StrongReminderControlSurface: ViewModifier {
    var tone: StrongReminderButtonTone = .blue
    var emphasis: StrongReminderButtonEmphasis = .soft
    var size: StrongReminderButtonSize = .regular
    var isSelected = false
    var isPressed = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var highlighted: Bool { isEnabled && (hovered || isPressed) }
    private var filled: Bool { emphasis == .prominent || isSelected }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: size.cornerRadius) }
    private var foreground: Color {
        if filled { return .white }
        return colorScheme == .dark ? tone.color : tone.ink
    }

    func body(content: Content) -> some View {
        content
            .font(.system(size: size.fontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, size.horizontalPadding)
            .frame(width: size == .icon ? size.height : nil, height: size.height)
            .background {
                if filled {
                    shape.fill(LinearGradient(colors: [tone.gradientStart, tone.ink],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    shape.fill(Color.white.opacity(highlighted ? 0.10 : 0))
                } else {
                    shape.fill(Color(nsColor: .controlBackgroundColor)
                        .opacity(emphasis == .quiet ? (highlighted ? 0.5 : 0) : 0.72))
                    shape.fill(LinearGradient(colors: [tone.color.opacity(highlighted ? 0.18 : 0.06),
                                                       tone.color.opacity(highlighted ? 0.25 : 0.12)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                        .opacity(emphasis == .quiet && !highlighted ? 0 : 1)
                }
            }
            .overlay {
                shape.strokeBorder(filled ? Color.white.opacity(0.35) : tone.color.opacity(highlighted ? 0.40 : 0.22),
                                   lineWidth: 1)
                    .opacity(emphasis == .quiet && !highlighted && !filled ? 0 : 1)
            }
            .shadow(color: tone.color.opacity(isEnabled && filled ? 0.16 : 0), radius: 3, y: 1)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(isEnabled && isPressed && !reduceMotion ? 0.98 : 1)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isSelected)
    }
}

struct StrongReminderPanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.55), lineWidth: 1))
            .shadow(color: .cyan.opacity(0.10), radius: 18, y: 8)
    }
}

struct StrongReminderIcon: View {
    var body: some View {
        WorkbenchIconTile(accent: StrongReminderStyle.accent) { _ in
            Canvas { context, size in
                let scale = min(size.width, size.height) / WorkbenchIconMetrics.size
                let origin = CGPoint(x: (size.width - 26 * scale) / 2,
                                     y: (size.height - 26 * scale) / 2)
                let colors: [Color] = [StrongReminderStyle.green, StrongReminderStyle.blue,
                                       StrongReminderStyle.orange]
                for (index, color) in colors.enumerated() {
                    let y = origin.y + CGFloat(index) * 10 * scale
                    let circle = Path(ellipseIn: CGRect(x: origin.x, y: y,
                                                       width: 6 * scale, height: 6 * scale))
                    if index == 0 {
                        context.fill(circle, with: .color(color))
                        var check = Path()
                        check.move(to: CGPoint(x: origin.x + 1.5 * scale, y: y + 3 * scale))
                        check.addLine(to: CGPoint(x: origin.x + 2.6 * scale, y: y + 4.1 * scale))
                        check.addLine(to: CGPoint(x: origin.x + 4.5 * scale, y: y + 2 * scale))
                        context.stroke(check, with: .color(.white),
                                       style: StrokeStyle(lineWidth: 1 * scale, lineCap: .round,
                                                          lineJoin: .round))
                    } else {
                        context.stroke(circle, with: .color(color), lineWidth: 1.2 * scale)
                    }
                    let line = Path(roundedRect: CGRect(x: origin.x + 10 * scale, y: y + 2 * scale,
                                                        width: 16 * scale, height: 2 * scale),
                                    cornerRadius: 1 * scale)
                    context.fill(line, with: .color(color))
                }
            }
            .accessibilityHidden(true)
        }
    }
}

private final class StrongReminderWorkbenchReference {
    weak var window: NSWindow?
}

private struct StrongReminderWindowReader: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowReaderView {
        let view = WindowReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: WindowReaderView, context: Context) {
        view.onWindow = onWindow
    }

    final class WindowReaderView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                onWindow?(window)
            }
        }
    }
}
