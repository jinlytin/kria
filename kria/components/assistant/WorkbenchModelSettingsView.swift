import SwiftUI

struct WorkbenchModelSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var settings: WorkbenchModelSettings
    @State private var draft: WorkbenchModelConfiguration
    @State private var apiKey = ""
    @State private var removeKey = false
    @State private var testTask: Task<Void, Never>?
    @State private var outcome: Outcome?

    private enum Outcome {
        case success(String), failure(String)

        var text: String {
            switch self {
            case .success(let message), .failure(let message): message
            }
        }

        var isSuccess: Bool { if case .success = self { true } else { false } }
    }

    init(settings: WorkbenchModelSettings) {
        self.settings = settings
        _draft = State(initialValue: settings.configuration)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkbenchToolHeading(title: "设置", subtitle: "AI 对话 · 模型与连接") {
                WorkbenchIconTile(tone: .action) { scale, accent in
                    Image(systemName: "gearshape")
                        .font(.system(size: 24 * scale, weight: .medium))
                        .foregroundStyle(accent)
                }
            } action: {
                Button("取消", role: .cancel) { dismiss() }
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                    .keyboardShortcut(.cancelAction)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Toggle("启用 AI 对话", isOn: $draft.isEnabled)
                        .toggleStyle(.switch)
                    Spacer()
                    Label(activeModelLabel, systemImage: settings.configuration.isEnabled ? "sparkles" : "lock.shield")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text("开启后，未由本机处理的消息及近期 AI 文本对话会发送到配置端点。启用工具时还会提供本机时间和时区；本机提醒列表、闹钟状态与执行结果不会发给模型。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("允许 AI 调用工作台 Skill", isOn: Binding(get: { draft.allowsTools },
                                                               set: { draft.toolCallingEnabled = $0 }))
                    .toggleStyle(.switch)
                Text("支持打开工作区、查询待办和随机闹钟状态。创建提醒或修改随机闹钟需要本机确认。不会由 AI 自动发送批量请求或启动抓包。模型不支持工具调用时，可关闭此项保留文本对话。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    row("接入方式") {
                        Picker("接入方式", selection: $draft.provider) {
                            ForEach(WorkbenchModelConfiguration.Provider.allCases, id: \.self) { provider in
                                Text(provider.title).tag(provider)
                            }
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    }
                    row("Base URL") {
                        TextField("Base URL", text: $draft.baseURL, prompt: Text(draft.provider.defaultBaseURL))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    row("对话模型") {
                        TextField("对话模型", text: $draft.model, prompt: Text(draft.provider == .ollama ? "例如 qwen3:8b" : "填写服务提供的模型 ID"))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    row("向量模型") {
                        TextField("向量模型", text: $draft.embeddingModel, prompt: Text("选填 · 当前仅保存配置"))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                    row("API Key") {
                        HStack {
                            SecureField("API Key", text: $apiKey,
                                        prompt: Text(removeKey ? "保存后移除此端点的 Key" : "未填写则沿用此端点已保存的 Key"))
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .disabled(removeKey)
                            Button(removeKey ? "撤销移除" : "移除 Key") {
                                apiKey = ""
                                removeKey.toggle()
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    row("温度") {
                        HStack(spacing: 12) {
                            Text(draft.temperature, format: .number.precision(.fractionLength(1)))
                                .monospacedDigit().frame(width: 32, alignment: .leading)
                                .accessibilityHidden(true)
                            Slider(value: $draft.temperature, in: 0...2, step: 0.1) { Text("温度") }
                                .labelsHidden()
                        }
                    }
                }
                Text("Base URL 填接口前缀（通常以 /v1 结尾），不含 /chat/completions。API Key 可选，按端点保存在 macOS 钥匙串。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .modifier(WorkbenchCardStyle())
            .disabled(testTask != nil)
            HStack(spacing: 10) {
                if testTask != nil {
                    ProgressView().controlSize(.small)
                    Text("正在发送测试消息…").foregroundStyle(.secondary)
                } else if let outcome {
                    Label(outcome.text, systemImage: outcome.isSuccess ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(outcome.isSuccess ? Color.green : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("测试连接只发送固定测试消息，不发送对话记录。")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("测试连接") { testConnection() }
                    .modifier(WorkbenchActionStyle(tone: .strongReminder))
                    .disabled(testTask != nil)
                if draft.allowsTools {
                    Button("测试工具") { testConnection(verifyTools: true) }
                        .modifier(WorkbenchActionStyle(tone: .strongReminder))
                        .disabled(testTask != nil)
                }
                Button("保存", action: save)
                    .modifier(WorkbenchActionStyle(tone: .action))
                    .disabled(testTask != nil)
            }
            .font(.caption)
        }
        .frame(width: 620)
        .padding(24)
        .background(WorkbenchSurface())
        .tint(WorkbenchAccent.action.color(in: colorScheme))
        .accessibilityIdentifier("workbench.modelSettings")
        .onChange(of: draft.provider) { _, provider in
            draft.baseURL = provider.defaultBaseURL
            draft.model = ""
            draft.embeddingModel = ""
        }
        .onChange(of: draft.baseURL) { _, _ in apiKey = ""; removeKey = false }
        .onChange(of: draft) { _, _ in outcome = nil }
        .onChange(of: apiKey) { _, _ in outcome = nil }
        .onChange(of: removeKey) { _, _ in outcome = nil }
        .onDisappear { testTask?.cancel() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GridRow {
            Text(title).font(.callout).foregroundStyle(.secondary)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var activeModelLabel: String {
        let active = settings.configuration
        return active.isEnabled ? "当前模型：\(active.modelID)" : "当前：本机对话"
    }

    private var keyChange: WorkbenchModelConfiguration.KeyChange {
        if removeKey { return .remove }
        return apiKey.isEmpty ? .keep : .replace(apiKey)
    }

    private func save() {
        do {
            try settings.save(draft, keyChange: keyChange)
            dismiss()
        } catch {
            outcome = .failure((error as? WorkbenchModelError)?.localizedDescription ?? "无法保存模型设置。")
        }
    }

    private func testConnection(verifyTools: Bool = false) {
        let configuration = draft
        let change = keyChange
        testTask = Task {
            defer { testTask = nil }
            do {
                if verifyTools {
                    try await settings.testToolCalling(configuration, keyChange: change)
                } else {
                    try await settings.testConnection(configuration, keyChange: change)
                }
                guard !Task.isCancelled else { return }
                outcome = .success(verifyTools ? "模型返回了有效工具调用，未操作本机数据。" : "对话模型已返回有效文本回复。")
            } catch {
                guard !Task.isCancelled else { return }
                outcome = .failure((error as? WorkbenchModelError)?.localizedDescription ?? "测试连接失败。")
            }
        }
    }
}
