import SwiftUI

private enum RandomClockStyle {
    static let accent = Color(red: 0.28, green: 0.62, blue: 0.85)
}

struct RandomClockWorkbenchIcon: View {
    var body: some View {
        WorkbenchIconTile(tone: .randomClock) { scale, accent in
            Image(systemName: "alarm.fill")
                .font(.system(size: WorkbenchIconMetrics.symbolSize * scale, weight: .semibold))
                .foregroundStyle(accent)
        }
    }
}

struct RandomClockCardView: View {
    @ObservedObject var randomClockViewModel: RandomClockViewModel
    let showsDetailsOnRight: Bool
    @State private var minimumDraft: String?
    @State private var maximumDraft: String?

    private var minimumText: Binding<String> {
        Binding(get: { minimumDraft ?? String(randomClockViewModel.minIntervalMinutes) },
                set: { minimumDraft = $0 })
    }

    private var maximumText: Binding<String> {
        Binding(get: { maximumDraft ?? String(randomClockViewModel.maxIntervalMinutes) },
                set: { maximumDraft = $0 })
    }

    private var interval: RandomClockInterval? {
        RandomClockInterval(minimum: minimumText.wrappedValue, maximum: maximumText.wrappedValue)
    }

    private var hasEdits: Bool { minimumDraft != nil || maximumDraft != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            details
                .frame(maxWidth: .infinity, alignment: showsDetailsOnRight ? .trailing : .leading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkbenchCardStyle())
    }

    private var header: some View {
        HStack(spacing: 12) {
            RandomClockWorkbenchIcon()
                .frame(width: WorkbenchIconMetrics.size, height: WorkbenchIconMetrics.size)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(WorkbenchSkill.randomClock.title).font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("随机间隔 · 专注提醒 · 自动关闭")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            toggleButton
        }
    }

    private var details: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text("间隔").foregroundStyle(.secondary)
                TextField("最短", text: minimumText)
                    .frame(width: 50)
                    .accessibilityLabel("最短提醒间隔（分钟）")
                Text("至").foregroundStyle(.secondary)
                TextField("最长", text: maximumText)
                    .frame(width: 50)
                    .accessibilityLabel("最长提醒间隔（分钟）")
                Text("分钟").foregroundStyle(.secondary)
                if hasEdits {
                    Button("撤销", action: resetDraft)
                    if randomClockViewModel.isEnabled {
                        Button("应用", action: applyInterval).disabled(interval == nil)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .monospacedDigit()
            .controlSize(.small)
            .onSubmit { if randomClockViewModel.isEnabled { applyInterval() } }
            .help(randomClockViewModel.isEnabled ? "支持 1–120 分钟，应用后从下一轮提醒生效。" : "支持 1–120 分钟。")

            if interval == nil {
                Label("区间无效", systemImage: "exclamationmark.circle")
                    .help("请输入 1–120 的整数，且最短不大于最长。")
                    .accessibilityLabel("区间无效。请输入 1–120 的整数，且最短不大于最长。")
            }

            Divider().frame(height: 14).accessibilityHidden(true)
            Label(randomClockViewModel.statusText,
                  systemImage: randomClockViewModel.isEnabled ? "timer" : "bell.slash")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.callout)
        .lineLimit(1)
    }

    private var toggleButton: some View {
        Button(randomClockViewModel.isEnabled ? "关闭闹钟" : "开启闹钟") {
            if randomClockViewModel.isEnabled {
                randomClockViewModel.setRandomClockEnabled(false)
            } else if interval != nil {
                applyInterval()
                randomClockViewModel.setRandomClockEnabled(true)
            }
        }
        .modifier(WorkbenchActionStyle(tone: .randomClock))
        .disabled(!randomClockViewModel.isEnabled && interval == nil)
        .fixedSize()
    }

    private func applyInterval() {
        guard let interval else { return }
        randomClockViewModel.setInterval(interval)
        resetDraft()
    }

    private func resetDraft() {
        minimumDraft = nil
        maximumDraft = nil
    }
}

struct RandomClockReminderPopupView: View {
    let onConfirmDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                ReminderRingingIcon(accent: RandomClockStyle.accent, size: 36)
                    .frame(width: 50)
                VStack(alignment: .leading, spacing: 4) {
                    Text("休息一下").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("10 秒后自动关闭并开始下一轮提醒。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("关闭并开始下一轮", action: onConfirmDismiss)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 400)
    }
}

struct ReminderRingingIcon: View {
    var accent: Color
    var size: CGFloat = 36
    @State private var shouldSwing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "alarm.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(accent)
            .rotationEffect(.degrees(reduceMotion ? 0 : (shouldSwing ? 14 : -14)))
            .offset(x: reduceMotion ? 0 : (shouldSwing ? 1 : -1) * size * 0.18)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18).repeatForever(autoreverses: true),
                       value: shouldSwing)
            .onAppear { shouldSwing = true }
            .accessibilityHidden(true)
    }
}
