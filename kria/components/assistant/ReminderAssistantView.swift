import SwiftUI

struct ReminderAssistantCard: View {
    @ObservedObject var session: ReminderAssistantSession
    let onOpen: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        WorkbenchToolCard(title: "交代一件事", summary: status, subtitle: "AI 助手 · 聊天、查提醒、调用工作台 Skill",
                          onTitleClick: onOpen) {
            AssistantMark()
        } details: {
            EmptyView()
        } action: {
            Button(session.activity == .idle ? "开始对话" : "继续对话", action: onOpen)
                .modifier(WorkbenchActionStyle(tone: .action))
                .focused($isFocused)
                .accessibilityIdentifier("workbench.reminderAssistant")
        }
        .onChange(of: session.isExpanded) { _, expanded in isFocused = !expanded }
    }

    private var status: String {
        switch session.activity {
        case .idle: return "用一句话提问或下达指令。可在设置中开启 AI 对话，实际操作由 Kria 在本机执行。"
        case .conversation: return "对话可继续"
        case .draft: return "草稿未保存"
        case .awaitingConfirmation: return "待确认"
        case .verifying: return "结果待核对"
        case .saved: return "有保存回执"
        }
    }
}

struct ReminderAssistantView: View {
    @ObservedObject var session: ReminderAssistantSession
    @ObservedObject private var assistant: ReminderAssistant
    let modelConfiguration: WorkbenchModelConfiguration
    let onCollapse: () -> Void
    let openReminder: (UUID) -> Void
    let openSettings: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReminderAssistant.enabledKey) private var assistantEnabled = true
    @FocusState private var inputFocused: Bool
    @FocusState private var collapseFocused: Bool
    @State private var showsReceipts = false

    private let endOfConversation = "endOfConversation"

    init(session: ReminderAssistantSession, modelConfiguration: WorkbenchModelConfiguration, onCollapse: @escaping () -> Void,
         openReminder: @escaping (UUID) -> Void, openSettings: @escaping () -> Void) {
        self.session = session
        self.assistant = session.assistant
        self.modelConfiguration = modelConfiguration
        self.onCollapse = onCollapse
        self.openReminder = openReminder
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            conversation
            Divider()
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(WorkbenchCardStyle())
        .tint(WorkbenchAccent.action.color(in: colorScheme))
        .accessibilityIdentifier("reminderAssistant.chat")
        .onChange(of: session.isExpanded) { _, expanded in
            inputFocused = expanded && session.canSendMessage
            collapseFocused = expanded && !session.canSendMessage
            if !expanded { showsReceipts = false }
        }
        .onChange(of: session.isWaitingForModel) { _, waiting in
            if !waiting && session.canSendMessage { inputFocused = true }
        }
        .onChange(of: session.skillConfirmation) { _, confirmation in
            if confirmation == nil && session.canSendMessage { inputFocused = true }
        }
    }

    private var modelEnabled: Bool { modelConfiguration.isEnabled }

    private var conversationMode: String {
        guard modelEnabled else { return "本机模式 · AI 未开启" }
        return "\(modelConfiguration.modelID) · \(modelConfiguration.allowsTools ? "AI 对话与 Skill" : "AI 文本对话")"
    }

    private var header: some View {
        WorkbenchToolHeading(title: "交代一件事", subtitle: conversationMode) {
            AssistantMark()
        } action: {
            HStack(spacing: 8) {
                Button(modelEnabled ? "模型设置" : "配置 AI", systemImage: "gearshape", action: openSettings)
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                Button("提醒回执", systemImage: "clock.arrow.circlepath") {
                    assistant.refreshReceipts()
                    showsReceipts.toggle()
                }
                .modifier(WorkbenchActionStyle(tone: .strongReminder))
                .popover(isPresented: $showsReceipts, arrowEdge: .bottom) { recentReceipts }
                Button("返回工具", systemImage: "arrow.uturn.backward", action: onCollapse)
                    .modifier(WorkbenchActionStyle(tone: .action))
                    .keyboardShortcut(.cancelAction)
                    .focused($collapseFocused)
                    .help("返回工具列表并保留对话（Esc）")
                    .accessibilityIdentifier("reminderAssistant.collapse")
            }
        }
        .padding(20)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if session.history.isEmpty && session.submittedInput == nil && session.draft == nil
                        && assistant.preview == nil {
                        welcome
                    }
                    ForEach(session.history) { turn in
                        userBubble(turn.input)
                        replyView(turn.response)
                    }
                    if let text = session.submittedInput {
                        userBubble(text)
                    } else if session.draft != nil {
                        userBubble("手动填写提醒")
                    }
                    if session.isWaitingForModel {
                        assistantBubble {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在等待模型回复…").foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = assistant.message, !assistant.needsVerification {
                        assistantBubble {
                            Text(message).textSelection(.enabled)
                                .accessibilityIdentifier("reminderAssistant.message")
                        }
                    }
                    if let confirmation = session.skillConfirmation {
                        skillConfirmationCard(confirmation)
                    } else if let preview = assistant.preview {
                        if let receipt = assistant.receipt {
                            success(receipt, preview: preview)
                        } else {
                            previewCard(preview)
                        }
                    } else if let draft = session.draft {
                        draftForm(draft)
                    }
                    Color.clear.frame(height: 1).id(endOfConversation).accessibilityHidden(true)
                }
                .frame(maxWidth: 720)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: session.turnID) { _, _ in proxy.scrollTo(endOfConversation, anchor: .bottom) }
            .onChange(of: session.activity) { _, activity in
                if activity != .idle && activity != .conversation {
                    proxy.scrollTo(endOfConversation, anchor: .bottom)
                }
            }
            .onChange(of: assistant.message) { _, message in
                if message != nil { proxy.scrollTo(endOfConversation, anchor: .bottom) }
            }
        }
    }

    private var welcome: some View {
        assistantBubble {
            Text("今天想做什么？").font(.title3.weight(.semibold))
            Text(modelEnabled ? "可以向 AI 提问。启用 Skill 调用后，也可以直接说想打开哪个工作区，或怎样设置闹钟。" : "当前可在本机查提醒、拟草稿。配置并启用模型后，可进行 AI 对话和 Skill 调用。")
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                example("了解工具", message: WorkbenchConversationRequest.guidePrompt)
                example("查看待办", message: WorkbenchConversationRequest.pendingPrompt)
                example("创建提醒", message: WorkbenchConversationRequest.reminderPrompt)
                if modelEnabled && modelConfiguration.allowsTools {
                    example("打开工作区", message: "打开批量访问工作区")
                    example("调整随机闹钟", message: "把随机闹钟设为 5 到 10 分钟，并开启")
                }
            }
        }
    }

    private func replyView(_ reply: WorkbenchConversationReply) -> some View {
        assistantBubble {
            if let tool = reply.toolLabel {
                Label("Skill · \(tool)", systemImage: "wrench.and.screwdriver").font(.caption).foregroundStyle(.secondary)
            } else if reply.modelContextID != nil {
                Label("AI 回复", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
            }
            Text(reply.text).textSelection(.enabled)
            if !reply.reminders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(reply.reminders) { reminder in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(reminder.title).font(.callout.weight(.medium))
                                Text(reminderDate(reminder))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("查看") { openReminder(reminder.id) }
                                .modifier(WorkbenchActionStyle(tone: .strongReminder))
                                .accessibilityLabel("查看提醒：\(reminder.title)")
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func skillConfirmationCard(_ confirmation: WorkbenchSkillConfirmation) -> some View {
        assistantBubble {
            Label("随机闹钟 · 待确认", systemImage: "alarm").font(.headline)
            Text(confirmation.action.summary)
            if case .configureRandomClock = confirmation.action {
                Text("若闹钟已开启，新间隔从下一轮开始生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { session.cancelSkill(confirmation.id) }
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                Button("确认执行") { session.confirmSkill(confirmation.id, enabled: assistantEnabled) }
                    .modifier(WorkbenchActionStyle(tone: .action))
                    .accessibilityIdentifier("reminderAssistant.confirmSkill")
            }
        }
    }

    private func reminderDate(_ reminder: WorkbenchConversationReply.Reminder) -> String {
        guard let dueAt = reminder.dueAt else { return "未设日期" }
        var format = Date.FormatStyle(date: .abbreviated, time: .shortened)
        format.timeZone = reminder.timeZone
        return dueAt.formatted(format)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TextField(composerPlaceholder, text: $session.input)
                    .textFieldStyle(.roundedBorder)
                    .focused($inputFocused)
                    .accessibilityLabel("对话消息")
                    .accessibilityIdentifier("reminderAssistant.input")
                    .disabled(!session.canSendMessage)
                    .onSubmit(send)
                if session.isWaitingForModel {
                    Button("停止", systemImage: "stop", action: session.stopModelReply)
                        .modifier(WorkbenchActionStyle(tone: .strongReminder))
                } else {
                    Button("发送", systemImage: "arrow.up", action: send)
                        .modifier(WorkbenchActionStyle(tone: .action))
                        .disabled(!session.canSend)
                        .accessibilityIdentifier("reminderAssistant.generate")
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Label(modelEnabled ? "AI 对话发送到配置端点 · 本机查询与执行结果不回传" : "仅此 Mac · 修改数据前需要确认",
                      systemImage: modelEnabled ? "network" : "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("手动填写提醒") {
                    session.startManualDraft()
                    inputFocused = false
                }
                .buttonStyle(.link)
                .disabled(!session.canSendMessage)
            }
        }
        .controlSize(.large)
        .frame(maxWidth: 720)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private var composerPlaceholder: String {
        if session.isWaitingForModel { return "正在等待模型回复" }
        switch session.activity {
        case .draft: return "请先核对或放弃当前草稿"
        case .awaitingConfirmation: return "请先处理上方待确认的操作"
        case .verifying: return "请先核对当前保存结果"
        default: return modelEnabled ? "向 AI 提问，或下达工作台指令" : "输入消息，例如：我有哪些待办提醒？"
        }
    }

    private func example(_ label: String, message: String) -> some View {
        Button(label) {
            session.input = message
            inputFocused = true
        }
        .modifier(WorkbenchActionStyle(tone: .action))
        .disabled(!session.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("填入消息框，不会自动发送")
    }

    private func send() {
        guard session.canSend else { return }
        session.send()
        inputFocused = session.canSendMessage
    }

    private func draftForm(_ draft: ReminderDraft) -> some View {
        assistantBubble {
            cardTitle(session.draftCameFromModel ? "AI 工具 · 提醒草稿" : "提醒草稿", icon: "square.and.pencil")
            TextField("事项名称", text: field(\.title, fallback: draft)).textFieldStyle(.roundedBorder)
            DatePicker("提醒日期和时间", selection: field(\.dueAt, fallback: draft), displayedComponents: [.date, .hourAndMinute])
                .environment(\.timeZone, draft.timeZone)
            Text("时区：\(draft.timeZone.identifier)（\(offset(for: draft))）").font(.caption).foregroundStyle(.secondary)
            let options = draft.repeatedTimeOccurrences
            if options.count == 2 {
                Text("这个本地时间出现两次，请明确选择 UTC 偏移后再预览。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("选择实际时间", selection: Binding(get: { session.explicitOccurrence }, set: { date in
                    if let date { session.chooseOccurrence(date) }
                })) {
                    ForEach(options, id: \.self) { date in
                        Text(offset(for: date, in: draft.timeZone)).tag(Optional(date))
                    }
                }
                .pickerStyle(.radioGroup)
            }
            Toggle("使用强提醒 · 弹窗并播放响铃", isOn: field(\.strongAlert, fallback: draft))
            HStack {
                Button("放弃草稿") { session.discardDraft(); inputFocused = true }
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                Spacer()
                Button("核对提醒", action: session.review)
                    .modifier(WorkbenchActionStyle(tone: .action))
                    .disabled(!session.canReview)
                    .accessibilityIdentifier("reminderAssistant.review")
            }
        }
    }

    private func previewCard(_ preview: ApprovedReminderPreview) -> some View {
        assistantBubble {
            cardTitle(assistant.needsVerification ? "结果待核对" : "确认创建", icon: "checklist")
            Text(preview.draft.title).font(.title3.weight(.semibold)).textSelection(.enabled)
            Label(displayDate(preview.draft), systemImage: "calendar")
            Label("\(preview.draft.timeZone.identifier) · \(offset(for: preview.draft))", systemImage: "globe")
            Label("此 Mac · 强力提醒列表 · 不重复", systemImage: "checklist")
            Label(preview.draft.strongAlert ? "到期弹窗并响铃" : "到期仅弹窗，不响铃", systemImage: "bell")
            if assistant.needsVerification, let message = assistant.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("reminderAssistant.message")
            }
            HStack {
                Spacer()
                if assistant.needsVerification {
                    Button("核对回执", action: session.verify).modifier(WorkbenchActionStyle(tone: .action))
                } else {
                    Button("返回修改", action: session.editPreview).modifier(WorkbenchActionStyle(tone: .strongReminder))
                    Button("确认创建") { session.confirm(preview.id, enabled: assistantEnabled) }
                        .modifier(WorkbenchActionStyle(tone: .action))
                        .disabled(!assistantEnabled)
                        .accessibilityIdentifier("reminderAssistant.confirm")
                }
            }
        }
    }

    private func success(_ receipt: ReminderCreationReceipt, preview: ApprovedReminderPreview) -> some View {
        assistantBubble {
            cardTitle("提醒已保存", icon: "checkmark.circle.fill")
                .accessibilityIdentifier("reminderAssistant.saved")
            Text(preview.draft.title).font(.title3.weight(.semibold)).textSelection(.enabled)
            Text("\(displayDate(preview.draft)) · \(offset(for: preview.draft))").foregroundStyle(.secondary)
            Text("工作台退出或 Mac 睡眠时不保证准点，恢复后补查。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("继续对话") { session.startNextTurn(); inputFocused = true }
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                Button("打开这条提醒") { openReminder(receipt.reminderID) }.modifier(WorkbenchActionStyle(tone: .action))
            }
        }
    }

    private var recentReceipts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最近创建回执").font(.headline)
            if assistant.recentReceipts.isEmpty {
                Text("没有可显示的回执。").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(assistant.recentReceipts.prefix(5), id: \.operationID) { receipt in
                let title = assistant.reminderTitle(for: receipt)
                Button {
                    showsReceipts = false
                    openReminder(receipt.reminderID)
                } label: {
                    HStack {
                        Text(title ?? "提醒已删除").lineLimit(1)
                        Spacer()
                        Text(receipt.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(title == nil)
            }
        }
        .padding(16).frame(width: 360)
    }

    private func userBubble(_ text: String) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text("你").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 500, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func assistantBubble<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AssistantMark().frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 5) {
                Text("Kria").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 10, content: content)
                    .padding(14)
                    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.07)).allowsHitTesting(false) }
                    .frame(maxWidth: 540, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
    }

    private func field<Value>(_ keyPath: WritableKeyPath<ReminderDraft, Value>, fallback: ReminderDraft) -> Binding<Value> {
        Binding(get: { (session.draft ?? fallback)[keyPath: keyPath] }, set: { session.updateDraft(keyPath, to: $0) })
    }

    private func offset(for draft: ReminderDraft) -> String { offset(for: draft.dueAt, in: draft.timeZone) }

    private func offset(for date: Date, in timeZone: TimeZone) -> String {
        let minutes = timeZone.secondsFromGMT(for: date) / 60
        return String(format: "UTC%@%02d:%02d", minutes < 0 ? "−" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }

    private func displayDate(_ draft: ReminderDraft) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = draft.timeZone
        formatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        return formatter.string(from: draft.dueAt)
    }

    private func cardTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).accessibilityAddTraits(.isHeader)
    }
}

private struct AssistantMark: View {
    var body: some View {
        WorkbenchIconTile(tone: .action) { scale, ink in
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: WorkbenchIconMetrics.symbolSize * scale, weight: .medium))
                .foregroundStyle(ink)
        }
        .accessibilityHidden(true)
    }
}
