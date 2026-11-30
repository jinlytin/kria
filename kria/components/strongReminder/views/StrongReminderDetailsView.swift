import SwiftUI

struct StrongReminderDetailsView: View {
    @Binding var item: StrongReminderItem
    var entry: StrongReminderScheduleEntry?
    var onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(StrongReminderButtonTone.blue.ink)
                    .font(.system(size: 18, weight: .medium))
                VStack(alignment: .leading, spacing: 3) {
                    Text("提醒详情").font(.system(size: 19, weight: .semibold))
                    Text("编辑后手动关闭保存").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(action: onClose) { Label("完成", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent).tint(StrongReminderStyle.green)
                    .keyboardShortcut("w", modifiers: .command)
                    .help("保存修改并收起详情")
            }
            .padding(20)
            Divider().padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        section("事项内容", symbol: "square.and.pencil", tone: .blue) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("标题").font(.caption).foregroundStyle(.secondary)
                                TextField("新提醒事项", text: $item.title, axis: .vertical)
                                    .textFieldStyle(.plain).font(.system(size: 14, weight: .medium))
                                    .lineLimit(1...4)
                            }
                            Divider()
                            VStack(alignment: .leading, spacing: 6) {
                                Text("备注").font(.caption).foregroundStyle(.secondary)
                                TextField("添加备注", text: $item.notes, axis: .vertical)
                                    .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(2...6)
                            }
                        }
                        section("日期与时间", symbol: "calendar.badge.clock", tone: .orange) {
                            Toggle("在指定日期提醒", isOn: $item.hasDate)
                                .tint(StrongReminderStyle.blue)
                                .onChange(of: item.hasDate) { _, enabled in
                                    if !enabled { item.hasTime = false; item.repetition = .never }
                                }
                            if item.hasDate {
                                DatePicker("日期", selection: $item.date, displayedComponents: .date)
                                HStack(spacing: 8) {
                                    Button("今天") { setDay(Date()) }
                                    Button("明天") {
                                        setDay(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                                    }
                                    Button("1 小时后") {
                                        item.date = Date().addingTimeInterval(3600)
                                        item.hasTime = true
                                    }
                                    .buttonStyle(StrongReminderButtonStyle(tone: .orange, size: .compact))
                                }
                                .buttonStyle(StrongReminderButtonStyle(size: .compact))
                                Divider()
                                Toggle("在指定时间提醒", isOn: $item.hasTime).tint(StrongReminderStyle.orange)
                                if item.hasTime {
                                    DatePicker("时间", selection: $item.date, displayedComponents: .hourAndMinute)
                                } else {
                                    Text("未指定时间时，当天 09:00 提醒。")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Picker("重复", selection: $item.repetition) {
                                    ForEach(StrongReminderRepeat.allCases) { Text($0.title).tag($0) }
                                }
                                if item.isDue(at: Date()) && !item.isCompleted {
                                    Label("已选过去的时间，保存后将立即提醒。", systemImage: "exclamationmark.triangle")
                                        .font(.caption).foregroundStyle(StrongReminderStyle.orange)
                                }
                                Button("移除提醒", role: .destructive) { item.clearReminderDateTime() }
                                    .buttonStyle(StrongReminderButtonStyle(emphasis: .quiet, size: .compact))
                            }
                        }
                        .id("schedule")
                        section("事项标记", symbol: "flag", tone: .orange) {
                            Picker("优先级", selection: $item.priority) {
                                ForEach(StrongReminderPriority.allCases) { Text($0.title).tag($0) }
                            }
                            Toggle("旗标", isOn: $item.isFlagged).tint(StrongReminderStyle.orange)
                        }
                        section("强力提示", symbol: "bell.badge", tone: .green) {
                            Toggle("持续响铃", isOn: $item.strongAlert).tint(StrongReminderStyle.orange)
                            Text("到期置顶显示，不会自动关闭。开启响铃后，直到手动关闭、完成或选择稍后提醒才停止。仅在工作台运行时生效。")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(16)
                }
                .onAppear { if entry != nil { proxy.scrollTo("schedule", anchor: .top) } }
                .onChange(of: entry) { _, entry in
                    if entry != nil { withAnimation { proxy.scrollTo("schedule", anchor: .top) } }
                }
            }
            Divider().padding(.horizontal, 20)
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield").foregroundStyle(StrongReminderStyle.green)
                Text("修改暂存 · 点击完成后保存").foregroundStyle(.secondary)
                Spacer()
            }
            .font(.system(size: 11)).padding(20)
        }
        .font(.system(size: 13))
        .toggleStyle(.switch)
        .datePickerStyle(.field)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                WorkbenchSurface(keepsActiveAppearance: true)
                Color.white.opacity(colorScheme == .dark ? 0.04 : 0.18)
            }
        }
        .tint(StrongReminderStyle.blue)
        .environment(\.controlActiveState, .active)
    }

    private func section<Content: View>(_ title: String, symbol: String, tone: StrongReminderButtonTone,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? tone.color : tone.ink)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.40 : 0.70),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tone.color.opacity(0.12), lineWidth: 1))
    }

    private func setDay(_ day: Date) {
        let calendar = Calendar.current
        let time = calendar.dateComponents([.hour, .minute], from: item.date)
        item.date = calendar.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0,
                                  second: 0, of: day) ?? day
    }
}

nonisolated enum StrongReminderScheduleEntry: String, Identifiable {
    case date, time
    var id: String { rawValue }
}
