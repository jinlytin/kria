import Combine
import CryptoKit
import Foundation

struct ReminderPlanningContext {
    let now: Date
    let timeZone: TimeZone
}

struct ReminderDraft: Equatable {
    var title: String
    var dueAt: Date
    var timeZone: TimeZone
    var strongAlert: Bool

    var repeatedTimeOccurrences: [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var parts = calendar.dateComponents([.hour, .minute], from: dueAt)
        parts.second = 0
        let searchStart = calendar.startOfDay(for: dueAt).addingTimeInterval(-1)
        guard let first = calendar.nextDate(after: searchStart, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .first),
              let last = calendar.nextDate(after: searchStart, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .last),
              first != last, calendar.isDate(first, inSameDayAs: dueAt), calendar.isDate(last, inSameDayAs: dueAt)
        else { return [] }
        return [first, last]
    }
}

enum ReminderCandidate {
    case draft(ReminderDraft)
    case needsTitle(ReminderDraft)
    case clarify(String)
}

protocol ReminderCandidateProviding {
    func propose(_ input: String, context: ReminderPlanningContext) -> ReminderCandidate
}

struct LocalReminderCandidateProvider: ReminderCandidateProviding {
    private static let pattern = try! NSRegularExpression(pattern:
        #"^(?:(北京时间)\s*)?(今天|今日|今晚|明天|明日|明早|明晚|后天|\d{4}-\d{2}-\d{2})\s*(?:(北京时间)\s*)?(上午|早上|中午|下午|晚上|凌晨)?\s*([0-9]{1,2}|[零一二两三四五六七八九十]{1,3})\s*(?:[:：]([0-9]{2})|[点时](?:\s*(半|[0-9]{1,2}|[零一二两三四五六七八九十]{1,3})\s*分?)?)\s*(?:[，,]\s*)?(强力|强)?提醒我\s*([^\n]*)$"#)
    private static let creationPhrase = try! NSRegularExpression(pattern:
        #"^(?:请)?(?:帮我)?(?:创建|设置|新建|添加|设)(?:一个|一条)?\s*(.+?)\s*(?:的)?(强力|强)?提醒(?:\s*[:：]\s*([^\n]+))?$"#)

    static func isCreationRequest(_ text: String) -> Bool { creationParts(text) != nil }

    static func hasRecognizableTime(_ input: String) -> Bool {
        let text = normalizedInput(input)
        return pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func normalizedInput(_ input: String) -> String {
        creationParts(input).map { "\($0.time)\($0.intensity)提醒我\($0.title)" }
            ?? input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func creationParts(_ input: String) -> (time: String, intensity: String, title: String)? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！？!?")))
        guard let match = creationPhrase.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func field(_ index: Int) -> String { Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
        return (field(1), field(2), field(3))
    }

    func propose(_ input: String, context: ReminderPlanningContext) -> ReminderCandidate {
        guard input.count <= 500 else { return .clarify("输入过长，请只写一件事（最多 500 字）。") }
        let creation = Self.creationParts(input)
        let text = Self.normalizedInput(input)
        guard let match = Self.pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return .clarify("请写清日期、几点和要做的事，例如「明天上午九点提醒我交材料」。也可以手动填写。")
        }
        func field(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
        guard let day = field(2), let hours = field(5), var hour = Self.number(hours), let rawTitle = field(9) else {
            return .clarify("没有读到完整的时间或事项，请手动填写。")
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！？!?")))
        if title.isEmpty && creation == nil { return .clarify("请补充需要提醒的事项。") }
        guard title.range(of: #"(?:[，。；;、]|并|再|同时)\s*[^，。；;、]{0,24}提醒我"#,
                          options: .regularExpression) == nil else {
            return .clarify("这一版一次只创建一条提醒，请分别输入。")
        }
        let zone = (field(1) != nil || field(3) != nil) ? (TimeZone(identifier: "Asia/Shanghai") ?? context.timeZone) : context.timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let inferredPeriod = ["今晚", "明晚"].contains(day) ? "晚上" : day == "明早" ? "早上" : nil
        if let inferredPeriod, let explicitPeriod = field(4),
           !(explicitPeriod == inferredPeriod || (inferredPeriod == "早上" && explicitPeriod == "上午")) {
            return .clarify("日期和时段有冲突，请写明日期和 24 小时时间。")
        }
        let explicitPeriod = field(4)
        if let inferredPeriod, explicitPeriod == nil, field(6) != nil {
            let agrees = inferredPeriod == "晚上" ? (18..<24).contains(hour) : (0..<12).contains(hour)
            guard agrees else { return .clarify("时段和 24 小时时间有冲突，请只写明确的日期和时间。") }
        }
        let period = explicitPeriod ?? (field(6) == nil ? inferredPeriod : nil)
        let minuteToken = field(6) ?? field(7) ?? "0"
        guard let minute = minuteToken == "半" ? 30 : Self.number(minuteToken), (0..<60).contains(minute) else {
            return .clarify("分钟必须在 0 到 59 之间。")
        }
        switch period {
        case "下午", "晚上":
            guard (1...12).contains(hour), period != "晚上" || hour != 12 else {
                return .clarify("请写明日期和 24 小时时间；如果是午夜，请用次日 00:00。")
            }
            hour = hour % 12 + 12
        case "中午":
            guard hour == 12 || (1...2).contains(hour) else { return .clarify("中午的时间不明确，请改用 24 小时制。") }
            if hour != 12 { hour += 12 }
        case "上午", "早上":
            guard (1...11).contains(hour) else { return .clarify("上午的时间不明确，请改用 24 小时制。") }
        case "凌晨":
            if hour == 12 { hour = 0 }
            guard (0...5).contains(hour) else { return .clarify("凌晨的时间不明确，请改用 24 小时制。") }
        default:
            // In Chinese, an unqualified “九点” does not reliably distinguish AM from PM.
            if field(6) == nil, (1...12).contains(hour) { return .clarify("请说明上午或下午，也可以用 09:00 / 21:00。") }
        }
        guard (0..<24).contains(hour) else { return .clarify("小时必须在 0 到 23 之间。") }

        let dateParts: DateComponents
        if day.contains("-") {
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, (1...9999).contains(parts[0]) else { return .clarify("请检查日期。") }
            dateParts = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        } else {
            let offset = day == "后天" ? 2 : day.hasPrefix("明") ? 1 : 0
            guard let date = calendar.date(byAdding: .day, value: offset, to: context.now) else { return .clarify("请检查日期。") }
            dateParts = calendar.dateComponents([.year, .month, .day], from: date)
        }
        // Foundation may normalize invalid dates, so verify both the day and the matching clock time.
        guard let noon = calendar.date(from: DateComponents(year: dateParts.year, month: dateParts.month,
                                                           day: dateParts.day, hour: 12)),
              calendar.dateComponents([.year, .month, .day], from: noon) == dateParts else {
            return .clarify("这一天不存在，请检查日期。")
        }
        let start = calendar.startOfDay(for: noon).addingTimeInterval(-1)
        let clock = DateComponents(hour: hour, minute: minute, second: 0)
        let containsTimeOnDay: (Date) -> Bool = { calendar.isDate($0, inSameDayAs: noon) }
        guard let first = calendar.nextDate(after: start, matching: clock, matchingPolicy: .strict,
                                            repeatedTimePolicy: .first), containsTimeOnDay(first),
              let last = calendar.nextDate(after: start, matching: clock, matchingPolicy: .strict,
                                           repeatedTimePolicy: .last), containsTimeOnDay(last) else {
            return .clarify("这个本地时间不存在（可能遇到夏令时切换），请选择其他时间。")
        }
        guard first == last else { return .clarify("这个本地时间有两次（夏令时切换），请手动选定并核对 UTC 偏移。") }
        guard first > context.now else { return .clarify("这个时间已经过去，请改用将来的时间。") }
        let draft = ReminderDraft(title: title, dueAt: first, timeZone: zone, strongAlert: field(8) != nil)
        return title.isEmpty ? .needsTitle(draft) : .draft(draft)
    }

    private static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let digits: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
                                        "六": 6, "七": 7, "八": 8, "九": 9]
        if text.count == 1, let digit = text.first, let value = digits[digit] { return value }
        let units = text.split(separator: "十", omittingEmptySubsequences: false)
        guard units.count == 2, units.allSatisfy({ $0.count <= 1 }),
              let tens = units[0].isEmpty ? 1 : units[0].first.flatMap({ digits[$0] }),
              let ones = units[1].isEmpty ? 0 : units[1].first.flatMap({ digits[$0] }), tens > 0 else { return nil }
        return tens * 10 + ones
    }
}

struct ApprovedReminderPreview: Equatable, Identifiable {
    let id: UUID
    let draft: ReminderDraft
    let reviewedAt: Date

    var fingerprint: Data {
        // Length-prefix the free text; all other fields are normalized local values.
        let bytes = "reminder.create@1|kria.local/strong-reminders|\(draft.title.utf8.count):\(draft.title)|" +
            "\(Int64(draft.dueAt.timeIntervalSince1970))|\(draft.timeZone.identifier)|\(draft.strongAlert)"
        return Data(SHA256.hash(data: Data(bytes.utf8)))
    }
}

@MainActor
final class ReminderAssistant: ObservableObject {
    static let enabledKey = "Kria.ReminderAssistant.enabled"
    @Published private(set) var preview: ApprovedReminderPreview?
    @Published private(set) var receipt: ReminderCreationReceipt?
    @Published private(set) var message: String?
    @Published private(set) var needsVerification = false
    @Published private(set) var recentReceipts: [ReminderCreationReceipt] = []
    private let store: StrongReminderStore
    private let provider: any ReminderCandidateProviding
    private let clock: () -> Date

    init(store: StrongReminderStore, provider: any ReminderCandidateProviding = LocalReminderCandidateProvider(),
         clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.provider = provider
        self.clock = clock
    }

    func propose(_ input: String, zone: TimeZone = .current) -> ReminderDraft? {
        guard !needsVerification else { return nil }
        edit()
        switch provider.propose(input, context: .init(now: clock(), timeZone: zone)) {
        case .draft(let draft): return draft
        case .needsTitle(let draft):
            message = "要提醒你做什么？请在下方补充事项名称，再核对提醒。"
            return draft
        case .clarify(let explanation): message = explanation; return nil
        }
    }

    func modelDateContext(in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "本机当前日期与时间：\(formatter.string(from: clock()))，时区：\(zone.identifier)。"
    }

    func proposeModelDraft(_ arguments: WorkbenchModelTool.ReminderArguments, in zone: TimeZone) throws -> ReminderDraft {
        let title = arguments.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidTitle(title),
              arguments.date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil,
              arguments.time.wholeMatch(of: /[0-9]{2}:[0-9]{2}/) != nil else { throw WorkbenchModelError.invalidToolCall }
        let signal = arguments.strong_alert ? "强力提醒我" : "提醒我"
        switch LocalReminderCandidateProvider().propose("\(arguments.date) \(arguments.time)\(signal)\(title)",
                                                        context: .init(now: clock(), timeZone: zone)) {
        case .draft(let draft) where draft.dueAt.timeIntervalSince(clock()) < 366 * 5 * 86_400: return draft
        default: throw WorkbenchModelError.invalidToolCall
        }
    }

    private static func isValidTitle(_ title: String) -> Bool {
        !title.isEmpty && title.count <= 160 && !title.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }
    }

    func edit() {
        guard !needsVerification else { return }
        preview = nil
        receipt = nil
        message = nil
    }

    func review(_ draft: ReminderDraft) {
        guard !needsVerification else { return }
        edit()
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidTitle(title) else {
            message = "请输入 1–160 字的单行提醒事项。"
            return
        }
        let now = clock()
        let epoch = draft.dueAt.timeIntervalSince1970
        guard epoch.isFinite else { message = "请选择有效的日期和时间。"; return }
        let dueAt = Date(timeIntervalSince1970: floor(epoch / 60) * 60)
        guard dueAt > now, dueAt.timeIntervalSince(now) < 366 * 5 * 86_400 else {
            message = "请选择未来五年内、至少到下一分钟的时间。"
            return
        }
        preview = .init(id: UUID(), draft: .init(title: title, dueAt: dueAt, timeZone: draft.timeZone,
                                                 strongAlert: draft.strongAlert), reviewedAt: now)
    }

    func confirm(_ id: UUID) {
        guard !needsVerification, receipt == nil, let preview, preview.id == id else { return }
        let now = clock()
        guard now >= preview.reviewedAt, now.timeIntervalSince(preview.reviewedAt) <= 300, preview.draft.dueAt > now else {
            self.preview = nil
            message = "预览已过期或时间已到，请重新核对后再确认。"
            return
        }
        var item = StrongReminderItem()
        item.title = preview.draft.title
        item.date = preview.draft.dueAt
        item.originalTimeZoneID = preview.draft.timeZone.identifier
        item.hasDate = true
        item.hasTime = true
        item.strongAlert = preview.draft.strongAlert
        let proposed = ReminderCreationReceipt(operationID: preview.id, reminderID: item.id,
                                               fingerprint: preview.fingerprint, createdAt: now)
        do {
            receipt = try store.create(item, receipt: proposed)
            message = nil
            refreshReceipts()
        } catch StrongReminderStorageError.unavailable {
            self.preview = nil
            message = store.persistenceError ?? "本机提醒库不可用，未尝试写入。"
        } catch StrongReminderStorageError.concurrentChange {
            self.preview = nil
            message = "提醒库发生了并发修改，本次未写入。请重新核对。"
        } catch {
            resolve(preview)
        }
    }

    func verify() {
        guard needsVerification, let preview else { return }
        resolve(preview)
    }

    func refreshReceipts() { recentReceipts = (try? store.recentCreationReceipts()) ?? [] }

    func reminderTitle(for receipt: ReminderCreationReceipt) -> String? {
        store.item(id: receipt.reminderID)?.displayTitle
    }

    func pendingReminders(_ scope: WorkbenchReminderScope, in zone: TimeZone) -> WorkbenchConversationReply {
        guard store.persistenceError == nil else {
            return .init(text: "暂时无法读取本机提醒，不能确定待办数量。")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.dateInterval(of: .day, for: clock())
        let reminders = store.items.compactMap { item -> WorkbenchConversationReply.Reminder? in
            guard !item.isCompleted else { return nil }
            let dueAt = item.dueDate(calendar: calendar)
            if scope == .today {
                guard let dueAt, let today, dueAt >= today.start, dueAt < today.end else { return nil }
            }
            return .init(id: item.id, title: item.displayTitle, dueAt: dueAt, timeZone: zone)
        }.sorted { ($0.dueAt ?? .distantFuture, $0.id.uuidString) < ($1.dueAt ?? .distantFuture, $1.id.uuidString) }
        let subject = scope == .today ? "今天到期的提醒" : "待处理提醒"
        let suffix = reminders.count > 5 ? "，以下是前 5 项。" : "。"
        return .init(text: reminders.isEmpty ? "没有\(subject)。" : "\(subject)有 \(reminders.count) 项\(suffix)",
                     reminders: Array(reminders.prefix(5)), reminderScope: scope)
    }

    func makeManualDraft(zone: TimeZone = .current) -> ReminderDraft {
        ReminderDraft(title: "", dueAt: clock().addingTimeInterval(900), timeZone: zone, strongAlert: false)
    }

    private func resolve(_ preview: ApprovedReminderPreview) {
        do {
            let found = try store.verifyCreation(operationID: preview.id)
            needsVerification = false
            if let found, found.fingerprint == preview.fingerprint {
                receipt = found
                message = nil
                refreshReceipts()
            } else {
                self.preview = nil
                message = "未能保存此提醒。请检查本机提醒库，再重新核对和确认。"
            }
        } catch {
            needsVerification = true
            message = "暂时无法确认保存结果。请先核对回执，不要重复提交。"
        }
    }
}

enum WorkbenchReminderScope: Equatable, Sendable { case all, today }

struct WorkbenchConversationReply: Equatable {
    struct Reminder: Identifiable, Equatable {
        let id: UUID
        let title: String
        let dueAt: Date?
        let timeZone: TimeZone
    }

    let text: String
    var reminders: [Reminder] = []
    var reminderScope: WorkbenchReminderScope? = nil
    var modelContextID: UUID? = nil
    var toolLabel: String? = nil
}

enum WorkbenchSkill: String, CaseIterable, Sendable {
    case batchAccess = "batch_access"
    case customs = "customs"
    case randomClock = "random_clock"
    case reminder = "strong_reminder"

    var title: String {
        switch self {
        case .batchAccess: "批量访问"
        case .customs: "抓包代理"
        case .randomClock: "随机闹钟"
        case .reminder: "强力提醒"
        }
    }

    var description: String {
        switch self {
        case .batchAccess: "可以在对话中打开批量访问工作区；导入、编辑和执行请求需在工作区手动完成。"
        case .customs: "可以在对话中打开抓包代理工作区；启动代理、抓包和修改配置需在工作区手动完成。"
        case .randomClock: "可以查询状态、开启或关闭闹钟，或调整随机间隔（1–120 分钟）；变更须在本机确认。"
        case .reminder: "可以查询今天或全部待办、打开提醒面板，或拟定一条提醒并在本机核对后创建。"
        }
    }

    var canOpenWorkspace: Bool { self != .randomClock }
}

enum WorkbenchConversationRequest: Equatable {
    case guide, toolHelp(WorkbenchSkill), pending(WorkbenchReminderScope), draftReminder, unsupported

    static let guidePrompt = "工作台能做什么？"
    static let pendingPrompt = "我有哪些待办提醒？"
    static let reminderPrompt = "明天上午九点提醒我交材料"
    static var guideReply: String {
        let skills = WorkbenchSkill.allCases.map(\.title).joined(separator: "、")
        return "工作台有\(skills)。可在本机查询待办和拟定提醒。启用 AI 和 Skill 调用后，还可以通过对话打开工作区、查询或调整随机闹钟。"
    }

    static func route(_ text: String, following scope: WorkbenchReminderScope?) -> Self {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "？?。！!")))
        switch key {
        case "你好", "你能做什么", "你会什么", "工作台能做什么", "工作台有哪些工具", "帮助": return .guide
        case "我有哪些待办提醒", "查看待办提醒", "查看待办", "有哪些待办", "还有哪些提醒": return .pending(.all)
        case "今天有哪些待办提醒", "查看今天的提醒", "今天有哪些提醒": return .pending(.today)
        case "今天的呢", "只看今天": return scope == nil ? .unsupported : .pending(.today)
        case "全部的呢", "看全部": return scope == nil ? .unsupported : .pending(.all)
        default:
            if let skill = WorkbenchSkill.allCases.first(where: {
                key == $0.title || key == "\($0.title)怎么用" || key == "\($0.title)是什么"
            }) { return .toolHelp(skill) }
            return key.contains("提醒我") || key == "创建提醒" || key == "设置提醒"
                || LocalReminderCandidateProvider.isCreationRequest(key) ? .draftReminder : .unsupported
        }
    }
}

struct WorkbenchSkillConfirmation: Equatable, Identifiable {
    enum Action: Equatable {
        case setRandomClockEnabled(Bool)
        case configureRandomClock(RandomClockInterval, start: Bool)

        var summary: String {
            switch self {
            case .setRandomClockEnabled(let enabled):
                enabled ? "开启随机闹钟（沿用现有间隔）" : "关闭随机闹钟"
            case .configureRandomClock(let interval, let start):
                "将随机闹钟间隔设为 \(interval.minimum)–\(interval.maximum) 分钟" + (start ? "并开启闹钟" : "（保持当前开关状态）")
            }
        }
    }

    let id = UUID()
    let action: Action
}

// Per workbench window. Neither the transcript nor the unsubmitted composer is persisted.
@MainActor
final class ReminderAssistantSession: ObservableObject {
    struct Turn: Identifiable, Equatable {
        let id = UUID()
        let input: String
        let response: WorkbenchConversationReply

    }

    enum Activity: Equatable {
        case idle, conversation, draft, awaitingConfirmation, verifying, saved
    }

    let assistant: ReminderAssistant
    @Published private(set) var isExpanded = false
    @Published var input = ""
    @Published private(set) var submittedInput: String?
    @Published private(set) var history: [Turn] = []
    @Published private(set) var draft: ReminderDraft?
    @Published private(set) var explicitOccurrence: Date?
    @Published private(set) var turnID = UUID()
    @Published private(set) var isWaitingForModel = false
    @Published private(set) var draftCameFromModel = false
    @Published private(set) var skillConfirmation: WorkbenchSkillConfirmation?
    private let randomClock: RandomClockViewModel
    private let openWorkspace: @MainActor (WorkbenchSkill) throws -> Void
    private let modelConnection: @MainActor () throws -> WorkbenchModelConnection?
    private var modelTask: Task<Void, Never>?
    private var modelRequestID: UUID?

    init(assistant: ReminderAssistant, randomClock: RandomClockViewModel? = nil,
         openWorkspace: @escaping @MainActor (WorkbenchSkill) throws -> Void = { _ in throw WorkbenchModelError.workspaceUnavailable },
         modelConnection: @escaping @MainActor () throws -> WorkbenchModelConnection? = { nil }) {
        self.assistant = assistant
        self.randomClock = randomClock ?? .shared
        self.openWorkspace = openWorkspace
        self.modelConnection = modelConnection
    }

    deinit { modelTask?.cancel() }

    var activity: Activity {
        if assistant.needsVerification { return .verifying }
        if assistant.receipt != nil { return .saved }
        if assistant.preview != nil || skillConfirmation != nil { return .awaitingConfirmation }
        if draft != nil { return .draft }
        if submittedInput != nil || !history.isEmpty || !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .conversation
        }
        return .idle
    }

    var canSendMessage: Bool {
        isExpanded && !isWaitingForModel && skillConfirmation == nil && !assistant.needsVerification
            && (assistant.receipt != nil || (draft == nil && assistant.preview == nil))
    }

    var canSend: Bool {
        canSendMessage && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canReview: Bool {
        guard isExpanded, let draft, assistant.preview == nil, !assistant.needsVerification,
              !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return draft.repeatedTimeOccurrences.isEmpty || explicitOccurrence == draft.dueAt
    }

    func expand() {
        guard !isExpanded else { return }
        assistant.refreshReceipts()
        isExpanded = true
    }

    func collapse() { isExpanded = false }

    func disable() {
        stopModelReply()
        invalidateSkillConfirmation()
        collapse()
        // Retain a reminder draft, but require fresh review after the capability was turned off.
        if activity == .awaitingConfirmation { assistant.edit() }
    }

    func send(zone: TimeZone = .current) {
        guard canSend else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        archiveCurrentTurn()
        input = ""
        let scope = history.last?.response.reminderScope
        resetCurrentTurn()
        if text.count > 500 {
            record("（消息超过 500 字）", .init(text: "消息太长了。请缩短到 500 字以内再发送。"))
        } else {
            switch WorkbenchConversationRequest.route(text, following: scope) {
            case .guide:
                record(text, .init(text: WorkbenchConversationRequest.guideReply))
            case .toolHelp(let tool):
                record(text, .init(text: tool.description))
            case .pending(let scope):
                record(text, assistant.pendingReminders(scope, in: zone))
            case .draftReminder where LocalReminderCandidateProvider.hasRecognizableTime(text):
                startLocalDraft(text, zone: zone)
            case .draftReminder:
                replyWithModel(to: text, zone: zone, fallbackToLocalDraft: true)
            case .unsupported:
                replyWithModel(to: text, zone: zone)
            }
        }
        turnID = UUID()
    }

    private func startLocalDraft(_ text: String, zone: TimeZone) {
        submittedInput = text
        draft = assistant.propose(text, zone: zone)
    }

    private func replyWithModel(to text: String, zone: TimeZone, fallbackToLocalDraft: Bool = false) {
        let connection: WorkbenchModelConnection
        do {
            guard let configured = try modelConnection() else {
                if fallbackToLocalDraft {
                    startLocalDraft(text, zone: zone)
                } else {
                    record(text, .init(text: "这条消息超出了当前本机助手的能力。可以问「工作台能做什么」、查「我有哪些待办提醒」，或在设置中开启 AI 对话。没有执行任何操作。"))
                }
                return
            }
            if fallbackToLocalDraft && !configured.allowsTools {
                startLocalDraft(text, zone: zone)
                return
            }
            connection = configured
        } catch {
            recordModelError(error, for: text)
            return
        }
        // Never serialize the visible transcript. Only exchanges already sent with this configuration may be reused.
        let instruction = connection.allowsTools
            ? "你是 Kria 工作台的 AI 助手。聊天和一般问题直接回答；用户明确要求工作台操作时，根据声明的 Skill 选择最多一个函数调用。信息不足先追问，不能猜测时间、事项或闹钟间隔；用户补充后可结合近期对话调用。打开工作区不等于执行请求或启动抓包。不支持的操作请如实说明。结果由本机展示，修改需用户在本机确认，不要声称已执行，也不要编造本机数据。"
            : "你是 Kria 的对话助手。只提供文本回答；你不能读取本机工具或提醒数据，也不能执行操作。不要声称已执行任何操作。"
        let dateContext = connection.allowsTools ? "\n\(assistant.modelDateContext(in: zone))" : ""
        var messages: [WorkbenchModelMessage] = [.init(role: .system, content: instruction + dateContext)]
        for turn in history.filter({ $0.response.modelContextID == connection.id }).suffix(4) {
            messages.append(.init(role: .user, content: turn.input))
            messages.append(.init(role: .assistant, content: String(turn.response.text.prefix(2_000))))
        }
        messages.append(.init(role: .user, content: text))
        let requestID = UUID()
        modelRequestID = requestID
        submittedInput = text
        isWaitingForModel = true
        modelTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let output = try await connection.complete(messages, connection.allowsTools)
                guard !Task.isCancelled, let self, self.modelRequestID == requestID else { return }
                switch output {
                case .text(let reply):
                    self.record(text, .init(text: reply, modelContextID: connection.id))
                    self.finishModelReply()
                case .tool(let tool):
                    guard connection.allowsTools else { throw WorkbenchModelError.invalidToolCall }
                    try self.applyTool(tool, to: text, zone: zone)
                }
            } catch {
                guard !Task.isCancelled, let self, self.modelRequestID == requestID else { return }
                self.recordModelError(error, for: text)
                self.finishModelReply()
            }
        }
    }

    private func applyTool(_ tool: WorkbenchModelTool, to text: String, zone: TimeZone) throws {
        // Tool results are terminal and rendered locally. Do not send reminder content or tool results back to the model.
        switch tool {
        case .help(let tool):
            record(text, .init(text: tool.description, toolLabel: "工作台使用说明"))
            finishModelReply()
        case .pending(let scope):
            var reply = assistant.pendingReminders(scope, in: zone)
            reply.toolLabel = "查询本机提醒"
            record(text, reply)
            finishModelReply()
        case .draft(let arguments):
            draft = try assistant.proposeModelDraft(arguments, in: zone)
            draftCameFromModel = true
            finishModelReply(keepSubmittedInput: true)
        case .openWorkspace(let skill):
            guard skill.canOpenWorkspace, isExpanded else { throw WorkbenchModelError.workspaceUnavailable }
            try openWorkspace(skill)
            record(text, .init(text: "已请求打开「\(skill.title)」。", toolLabel: skill.title))
            finishModelReply()
        case .randomClockStatus:
            record(text, .init(text: randomClock.skillStatusText, toolLabel: WorkbenchSkill.randomClock.title))
            finishModelReply()
        case .setRandomClockEnabled(let enabled):
            stageSkillConfirmation(.setRandomClockEnabled(enabled))
        case .configureRandomClock(let interval, let start):
            stageSkillConfirmation(.configureRandomClock(interval, start: start))
        }
    }

    private func stageSkillConfirmation(_ action: WorkbenchSkillConfirmation.Action) {
        skillConfirmation = .init(action: action)
        finishModelReply(keepSubmittedInput: true)
    }

    func confirmSkill(_ id: UUID, enabled: Bool) {
        guard isExpanded, enabled, let confirmation = skillConfirmation, confirmation.id == id else { return }
        switch confirmation.action {
        case .setRandomClockEnabled(let enabled):
            randomClock.setRandomClockEnabled(enabled)
        case .configureRandomClock(let interval, let start):
            randomClock.setInterval(interval)
            if start { randomClock.setRandomClockEnabled(true) }
        }
        resolveSkillConfirmation("已执行：\(confirmation.action.summary)。\n\(randomClock.skillStatusText)")
    }

    func cancelSkill(_ id: UUID) {
        guard isExpanded, skillConfirmation?.id == id else { return }
        resolveSkillConfirmation("已取消，未更改随机闹钟。")
    }

    func modelConfigurationChanged() {
        stopModelReply()
        invalidateSkillConfirmation()
        if draftCameFromModel, assistant.receipt == nil, !assistant.needsVerification { assistant.edit() }
    }

    private func invalidateSkillConfirmation() {
        guard skillConfirmation != nil else { return }
        resolveSkillConfirmation("待确认操作已失效，未更改随机闹钟。")
    }

    private func resolveSkillConfirmation(_ message: String) {
        if let submittedInput {
            record(submittedInput, .init(text: message, toolLabel: WorkbenchSkill.randomClock.title))
        }
        skillConfirmation = nil
        submittedInput = nil
        turnID = UUID()
    }

    func stopModelReply() {
        guard isWaitingForModel, let submittedInput else { return }
        modelTask?.cancel()
        record(submittedInput, .init(text: "已停止等待模型回复。请求如果已发出，无法撤回。"))
        finishModelReply()
    }

    private func finishModelReply(keepSubmittedInput: Bool = false) {
        modelRequestID = nil
        modelTask = nil
        if !keepSubmittedInput { submittedInput = nil }
        isWaitingForModel = false
        turnID = UUID()
    }

    private func recordModelError(_ error: Error, for text: String) {
        let reason = (error as? WorkbenchModelError)?.localizedDescription ?? "无法获取模型回复。"
        record(text, .init(text: "\(reason) 未执行任何本机操作。"))
    }

    func startManualDraft() {
        guard canSendMessage else { return }
        archiveCurrentTurn()
        resetCurrentTurn()
        draft = assistant.makeManualDraft()
        turnID = UUID()
    }

    func updateDraft<Value>(_ field: WritableKeyPath<ReminderDraft, Value>, to value: Value) {
        guard isExpanded, let draft, assistant.preview == nil, !assistant.needsVerification else { return }
        var updated = draft
        updated[keyPath: field] = value
        self.draft = updated
        if updated.dueAt != draft.dueAt || updated.timeZone != draft.timeZone { explicitOccurrence = nil }
        assistant.edit()
    }

    func chooseOccurrence(_ date: Date) {
        guard isExpanded, let draft, assistant.preview == nil, !assistant.needsVerification,
              draft.repeatedTimeOccurrences.contains(date) else { return }
        self.draft?.dueAt = date
        explicitOccurrence = date
        assistant.edit()
    }

    func review() {
        guard canReview, let draft else { return }
        assistant.review(draft)
    }

    func discardDraft() {
        guard isExpanded, draft != nil, assistant.preview == nil, !assistant.needsVerification else { return }
        record(submittedInput ?? "手动填写提醒", .init(text: "已放弃草稿，未创建提醒。"))
        resetCurrentTurn()
        turnID = UUID()
    }

    func editPreview() {
        guard isExpanded, assistant.receipt == nil, !assistant.needsVerification else { return }
        assistant.edit()
    }

    func confirm(_ id: UUID, enabled: Bool) {
        guard isExpanded, enabled else { return }
        assistant.confirm(id)
    }

    func verify() {
        guard isExpanded else { return }
        assistant.verify()
    }

    func startNextTurn() {
        guard isExpanded, assistant.receipt != nil else { return }
        archiveCurrentTurn()
        resetCurrentTurn()
        turnID = UUID()
    }

    private func resetCurrentTurn() {
        submittedInput = nil
        draft = nil
        draftCameFromModel = false
        explicitOccurrence = nil
        assistant.edit()
    }

    private func record(_ input: String, _ reply: WorkbenchConversationReply) {
        history.append(Turn(input: input, response: reply))
        trimHistory()
    }

    private func archiveCurrentTurn() {
        if let preview = assistant.preview, let receipt = assistant.receipt {
            let draft = preview.draft
            record(submittedInput ?? "手动填写提醒", .init(text: "已保存提醒：\(draft.title)", reminders: [
                .init(id: receipt.reminderID, title: draft.title, dueAt: draft.dueAt, timeZone: draft.timeZone)
            ]))
        } else if let submittedInput, let message = assistant.message {
            record(submittedInput, .init(text: message))
        }
    }

    private func trimHistory() {
        if history.count > 12 { history.removeFirst(history.count - 12) }
    }
}
