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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                RandomClockWorkbenchIcon()
                    .frame(width: WorkbenchIconMetrics.size, height: WorkbenchIconMetrics.size)
                    .accessibilityLabel("随机闹钟")

                VStack(alignment: .leading, spacing: 2) {
                    Text("随机闹钟")
                        .font(.system(size: 22, weight: .semibold))
                    Text("随机间隔 · 专注提醒 · 自动关闭")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(randomClockViewModel.isEnabled ? "关闭" : "开启") {
                    randomClockViewModel.setRandomClockEnabled(!randomClockViewModel.isEnabled)
                }
                .modifier(WorkbenchActionStyle(tone: .randomClock))
                .accessibilityLabel(randomClockViewModel.isEnabled ? "关闭随机闹钟" : "开启随机闹钟")
            }

            HStack(spacing: 16) {
                configurationView
                statusView
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkbenchCardStyle())
    }

    private var configurationView: some View {
        HStack(spacing: 12) {
            Label("提醒区间", systemImage: "timer")
                .foregroundStyle(.secondary)
                .fixedSize()

            Stepper(value: minMinutesBinding, in: 1 ... 120) {
                Text("最小：\(randomClockViewModel.minIntervalMinutes) 分钟")
                    .monospacedDigit()
            }
            .fixedSize(horizontal: true, vertical: false)

            Stepper(value: maxMinutesBinding, in: 1 ... 120) {
                Text("最大：\(randomClockViewModel.maxIntervalMinutes) 分钟")
                    .monospacedDigit()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
        .help("支持 1～120 分钟，区间调整将在下一轮提醒生效。")
    }

    private var statusView: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(randomClockViewModel.isEnabled ? WorkbenchAccent.customs.color(in: colorScheme) : Color.secondary)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(randomClockViewModel.statusText)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(randomClockViewModel.isEnabled ? Color.primary : Color.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
    }

    private var minMinutesBinding: Binding<Int> {
        Binding(
            get: { randomClockViewModel.minIntervalMinutes },
            set: { randomClockViewModel.setRandomClockMinIntervalMinutes($0) }
        )
    }

    private var maxMinutesBinding: Binding<Int> {
        Binding(
            get: { randomClockViewModel.maxIntervalMinutes },
            set: { randomClockViewModel.setRandomClockMaxIntervalMinutes($0) }
        )
    }
}

struct RandomClockReminderPopupView: View {
    let onConfirmDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()

                ReminderRingingIcon(accent: RandomClockStyle.accent)

                Spacer()
            }

            Text("Mind Break!")
                .font(.system(size: 18, weight: .semibold))

            Text("10 秒后自动关闭并开始下一次随机提醒。")
                .foregroundStyle(.secondary)

            HStack {
                Spacer()

                Button("关闭并进入下一次提醒") {
                    onConfirmDismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .tint(RandomClockStyle.accent)
    }
}

struct ReminderRingingIcon: View {
    var accent: Color
    @State private var shouldSwing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "alarm.fill")
            .font(.system(size: 108, weight: .bold))
            .foregroundStyle(accent)
            .rotationEffect(.degrees(reduceMotion ? 0 : (shouldSwing ? 14 : -14)))
            .offset(x: reduceMotion ? 0 : (shouldSwing ? 20 : -20))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18).repeatForever(autoreverses: true),
                       value: shouldSwing)
            .onAppear { shouldSwing = true }
            .accessibilityHidden(true)
    }
}
