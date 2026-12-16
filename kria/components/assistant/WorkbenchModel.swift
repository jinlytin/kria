import Foundation
import Combine
import Security

struct WorkbenchModelConfiguration: Codable, Equatable, Sendable {
    enum Provider: String, Codable, CaseIterable, Sendable {
        case ollama, openAICompatible

        var title: String { self == .ollama ? "本地 Ollama" : "OpenAI 兼容" }
        var defaultBaseURL: String { self == .ollama ? "http://127.0.0.1:11434/v1" : "https://api.openai.com/v1" }
    }

    var isEnabled = false
    var provider: Provider = .ollama
    var baseURL = Provider.ollama.defaultBaseURL
    var model = ""
    var embeddingModel = ""
    var temperature = 0.3
    // Optional so saved configurations from before tool support still decode.
    var toolCallingEnabled: Bool?
    var allowsTools: Bool { toolCallingEnabled ?? true }

    func validatedBaseURL() throws -> URL {
        guard var components = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = components.host?.lowercased(), !host.isEmpty,
              let scheme = components.scheme?.lowercased(),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else {
            throw WorkbenchModelError.invalidURL
        }
        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard (scheme == "https" && (provider != .ollama || loopback)) || (scheme == "http" && loopback) else {
            throw WorkbenchModelError.invalidURL
        }
        components.scheme = scheme
        components.host = host
        while components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
        guard let url = components.url else { throw WorkbenchModelError.invalidURL }
        return url
    }

    var modelID: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }

    func validateModel() throws {
        guard !modelID.isEmpty else { throw WorkbenchModelError.missingModel }
        guard (0...2).contains(temperature) else { throw WorkbenchModelError.invalidTemperature }
    }

    enum KeyChange: Equatable { case keep, replace(String), remove }
}

enum WorkbenchModelError: LocalizedError, Equatable {
    case invalidURL, missingModel, invalidTemperature, invalidKey, keychain, network, http(Int), invalidResponse, responseTooLarge
    case toolCallingUnavailable, invalidToolCall, workspaceUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidURL: "请填写有效的 Base URL，不含用户名、密码、查询参数或片段。本地 Ollama 仅接受回环地址，非本机地址须使用 HTTPS。"
        case .missingModel: "请填写对话模型的准确名称。"
        case .invalidTemperature: "温度应在 0 到 2 之间。"
        case .invalidKey: "API Key 不能包含空格或控制字符。"
        case .keychain: "无法访问 macOS 钥匙串，请检查钥匙串权限或解锁后重试。"
        case .network: "无法连接模型或请求超时，请检查服务状态和 Base URL。"
        case .http(401), .http(403): "模型服务拒绝访问，请检查 API Key 和模型权限。"
        case .http(404): "找不到对话接口或模型，请检查 Base URL 和模型名。"
        case .http(429): "模型服务请求受限，请检查配额或稍后重试。"
        case .http(let status): "模型服务返回 HTTP \(status)。请检查服务和模型配置。"
        case .invalidResponse: "模型未返回可用的回复，请检查接口兼容性。"
        case .toolCallingUnavailable: "未能验证工具调用：请使用支持 OpenAI tools 的模型或关闭模型工具调用，仅使用 AI 文本对话。"
        case .invalidToolCall: "模型返回了不支持的工具或无效参数。请明确指定一个事项后重试。"
        case .responseTooLarge: "模型回复过长，未显示。请缩小提问范围后重试。"
        case .workspaceUnavailable: "当前无法打开这个工作区，请返回工作台后重试。"
        }
    }
}

@MainActor
final class WorkbenchModelSettings: ObservableObject {
    static let shared = WorkbenchModelSettings(defaults: .standard, keychain: WorkbenchModelKeychain())
    static let storageKey = "workbench.assistant.modelConfiguration.v1"

    @Published private(set) var configuration: WorkbenchModelConfiguration
    @Published private(set) var contextID = UUID()
    private let defaults: UserDefaults
    private let keychain: any WorkbenchModelKeyStoring
    private let client: WorkbenchModelClient

    init(defaults: UserDefaults, keychain: any WorkbenchModelKeyStoring, client: WorkbenchModelClient = .init()) {
        self.defaults = defaults
        self.keychain = keychain
        self.client = client
        configuration = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(WorkbenchModelConfiguration.self, from: $0) } ?? .init()
    }

    func save(_ draft: WorkbenchModelConfiguration, keyChange: WorkbenchModelConfiguration.KeyChange) throws {
        var saved = draft
        let url = try saved.validatedBaseURL()
        saved.baseURL = url.absoluteString
        saved.model = saved.modelID
        saved.embeddingModel = saved.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if saved.isEnabled { try saved.validateModel() }
        let data = try JSONEncoder().encode(saved)
        switch keyChange {
        case .keep: break
        case .replace(let key):
            try Self.validateKey(key)
            try keychain.setKey(key, for: Self.account(provider: saved.provider, url: url))
        case .remove:
            try keychain.setKey(nil, for: Self.account(provider: saved.provider, url: url))
        }
        guard configuration != saved || keyChange != .keep else { return }
        defaults.set(data, forKey: Self.storageKey)
        configuration = saved
        contextID = UUID()
    }

    func conversationConnection() throws -> WorkbenchModelConnection? {
        guard configuration.isEnabled else { return nil }
        return try connection(for: configuration, keyChange: .keep)
    }

    func testConnection(_ draft: WorkbenchModelConfiguration, keyChange: WorkbenchModelConfiguration.KeyChange) async throws {
        let connection = try connection(for: draft, keyChange: keyChange)
        _ = try await connection.reply([.init(role: .user, content: "请只回复 OK。")])
    }

    func testToolCalling(_ draft: WorkbenchModelConfiguration, keyChange: WorkbenchModelConfiguration.KeyChange) async throws {
        let connection = try connection(for: draft, keyChange: keyChange)
        let result = try await connection.complete([.init(role: .user,
            content: "请调用 workbench_tool_help，参数 tool 为 random_clock。必须返回函数调用，不要回复文字。")], true)
        guard case .tool(.help(.randomClock)) = result else { throw WorkbenchModelError.toolCallingUnavailable }
        // Only verify the wire contract; never execute a tool from the settings panel.
    }

    private func connection(for configuration: WorkbenchModelConfiguration,
                            keyChange: WorkbenchModelConfiguration.KeyChange) throws -> WorkbenchModelConnection {
        let url = try configuration.validatedBaseURL()
        try configuration.validateModel()
        let key: String?
        switch keyChange {
        case .keep: key = try keychain.key(for: Self.account(provider: configuration.provider, url: url))
        case .replace(let replacement): key = replacement
        case .remove: key = nil
        }
        if let key { try Self.validateKey(key) }
        let client = self.client
        return WorkbenchModelConnection(id: contextID, allowsTools: configuration.allowsTools) { messages, includeTools in
            try await client.complete(baseURL: url, configuration: configuration, key: key, messages: messages,
                                      includeTools: configuration.allowsTools && includeTools)
        }
    }

    private static func account(provider: WorkbenchModelConfiguration.Provider, url: URL) -> String {
        "\(provider.rawValue)|\(url.absoluteString)"
    }

    private static func validateKey(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 4096,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw WorkbenchModelError.invalidKey }
    }
}

protocol WorkbenchModelKeyStoring {
    func key(for account: String) throws -> String?
    func setKey(_ key: String?, for account: String) throws
}

struct WorkbenchModelKeychain: WorkbenchModelKeyStoring {
    private func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "childe.kria.workbench.model",
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }

    func key(for account: String) throws -> String? {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw WorkbenchModelError.keychain }
        return key
    }

    func setKey(_ key: String?, for account: String) throws {
        var query = query(account: account)
        guard let key else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw WorkbenchModelError.keychain }
            return
        }
        let data = Data(key.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw WorkbenchModelError.keychain }
        query[kSecValueData as String] = data
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw WorkbenchModelError.keychain }
    }
}

struct WorkbenchModelConnection: Sendable {
    let id: UUID
    var allowsTools = true
    let complete: @Sendable ([WorkbenchModelMessage], Bool) async throws -> WorkbenchModelOutput

    func reply(_ messages: [WorkbenchModelMessage]) async throws -> String {
        guard case .text(let text) = try await complete(messages, false) else { throw WorkbenchModelError.invalidResponse }
        return text
    }
}

enum WorkbenchModelOutput: Equatable, Sendable {
    case text(String)
    case tool(WorkbenchModelTool)
}

enum WorkbenchModelTool: Equatable, Sendable {
    case help(WorkbenchSkill)
    case pending(WorkbenchReminderScope)
    case draft(ReminderArguments)
    case openWorkspace(WorkbenchSkill)
    case randomClockStatus
    case setRandomClockEnabled(Bool)
    case configureRandomClock(RandomClockInterval, start: Bool)

    private struct ClockEnabledArguments: Decodable { let enabled: Bool }
    private struct ClockIntervalArguments: Decodable {
        let minimum_minutes: Int
        let maximum_minutes: Int
        let start: Bool
    }

    struct ReminderArguments: Decodable, Equatable, Sendable {
        let title: String
        let date: String
        let time: String
        let strong_alert: Bool
    }

    struct Definition: Encodable {
        let type = "function"
        let function: Function

        struct Function: Encodable {
            let name: String
            let description: String
            let parameters: Parameters
        }

        struct Parameters: Encodable {
            let type = "object"
            let properties: [String: Property]
            let required: [String]
            let additionalProperties = false
        }

        struct Property: Encodable {
            let type: String
            var description: String? = nil
            var values: [String]? = nil
            enum CodingKeys: String, CodingKey { case type, description, values = "enum" }
        }
    }

    private enum Name: String {
        case help = "workbench_tool_help"
        case pending = "list_pending_reminders"
        case draft = "draft_reminder"
        case open = "open_workbench_skill"
        case clockStatus = "get_random_clock_status"
        case clockEnabled = "set_random_clock_enabled"
        case clockInterval = "configure_random_clock"
    }

    static let definitions: [Definition] = [
        define(.help, "仅展示工作台组件的使用说明，不操作组件。", [
            "tool": .init(type: "string", description: WorkbenchSkill.allCases.map { "\($0.rawValue)：\($0.title)" }.joined(separator: "；"),
                          values: WorkbenchSkill.allCases.map(\.rawValue))
        ]),
        define(.pending, "仅在应用内展示今天到期或全部未完成的提醒。", [
            "scope": .init(type: "string", values: ["today", "all"])
        ]),
        define(.draft, "根据用户明确给出的一件事和时间生成本机草稿，不创建提醒。缺少事项或时间、存在歧义或要求重复时不要调用，请追问。", [
            "title": .init(type: "string", description: "明确的单行提醒事项"),
            "date": .init(type: "string", description: "按提供的本机日期和时区换算的 YYYY-MM-DD"),
            "time": .init(type: "string", description: "明确的 24 小时时间 HH:mm"),
            "strong_alert": .init(type: "boolean", description: "仅当用户要求强力提醒或响铃时为 true")
        ]),
        define(.open, "仅在用户明确要求打开批量访问、抓包代理或强力提醒面板时使用。只打开界面，不执行网络请求、不启动抓包、不读取组件数据。", [
            "skill": .init(type: "string", values: WorkbenchSkill.allCases.filter(\.canOpenWorkspace).map(\.rawValue))
        ]),
        define(.clockStatus, "查询随机闹钟是否开启、当前间隔和下一次提醒，不改变状态。", [:]),
        define(.clockEnabled, "开启或关闭随机闹钟，沿用已有间隔；由用户在本机确认。需要同时改间隔并开启时，改用 configure_random_clock。", [
            "enabled": .init(type: "boolean", description: "开启为 true，关闭为 false")
        ]),
        define(.clockInterval, "调整随机闹钟间隔，由用户在本机确认。需要明确两个边界；若用户给出固定分钟数，两端填相同值。最短不得大于最长。", [
            "minimum_minutes": .init(type: "integer", description: "最短间隔，1–120 分钟"),
            "maximum_minutes": .init(type: "integer", description: "最长间隔，1–120 分钟"),
            "start": .init(type: "boolean", description: "仅当用户还明确要求开启闹钟时为 true；false 表示保持现有开关状态，不关闭闹钟")
        ])
    ]

    private static func define(_ name: Name, _ description: String, _ properties: [String: Definition.Property]) -> Definition {
        .init(function: .init(name: name.rawValue, description: description,
                              parameters: .init(properties: properties, required: properties.keys.sorted())))
    }

    static func decode(name: String, arguments: String) throws -> Self {
        guard let name = Name(rawValue: name), arguments.utf8.count <= 4096 else { throw WorkbenchModelError.invalidToolCall }
        let data = Data(arguments.utf8)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let definition = definitions.first(where: { $0.function.name == name.rawValue }),
              Set(json.keys) == Set(definition.function.parameters.required) else { throw WorkbenchModelError.invalidToolCall }
        switch name {
        case .help:
            if let tool = json["tool"] as? String, let skill = WorkbenchSkill(rawValue: tool) { return .help(skill) }
        case .pending:
            if json["scope"] as? String == "today" { return .pending(.today) }
            if json["scope"] as? String == "all" { return .pending(.all) }
        case .draft:
            if let draft = try? JSONDecoder().decode(ReminderArguments.self, from: data) { return .draft(draft) }
        case .open:
            if let id = json["skill"] as? String, let skill = WorkbenchSkill(rawValue: id), skill.canOpenWorkspace {
                return .openWorkspace(skill)
            }
        case .clockStatus:
            return .randomClockStatus
        case .clockEnabled:
            if let change = try? JSONDecoder().decode(ClockEnabledArguments.self, from: data) {
                return .setRandomClockEnabled(change.enabled)
            }
        case .clockInterval:
            if let change = try? JSONDecoder().decode(ClockIntervalArguments.self, from: data),
               let interval = RandomClockInterval(minimum: String(change.minimum_minutes), maximum: String(change.maximum_minutes)) {
                return .configureRandomClock(interval, start: change.start)
            }
        }
        throw WorkbenchModelError.invalidToolCall
    }
}

struct WorkbenchModelMessage: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case system, user, assistant }
    let role: Role
    let content: String
}

struct WorkbenchModelClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private let transport: Transport

    init(transport: @escaping Transport = WorkbenchModelClient.send) { self.transport = transport }

    private struct Payload: Encodable {
        let model: String
        let messages: [WorkbenchModelMessage]
        let temperature: Double
        let stream = false
        let max_tokens = 1024
        let tools: [WorkbenchModelTool.Definition]?
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                struct Call: Decodable {
                    struct Function: Decodable { let name: String; let arguments: String }
                    let type: String
                    let function: Function
                }
                let content: String?
                let toolCalls: [Call]?
                enum CodingKeys: String, CodingKey { case content, toolCalls = "tool_calls" }
            }
            let message: Message
        }
        let choices: [Choice]
    }

    func reply(baseURL: URL, configuration: WorkbenchModelConfiguration, key: String?,
               messages: [WorkbenchModelMessage]) async throws -> String {
        guard case .text(let text) = try await complete(baseURL: baseURL, configuration: configuration, key: key,
                                                        messages: messages, includeTools: false) else {
            throw WorkbenchModelError.invalidResponse
        }
        return text
    }

    func complete(baseURL: URL, configuration: WorkbenchModelConfiguration, key: String?, messages: [WorkbenchModelMessage],
                  includeTools: Bool) async throws -> WorkbenchModelOutput {
        let endpoint = baseURL.appending(path: "chat/completions")
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(Payload(model: configuration.modelID, messages: messages,
                                                          temperature: configuration.temperature,
                                                          tools: includeTools ? WorkbenchModelTool.definitions : nil))
        let (data, status): (Data, Int)
        do {
            (data, status) = try await transport(request)
        } catch let error as WorkbenchModelError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw WorkbenchModelError.network
        }
        try Task.checkCancellation()
        guard (200..<300).contains(status) else { throw WorkbenchModelError.http(status) }
        guard let completion = try? JSONDecoder().decode(Completion.self, from: data),
              let message = completion.choices.first?.message else { throw WorkbenchModelError.invalidResponse }
        if let calls = message.toolCalls, !calls.isEmpty {
            guard includeTools, calls.count == 1, let call = calls.first, call.type == "function" else {
                throw WorkbenchModelError.invalidToolCall
            }
            return .tool(try WorkbenchModelTool.decode(name: call.function.name, arguments: call.function.arguments))
        }
        guard let text = message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw WorkbenchModelError.invalidResponse
        }
        guard text.utf8.count <= 32_768 else { throw WorkbenchModelError.responseTooLarge }
        return .text(text)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 65
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw WorkbenchModelError.invalidResponse
        }
        let status = http.statusCode
        guard (200..<300).contains(status) else { bytes.task.cancel(); return (Data(), status) }
        let limit = 1_048_576
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { bytes.task.cancel(); throw WorkbenchModelError.responseTooLarge }
            data.append(byte)
        }
        return (data, status)
    }
}
