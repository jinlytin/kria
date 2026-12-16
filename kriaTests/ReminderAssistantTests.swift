import Foundation
import Combine
import Darwin
import SQLite3
import XCTest
@testable import kria

final class ReminderAssistantTests: XCTestCase {
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testChineseInputWithExplicitClockAndOptionalRingtone() throws {
        let parser = LocalReminderCandidateProvider()
        let context = ReminderPlanningContext(now: date("2026-12-03T02:02:00Z"), timeZone: shanghai)
        for (input, utc, ringing) in [
            ("明天上午九点强提醒我交材料", "2026-12-04T01:00:00Z", true),
            ("明早九点半提醒我交材料。", "2026-12-04T01:30:00Z", false),
            ("后天 21:05，强力提醒我交材料", "2026-12-05T13:05:00Z", true),
            ("今晚十一点二十分提醒我交材料", "2026-12-03T15:20:00Z", false),
            ("今晚21:10提醒我交材料", "2026-12-03T13:10:00Z", false),
            ("2026-12-04 凌晨十二点提醒我交材料", "2026-12-03T16:00:00Z", false),
        ] {
            guard case .draft(let draft) = parser.propose(input, context: context) else { return XCTFail(input) }
            XCTAssertEqual(draft.title, "交材料", input)
            XCTAssertEqual(draft.dueAt, date(utc), input)
            XCTAssertEqual(draft.strongAlert, ringing, input)
        }
    }

    func testAmbiguityNeverProducesAWriteableCandidate() {
        let parser = LocalReminderCandidateProvider()
        let context = ReminderPlanningContext(now: date("2026-12-03T02:02:00Z"), timeZone: shanghai)
        for input in ["有空提醒我交材料", "明天九点提醒我交材料", "每天上午九点提醒我交材料",
                      "今天上午九点提醒我交材料", "明天 24:00 提醒我交材料", "明天 12:60 提醒我交材料",
                      "2027-02-30 10:00 提醒我交材料", "明天 09:00 提醒我交材料，再提醒我浇花", "明天上午九点提醒我。",
                      "今晚十二点提醒我交材料", "明晚上午九点提醒我交材料", "今晚09:00提醒我交材料"] {
            if case .draft = parser.propose(input, context: context) { XCTFail(input) }
        }
    }

    func testTimeZoneOverridesAndDSTTransitions() {
        let parser = LocalReminderCandidateProvider()
        let la = TimeZone(identifier: "America/Los_Angeles")!
        let context = ReminderPlanningContext(now: date("2027-01-02T23:22:00Z"), timeZone: la)
        guard case .draft(let draft) = parser.propose("北京时间明天上午九点提醒我交材料", context: context) else {
            return XCTFail("应按北京时间解释明天")
        }
        XCTAssertEqual(draft.dueAt, date("2027-01-04T01:00:00Z"))
        XCTAssertEqual(draft.timeZone, shanghai)
        for (input, hint) in [("2027-03-14 02:30 提醒我交材料", "不存在"), ("2027-11-07 01:30 提醒我交材料", "两次")] {
            guard case .clarify(let text) = parser.propose(input, context: context) else { return XCTFail(input) }
            XCTAssertTrue(text.contains(hint), text)
        }
    }

    @MainActor
    func testConfirmBindsCurrentPreviewAndPersistsOnceAcrossReopen() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: store, clock: { now })
        var draft = try XCTUnwrap(assistant.propose("明天上午九点提醒我交材料", zone: shanghai))
        XCTAssertTrue(store.items.isEmpty)
        assistant.review(draft)
        let first = try XCTUnwrap(assistant.preview)
        draft.strongAlert = true
        draft.dueAt = draft.dueAt.addingTimeInterval(60)
        assistant.review(draft)
        let next = try XCTUnwrap(assistant.preview)
        assistant.confirm(first.id)
        XCTAssertTrue(store.items.isEmpty)
        assistant.confirm(next.id)
        let receipt = try XCTUnwrap(assistant.receipt)
        assistant.confirm(next.id)
        XCTAssertEqual(store.items.count, 1)
        let restored = StrongReminderStore(repository: try SQLiteReminderRepository(url: location, requireExisting: true))
        let saved = try XCTUnwrap(restored.item(id: receipt.reminderID))
        XCTAssertEqual(saved.date, draft.dueAt)
        XCTAssertEqual(saved.title, draft.title)
        XCTAssertEqual(saved.originalTimeZoneID, shanghai.identifier)
        XCTAssertEqual(saved.repetition, .never)
        XCTAssertTrue(saved.strongAlert)
        XCTAssertEqual(try restored.creationReceipt(for: next.id), receipt)
        XCTAssertEqual(try restored.recentCreationReceipts().count, 1)
        restored.delete(id: receipt.reminderID)
        XCTAssertEqual(try restored.create(saved, receipt: receipt), receipt)
        XCTAssertTrue(restored.items.isEmpty, "回执查询不得复活用户已删除的提醒")
    }

    @MainActor
    func testExpiredPreviewDoesNotWrite() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        var now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: store, clock: { now })
        assistant.review(try XCTUnwrap(assistant.propose("明天上午九点提醒我交材料", zone: shanghai)))
        let id = try XCTUnwrap(assistant.preview?.id)
        now.addTimeInterval(301)
        assistant.confirm(id)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(assistant.preview)
        XCTAssertNil(try store.creationReceipt(for: id))
    }

    @MainActor
    func testLegacyImportIsAtomicAndNeverReapplied() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        var first = StrongReminderItem()
        first.title = "原有提醒"
        first.repetition = .weekly
        first.isCompleted = true
        first.completedAt = date("2026-12-03T02:00:00Z")
        var second = StrongReminderItem()
        second.snoozedUntil = date("2026-12-04T04:00:00Z")
        first.nextOccurrenceID = second.id
        XCTAssertThrowsError(try SQLiteReminderRepository(url: location) { [first, first] })
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location) { [first, second] })
        XCTAssertEqual(store.items, [first, second])
        store.delete(id: first.id)
        let reopened = try SQLiteReminderRepository(url: location) { XCTFail("不得重新导入旧库"); return [first] }
        XCTAssertEqual(try reopened.load(), [second])
    }

    @MainActor
    func testTransactionRollsBackReminderWhenReceiptCannotBeWritten() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(location.path, &db, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TRIGGER reject_receipt BEFORE INSERT ON reminder_receipts BEGIN SELECT RAISE(ABORT, 'test'); END", nil, nil, nil), SQLITE_OK)
        let now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: store, clock: { now })
        assistant.review(try XCTUnwrap(assistant.propose("明天上午九点提醒我交材料", zone: shanghai)))
        let id = try XCTUnwrap(assistant.preview?.id)
        assistant.confirm(id)
        XCTAssertNil(assistant.receipt)
        XCTAssertFalse(assistant.needsVerification)
        XCTAssertTrue(store.items.isEmpty)
        let reopened = try SQLiteReminderRepository(url: location, requireExisting: true)
        XCTAssertTrue(try reopened.load().isEmpty)
        XCTAssertNil(try reopened.receipt(for: id))
    }

    @MainActor
    func testStaleDatabaseSnapshotCannotOverwriteDifferentWriter() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try SQLiteReminderRepository(url: location)
        let otherRepository = try SQLiteReminderRepository(url: location)
        XCTAssertTrue(try repository.load().isEmpty)
        XCTAssertTrue(try otherRepository.load().isEmpty)
        let first = StrongReminderItem()
        try repository.replace([first])
        XCTAssertThrowsError(try otherRepository.replace([StrongReminderItem()]))
        XCTAssertEqual(try otherRepository.load(), [first])
    }

    @MainActor
    func testDatabaseLeaseBlocksSecondSchedulerAndMissingMigratedDatabaseCannotReimport() throws {
        let location = try databaseLocation()
        let directory = location.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        var lease: ReminderDatabaseLease? = try ReminderDatabaseLease(directory: directory)
        XCTAssertNotNil(lease)
        XCTAssertThrowsError(try ReminderDatabaseLease(directory: directory))
        lease = nil
        let reopened = try ReminderDatabaseLease(directory: directory)
        XCTAssertThrowsError(try SQLiteReminderRepository(url: location, requireExisting: true, lease: reopened) {
            XCTFail("已迁移时缺库不得执行导入")
            return [StrongReminderItem()]
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.path))
    }

    @MainActor
    func testUnavailableStoreDoesNotEnterUncertainState() throws {
        let store = StrongReminderStore(repository: nil)
        let now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: store, clock: { now })
        assistant.review(try XCTUnwrap(assistant.propose("明天上午九点提醒我交材料", zone: shanghai)))
        assistant.confirm(try XCTUnwrap(assistant.preview?.id))
        XCTAssertFalse(assistant.needsVerification)
        XCTAssertNil(assistant.preview)
        XCTAssertNil(assistant.receipt)
        XCTAssertEqual(assistant.message, store.persistenceError)
    }

    @MainActor
    func testLostCommitResponseBlocksNewPreviewUntilOriginalReceiptCanBeRead() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try InterruptedReceiptRepository(SQLiteReminderRepository(url: location))
        let store = StrongReminderStore(repository: repository)
        let now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: store, clock: { now })
        let draft = try XCTUnwrap(assistant.propose("明天上午九点提醒我交材料", zone: shanghai))
        assistant.review(draft)
        let id = try XCTUnwrap(assistant.preview?.id)
        assistant.confirm(id)
        XCTAssertTrue(assistant.needsVerification)
        XCTAssertNil(assistant.receipt)
        assistant.review(draft)
        assistant.confirm(id)
        XCTAssertEqual(assistant.preview?.id, id)
        XCTAssertEqual(repository.writeCount, 1)
        repository.receiptsReachable = true
        assistant.verify()
        XCTAssertFalse(assistant.needsVerification)
        XCTAssertEqual(assistant.receipt?.operationID, id)
        XCTAssertEqual(store.items.count, 1)
    }

    @MainActor
    func testChatCollapseRestoresComposerDraftAndApprovalWithoutCreatingReminder() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let now = date("2026-12-03T02:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))

        XCTAssertEqual(session.activity, .idle)
        session.expand()
        session.input = " 明天上午九点提醒我交材料 "
        session.collapse()
        XCTAssertFalse(session.isExpanded)
        XCTAssertEqual(session.activity, .conversation)
        session.send(zone: shanghai)
        XCTAssertNil(session.submittedInput, "收起后不能发送消息")
        session.expand()
        XCTAssertEqual(session.input, " 明天上午九点提醒我交材料 ")
        session.send(zone: shanghai)
        XCTAssertEqual(session.submittedInput, "明天上午九点提醒我交材料")
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertEqual(session.activity, .draft)
        session.updateDraft(\.title, to: "提交申请材料")
        session.collapse()
        XCTAssertEqual(session.activity, .draft)
        session.expand()
        XCTAssertEqual(session.draft?.title, "提交申请材料")
        session.review()
        let approval = try XCTUnwrap(session.assistant.preview)
        session.collapse()
        session.confirm(approval.id, enabled: true)
        XCTAssertEqual(session.activity, .awaitingConfirmation)
        XCTAssertTrue(store.items.isEmpty)

        session.expand()
        XCTAssertEqual(session.assistant.preview, approval)
        session.confirm(approval.id, enabled: false)
        XCTAssertTrue(store.items.isEmpty)
        session.confirm(approval.id, enabled: true)
        XCTAssertEqual(store.items.map(\.title), ["提交申请材料"])
        session.collapse()
        XCTAssertEqual(session.activity, .saved)
        session.expand()
        XCTAssertEqual(session.assistant.receipt?.operationID, approval.id)
        session.startNextTurn()
        XCTAssertTrue(session.canSendMessage)
        XCTAssertEqual(session.history.last?.response.text, "已保存提醒：提交申请材料")
    }

    @MainActor
    func testChatClarificationAndDiscardDoNotCreateOrCarryForwardDraft() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let now = date("2026-12-03T02:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))
        session.expand()
        session.input = "有空提醒我交材料"
        session.send(zone: shanghai)
        let clarification = try XCTUnwrap(session.assistant.message)
        XCTAssertEqual(session.activity, .conversation)
        XCTAssertTrue(session.canSendMessage)
        session.collapse()
        session.expand()
        XCTAssertEqual(session.assistant.message, clarification)
        session.input = "明天上午九点提醒我交材料"
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.text, clarification)
        XCTAssertFalse(session.canSendMessage)
        session.discardDraft()
        XCTAssertNil(session.draft)
        XCTAssertTrue(session.canSendMessage)
        XCTAssertEqual(session.history.last?.response.text, "已放弃草稿，未创建提醒。")
        session.startManualDraft()
        XCTAssertEqual(session.draft?.title, "")
        XCTAssertTrue(store.items.isEmpty)
    }

    @MainActor
    func testChatDisableInvalidatesUncommittedApprovalButKeepsUnknownWriteVerifiable() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try InterruptedReceiptRepository(SQLiteReminderRepository(url: location))
        let store = StrongReminderStore(repository: repository)
        let now = date("2026-12-03T02:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))

        session.expand()
        session.input = "明天上午九点提醒我交材料"
        session.send(zone: shanghai)
        session.review()
        let stale = try XCTUnwrap(session.assistant.preview?.id)
        session.disable()
        XCTAssertEqual(session.activity, .draft)
        XCTAssertFalse(session.isExpanded)
        session.expand()
        session.confirm(stale, enabled: true)
        XCTAssertEqual(repository.writeCount, 0)
        XCTAssertEqual(session.draft?.title, "交材料")
        session.review()
        let pending = try XCTUnwrap(session.assistant.preview?.id)
        session.confirm(pending, enabled: true)
        XCTAssertEqual(session.activity, .verifying)
        session.disable()
        session.expand()
        XCTAssertEqual(session.activity, .verifying)
        XCTAssertEqual(session.submittedInput, "明天上午九点提醒我交材料")
        XCTAssertFalse(session.canSendMessage)
        XCTAssertEqual(repository.writeCount, 1)
        repository.receiptsReachable = true
        session.verify()
        XCTAssertEqual(session.activity, .saved)
        XCTAssertEqual(session.assistant.receipt?.operationID, pending)
        XCTAssertEqual(store.items.count, 1)
    }

    @MainActor
    func testChatResumesExpiredApprovalWithoutAllowingItToWrite() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        var now = date("2026-12-03T02:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))
        session.expand()
        session.input = "明天上午九点提醒我交材料"
        session.send(zone: shanghai)
        session.review()
        let expired = try XCTUnwrap(session.assistant.preview?.id)
        session.collapse()
        now += 301
        session.expand()
        session.confirm(expired, enabled: true)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(session.activity, .draft)
        XCTAssertTrue(try XCTUnwrap(session.assistant.message).contains("过期"))
        session.review()
        XCTAssertNotEqual(session.assistant.preview?.id, expired)
    }

    @MainActor
    func testSessionRequiresExplicitRepeatedTimeSelectionAndKeepsItWhenCollapsed() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = date("2027-11-06T12:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: StrongReminderStore(repository: nil),
                                                                          clock: { now }))
        session.expand()
        session.startManualDraft()
        session.updateDraft(\.title, to: "交材料")
        session.updateDraft(\.timeZone, to: zone)
        session.updateDraft(\.dueAt, to: date("2027-11-07T08:30:00Z"))
        let occurrences = try XCTUnwrap(session.draft?.repeatedTimeOccurrences)
        XCTAssertEqual(occurrences, [date("2027-11-07T08:30:00Z"), date("2027-11-07T09:30:00Z")])
        session.review()
        XCTAssertNil(session.assistant.preview)
        session.chooseOccurrence(try XCTUnwrap(occurrences.last))
        session.collapse()
        session.expand()
        session.review()
        XCTAssertEqual(session.assistant.preview?.draft.dueAt, occurrences.last)
    }

    @MainActor
    func testConversationGuideAndUnsupportedRequestsDoNotWrite() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store))
        session.expand()

        session.input = "  工作台能做什么？ "
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.text, WorkbenchConversationRequest.guideReply)
        session.input = "随机闹钟怎么用？"
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.text, WorkbenchSkill.randomClock.description)
        session.input = "今天的呢？"
        session.send(zone: shanghai)
        XCTAssertNil(session.history.last?.response.reminderScope, "追问需要上轮提醒查询作为上下文")
        session.input = "帮我删除所有提醒"
        session.send(zone: shanghai)
        XCTAssertTrue(try XCTUnwrap(session.history.last?.response.text).contains("没有执行任何操作"))
        session.input = String(repeating: "长", count: 501)
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.input, "（消息超过 500 字）")
        XCTAssertNil(session.draft)
        XCTAssertNil(session.assistant.preview)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(try store.recentCreationReceipts().isEmpty)
    }

    @MainActor
    func testPendingConversationSupportsTodayFollowUpInLocalTimeZone() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try SQLiteReminderRepository(url: location)
        let now = date("2026-12-03T16:10:00Z") // December 4 in Shanghai.
        var yesterday = StrongReminderItem()
        yesterday.title = "昨天到期"
        yesterday.setReminderDateTime(date("2026-12-03T15:59:00Z"))
        var today = StrongReminderItem()
        today.title = "今天到期"
        today.setReminderDateTime(date("2026-12-03T16:20:00Z"))
        var tomorrow = StrongReminderItem()
        tomorrow.title = "明天零点"
        tomorrow.setReminderDateTime(date("2026-12-04T16:00:00Z"))
        var undated = StrongReminderItem()
        undated.title = "不定时"
        var completed = StrongReminderItem()
        completed.title = "已经完成"
        completed.isCompleted = true
        let items = [undated, today, tomorrow, completed, yesterday]
        try repository.replace(items)
        let store = StrongReminderStore(repository: repository)
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))
        session.expand()

        session.input = WorkbenchConversationRequest.pendingPrompt
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.reminders.map(\.id), [yesterday.id, today.id, tomorrow.id, undated.id])
        session.collapse()
        session.expand()
        session.input = "今天的呢？"
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.reminderScope, .today)
        XCTAssertEqual(session.history.last?.response.reminders.map(\.id), [today.id])
        XCTAssertEqual(session.history.last?.response.reminders.first?.timeZone, shanghai)
        session.input = "看全部"
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.last?.response.reminders.count, 4)
        XCTAssertEqual(try repository.load(), items)
        XCTAssertTrue(try store.recentCreationReceipts().isEmpty)
    }

    @MainActor
    func testConversationCanContinueDirectlyAfterConfirmedReminder() throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let now = date("2026-12-03T02:00:00Z")
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store, clock: { now }))
        session.expand()
        session.input = WorkbenchConversationRequest.reminderPrompt
        session.send(zone: shanghai)
        session.review()
        let id = try XCTUnwrap(session.assistant.preview?.id)
        XCTAssertTrue(store.items.isEmpty)
        session.confirm(id, enabled: true)
        XCTAssertTrue(session.canSendMessage)
        session.input = WorkbenchConversationRequest.pendingPrompt
        session.send(zone: shanghai)
        XCTAssertEqual(session.history.first?.response.text, "已保存提醒：交材料")
        XCTAssertEqual(session.history.last?.response.reminders.first?.title, "交材料")
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(try store.recentCreationReceipts().count, 1)
    }

    @MainActor
    func testUnavailableReminderQueryDoesNotPretendThereAreNoReminders() throws {
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil)))
        session.expand()
        session.input = WorkbenchConversationRequest.pendingPrompt
        session.send(zone: shanghai)
        let reply = try XCTUnwrap(session.history.last?.response)
        XCTAssertTrue(reply.text.contains("无法读取"))
        XCTAssertTrue(reply.reminders.isEmpty)
        XCTAssertNil(reply.reminderScope)
    }

    @MainActor
    func testModelConversationKeepsLocalDataAndIsolatesProviderHistory() async throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try SQLiteReminderRepository(url: location)
        var item = StrongReminderItem()
        item.title = "仅本机的提醒标题"
        try repository.replace([item])
        let store = StrongReminderStore(repository: repository)
        let recorder = ModelRequestRecorder()
        let reply: @Sendable ([WorkbenchModelMessage], Bool) async throws -> WorkbenchModelOutput = { messages, _ in
            await recorder.append(messages)
            return .text("这是文本回答。")
        }
        var connection = WorkbenchModelConnection(id: UUID(), complete: reply)
        var connectionLookups = 0
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: store), modelConnection: {
            connectionLookups += 1
            return connection
        })
        session.expand()
        session.input = WorkbenchConversationRequest.pendingPrompt
        session.send()
        XCTAssertEqual(session.history.last?.response.reminders.first?.title, item.title)
        session.input = "随机闹钟怎么用？"
        session.send()
        session.input = "明天上午九点提醒我复查"
        session.send(zone: shanghai)
        XCTAssertNotNil(session.draft)
        XCTAssertEqual(connectionLookups, 0)
        session.discardDraft()

        session.input = "帮我解释什么是极光"
        session.send()
        XCTAssertTrue(session.isWaitingForModel)
        XCTAssertFalse(session.canSendMessage)
        session.collapse()
        await waitForModelReply(session)
        session.expand()
        XCTAssertEqual(session.history.last?.response.text, "这是文本回答。")
        XCTAssertEqual(session.history.last?.response.modelContextID, connection.id)
        session.input = "再说得简单一点"
        session.send()
        await waitForModelReply(session)

        connection = .init(id: UUID(), complete: reply)
        session.input = "解释一下彩虹"
        session.send()
        await waitForModelReply(session)
        let messages = await recorder.requests
        XCTAssertEqual(messages.map { $0.dropFirst().map(\.content) }, [
            ["帮我解释什么是极光"], ["帮我解释什么是极光", "这是文本回答。", "再说得简单一点"], ["解释一下彩虹"]
        ])
        XCTAssertEqual(messages.map { $0.first?.role }, [.system, .system, .system])
        XCTAssertNil(session.draft)
        XCTAssertNil(session.assistant.preview)
        XCTAssertEqual(try repository.load(), [item])
        XCTAssertTrue(try store.recentCreationReceipts().isEmpty)
    }

    @MainActor
    func testStopIgnoringLateModelReplyAndPreservingLocalConversation() async throws {
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil)), modelConnection: {
            .init(id: UUID()) { _, _ in .text("不应出现在记录中的回复") }
        })
        session.expand()
        session.input = "解释什么是极光"
        session.send()
        session.stopModelReply()
        await Task.yield()
        XCTAssertFalse(session.isWaitingForModel)
        XCTAssertTrue(try XCTUnwrap(session.history.last?.response.text).contains("已停止"))
        XCTAssertNil(session.history.last?.response.modelContextID)
        session.input = WorkbenchConversationRequest.guidePrompt
        session.send()
        XCTAssertEqual(session.history.map(\.response.text).last, WorkbenchConversationRequest.guideReply)
        XCTAssertEqual(session.history.count, 2)
    }

    @MainActor
    func testPhraseFromWorkbenchCreatesUntitledStrongDraftWithoutCallingModel() throws {
        let now = date("2026-12-03T02:00:00Z")
        let assistant = ReminderAssistant(store: .init(repository: nil), clock: { now })
        let session = ReminderAssistantSession(assistant: assistant, modelConnection: {
            XCTFail("能本机处理的提醒不应交给模型")
            return nil
        })
        session.expand()
        session.input = "创建一个明天上午10点的强力提醒"
        session.send(zone: shanghai)
        let draft = try XCTUnwrap(session.draft)
        XCTAssertEqual(draft.dueAt, date("2026-12-04T02:00:00Z"))
        XCTAssertTrue(draft.strongAlert)
        XCTAssertTrue(draft.title.isEmpty)
        XCTAssertTrue(try XCTUnwrap(assistant.message).contains("事项名称"))
        XCTAssertFalse(session.canReview)
        session.review()
        XCTAssertNil(assistant.preview)
        session.updateDraft(\.title, to: "交材料")
        XCTAssertTrue(session.canReview)
        session.review()
        XCTAssertEqual(assistant.preview?.draft.title, "交材料")
        XCTAssertNil(assistant.receipt)
    }

    @MainActor
    func testModelToolDraftIsValidatedAndOnlyConfirmWrites() async throws {
        let now = date("2026-12-03T02:00:00Z")
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let store = StrongReminderStore(repository: try SQLiteReminderRepository(url: location))
        let assistant = ReminderAssistant(store: store, clock: { now })
        let connection = WorkbenchModelConnection(id: UUID()) { messages, tools in
            XCTAssertTrue(tools)
            XCTAssertTrue(messages.first?.content.contains("2026-12-03 10:00，时区：Asia/Shanghai") == true)
            let invalid = messages.last?.content == "无效参数测试"
            return .tool(.draft(.init(title: "出门接人", date: invalid ? "2026-02-30" : "2026-12-04",
                                      time: "10:00", strong_alert: true)))
        }
        let session = ReminderAssistantSession(assistant: assistant, modelConnection: { connection })
        session.expand()
        session.input = "无效参数测试"
        session.send(zone: shanghai)
        await waitForModelReply(session)
        XCTAssertNil(session.draft)
        XCTAssertTrue(session.history.last?.response.text.contains("无效参数") == true)
        session.input = "我明早十点得出门接人，请帮我记一下并响铃"
        session.send(zone: shanghai)
        await waitForModelReply(session)
        XCTAssertTrue(session.draftCameFromModel)
        XCTAssertEqual(session.draft?.dueAt, date("2026-12-04T02:00:00Z"))
        XCTAssertEqual(session.draft?.strongAlert, true)
        XCTAssertNil(assistant.preview)
        XCTAssertTrue(store.items.isEmpty)
        session.review()
        let preview = try XCTUnwrap(assistant.preview)
        XCTAssertTrue(store.items.isEmpty)
        session.confirm(preview.id, enabled: false)
        XCTAssertTrue(store.items.isEmpty)
        session.confirm(preview.id, enabled: true)
        session.confirm(preview.id, enabled: true)
        XCTAssertEqual(store.items.map(\.title), ["出门接人"])
        XCTAssertEqual(try store.recentCreationReceipts().count, 1)
    }

    @MainActor
    func testModelReadToolStaysLocalAndCannotRunInTextMode() async throws {
        let location = try databaseLocation()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = try SQLiteReminderRepository(url: location)
        var item = StrongReminderItem()
        item.title = "仅本机可见"
        try repository.replace([item])
        let recorder = ModelRequestRecorder()
        var connection = WorkbenchModelConnection(id: UUID()) { messages, _ in
            await recorder.append(messages)
            return .tool(.pending(.all))
        }
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: repository)), modelConnection: { connection })
        session.expand()
        session.input = "帮我盘点还没处理的事项"
        session.send()
        await waitForModelReply(session)
        XCTAssertEqual(session.history.last?.response.toolLabel, "查询本机提醒")
        XCTAssertEqual(session.history.last?.response.reminders.first?.title, item.title)
        connection.allowsTools = false
        session.input = "再盘点一次"
        session.send()
        await waitForModelReply(session)
        XCTAssertNil(session.history.last?.response.toolLabel)
        XCTAssertTrue(session.history.last?.response.reminders.isEmpty == true)
        let requests = await recorder.requests
        XCTAssertEqual(requests.map { $0.dropFirst().map(\.content) }, [["帮我盘点还没处理的事项"], ["再盘点一次"]])
        XCTAssertEqual(try repository.load(), [item])
    }

    func testModelClientAdvertisesAndDecodesOnlyAllowedTools() async throws {
        let configuration = WorkbenchModelConfiguration(model: "model-1")
        let url = try configuration.validatedBaseURL()
        let captured = URLRequestRecorder()
        let reply = #"{"choices":[{"message":{"content":null,"tool_calls":[{"id":"call-1","type":"function","function":{"name":"list_pending_reminders","arguments":"{\"scope\":\"today\"}"}}]}}]}"#
        let client = WorkbenchModelClient { request in
            await captured.append(request)
            return (Data(reply.utf8), 200)
        }
        let output = try await client.complete(baseURL: url, configuration: configuration, key: nil, messages: [], includeTools: true)
        XCTAssertEqual(output, .tool(.pending(.today)))
        let requests = await captured.requests
        let body = try XCTUnwrap(requests.first?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let tools = try XCTUnwrap(payload["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String },
                       ["workbench_tool_help", "list_pending_reminders", "draft_reminder", "open_workbench_skill",
                        "get_random_clock_status", "set_random_clock_enabled", "configure_random_clock"])
        XCTAssertThrowsError(try WorkbenchModelTool.decode(name: "delete_reminders", arguments: "{}"))
        XCTAssertThrowsError(try WorkbenchModelTool.decode(name: "list_pending_reminders", arguments: #"{"scope":"today","extra":true}"#))
        XCTAssertThrowsError(try WorkbenchModelTool.decode(name: "draft_reminder", arguments: #"{"title":"交材料","date":"2026-12-04","time":"10:00","strong_alert":"yes"}"#))
        let multiple = reply.replacingOccurrences(of: #"}]}}]}"#, with: #"},{"type":"function","function":{"name":"list_pending_reminders","arguments":"{\"scope\":\"all\"}"}}]}}]}"#)
        for (body, includeTools) in [(reply, false), (multiple, true)] {
            let rejected = WorkbenchModelClient { _ in (Data(body.utf8), 200) }
            do {
                _ = try await rejected.complete(baseURL: url, configuration: configuration, key: nil, messages: [], includeTools: includeTools)
                XCTFail("不能执行未开放或多条工具调用")
            } catch let error as WorkbenchModelError {
                XCTAssertEqual(error, .invalidToolCall)
            }
        }
    }

    func testSkillDecoderRejectsUnregisteredActionsAndInvalidIntervals() throws {
        for skill in WorkbenchSkill.allCases {
            XCTAssertEqual(try WorkbenchModelTool.decode(name: "workbench_tool_help",
                arguments: #"{"tool":"\#(skill.rawValue)"}"#), .help(skill))
            if skill.canOpenWorkspace {
                XCTAssertEqual(try WorkbenchModelTool.decode(name: "open_workbench_skill",
                    arguments: #"{"skill":"\#(skill.rawValue)"}"#), .openWorkspace(skill))
            }
        }
        XCTAssertEqual(try WorkbenchModelTool.decode(name: "get_random_clock_status", arguments: "{}"), .randomClockStatus)
        XCTAssertEqual(try WorkbenchModelTool.decode(name: "set_random_clock_enabled", arguments: #"{"enabled":false}"#),
                       .setRandomClockEnabled(false))
        let interval = try XCTUnwrap(RandomClockInterval(minimum: "5", maximum: "10"))
        XCTAssertEqual(try WorkbenchModelTool.decode(name: "configure_random_clock",
            arguments: #"{"minimum_minutes":5,"maximum_minutes":10,"start":true}"#), .configureRandomClock(interval, start: true))
        for (name, arguments) in [
            ("open_workbench_skill", #"{"skill":"random_clock"}"#),
            ("open_workbench_skill", #"{"skill":"unknown"}"#),
            ("open_workbench_skill", #"{"skill":"customs","auto_start":true}"#),
            ("set_random_clock_enabled", #"{"enabled":"true"}"#),
            ("get_random_clock_status", #"{"enabled":true}"#),
            ("configure_random_clock", #"{"minimum_minutes":0,"maximum_minutes":10,"start":true}"#),
            ("configure_random_clock", #"{"minimum_minutes":15,"maximum_minutes":10,"start":true}"#),
            ("configure_random_clock", #"{"minimum_minutes":1,"maximum_minutes":121,"start":true}"#),
            ("configure_random_clock", #"{"minimum_minutes":1.5,"maximum_minutes":10,"start":true}"#)
        ] {
            XCTAssertThrowsError(try WorkbenchModelTool.decode(name: name, arguments: arguments)) { error in
                XCTAssertEqual(error as? WorkbenchModelError, .invalidToolCall)
            }
        }
    }

    @MainActor
    func testRandomClockSkillConfirmsCancelsAndInvalidatesWithoutSharingResults() async throws {
        let clock = RandomClockViewModel()
        defer { clock.setRandomClockEnabled(false) }
        let interval = try XCTUnwrap(RandomClockInterval(minimum: "5", maximum: "10"))
        let recorder = ModelRequestRecorder()
        let connection = WorkbenchModelConnection(id: UUID()) { messages, _ in
            await recorder.append(messages)
            switch messages.last?.content {
            case "状态如何": return .tool(.randomClockStatus)
            case "关闭随机闹钟": return .tool(.setRandomClockEnabled(false))
            default: return .tool(.configureRandomClock(interval, start: true))
            }
        }
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil)),
                                              randomClock: clock, modelConnection: { connection })
        session.expand()
        session.input = "状态如何"
        session.send()
        await waitForModelReply(session)
        XCTAssertTrue(session.history.last?.response.text.contains("未开启") == true)
        session.input = "把随机闹钟设为 5 到 10 分钟，并开启"
        session.send()
        await waitForModelReply(session)
        let approval = try XCTUnwrap(session.skillConfirmation)
        XCTAssertFalse(clock.isEnabled)
        XCTAssertEqual(clock.minIntervalMinutes, 3)
        XCTAssertFalse(session.canSendMessage)
        session.confirmSkill(approval.id, enabled: false)
        session.confirmSkill(UUID(), enabled: true)
        session.collapse()
        session.confirmSkill(approval.id, enabled: true)
        XCTAssertFalse(clock.isEnabled)
        session.expand()
        session.confirmSkill(approval.id, enabled: true)
        XCTAssertTrue(clock.isEnabled)
        XCTAssertEqual(clock.minIntervalMinutes, 5)
        XCTAssertEqual(clock.maxIntervalMinutes, 10)
        XCTAssertNil(session.skillConfirmation)
        XCTAssertTrue(session.history.last?.response.text.contains("已执行") == true)
        let historyCount = session.history.count
        session.confirmSkill(approval.id, enabled: true)
        XCTAssertEqual(session.history.count, historyCount)

        session.input = "关闭随机闹钟"
        session.send()
        await waitForModelReply(session)
        let cancellation = try XCTUnwrap(session.skillConfirmation)
        session.cancelSkill(cancellation.id)
        session.confirmSkill(cancellation.id, enabled: true)
        XCTAssertTrue(clock.isEnabled)
        session.input = "关闭随机闹钟"
        session.send()
        await waitForModelReply(session)
        let stale = try XCTUnwrap(session.skillConfirmation)
        session.modelConfigurationChanged()
        session.confirmSkill(stale.id, enabled: true)
        XCTAssertNil(session.skillConfirmation)
        XCTAssertTrue(clock.isEnabled)
        session.input = "关闭随机闹钟"
        session.send()
        await waitForModelReply(session)
        session.confirmSkill(try XCTUnwrap(session.skillConfirmation).id, enabled: true)
        XCTAssertFalse(clock.isEnabled)
        let requests = await recorder.requests
        XCTAssertTrue(requests.allSatisfy { $0.map(\.role) == [.system, .user] })
    }

    @MainActor
    func testModelCanClarifyReminderBeforeDraftingAcrossTurns() async throws {
        let now = date("2026-12-03T02:00:00Z")
        let connection = WorkbenchModelConnection(id: UUID()) { messages, _ in
            if messages.last?.content == "帮我定个提醒" { return .text("什么时候提醒你做什么？") }
            XCTAssertEqual(messages.dropFirst().map(\.content), ["帮我定个提醒", "什么时候提醒你做什么？", "明天上午 10 点，提交材料"])
            return .tool(.draft(.init(title: "提交材料", date: "2026-12-04", time: "10:00", strong_alert: false)))
        }
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil), clock: { now }), modelConnection: { connection })
        session.expand()
        session.input = "帮我定个提醒"
        session.send(zone: shanghai)
        await waitForModelReply(session)
        XCTAssertEqual(session.history.last?.response.text, "什么时候提醒你做什么？")
        session.input = "明天上午 10 点，提交材料"
        session.send(zone: shanghai)
        await waitForModelReply(session)
        XCTAssertEqual(session.draft?.title, "提交材料")
        XCTAssertNil(session.assistant.preview)
    }

    @MainActor
    func testWorkspaceSkillDoesNotOpenFromPlainTextOrWhileChatIsCollapsed() async throws {
        let connection = WorkbenchModelConnection(id: UUID()) { messages, _ in
            if messages.last?.content == "批量访问有什么用途" { return .text("可以打开批量访问工作区。") }
            return .tool(.openWorkspace(.batchAccess))
        }
        var opened: [WorkbenchSkill] = []
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil)),
            openWorkspace: { opened.append($0) }, modelConnection: { connection })
        session.expand()
        session.input = "批量访问有什么用途"
        session.send()
        await waitForModelReply(session)
        XCTAssertTrue(opened.isEmpty)
        session.input = "打开批量访问"
        session.send()
        session.collapse()
        await waitForModelReply(session)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(session.history.last?.response.text.contains("未执行任何本机操作") == true)
    }

    func testModelBaseURLRequiresHTTPSExceptOnLoopback() throws {
        var configuration = WorkbenchModelConfiguration()
        for host in ["127.0.0.1", "localhost", "[::1]"] {
            configuration.baseURL = "http://\(host):11434/v1/"
            XCTAssertEqual(try configuration.validatedBaseURL().absoluteString, "http://\(host):11434/v1")
        }
        configuration.baseURL = "https://example.test/gateway/v1"
        XCTAssertThrowsError(try configuration.validatedBaseURL())
        configuration.provider = .openAICompatible
        XCTAssertEqual(try configuration.validatedBaseURL().path, "/gateway/v1")
        for url in ["http://example.test/v1", "https://user:pass@example.test/v1", "https://example.test/v1?secret=sensitive",
                    "https://example.test/v1#fragment", "file:///dev/null", "https://example.test:66666/v1"] {
            configuration.baseURL = url
            XCTAssertThrowsError(try configuration.validatedBaseURL(), url)
        }
    }

    @MainActor
    func testModelSettingsPersistWithoutKeyAndBindKeyToEndpoint() async throws {
        let suite = "KriaTests.ModelSettings.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = InMemoryModelKeychain()
        let requests = URLRequestRecorder()
        let client = WorkbenchModelClient { request in
            await requests.append(request)
            return (Data(#"{"choices":[{"message":{"content":" OK "}}]}"#.utf8), 200)
        }
        let settings = WorkbenchModelSettings(defaults: defaults, keychain: keychain, client: client)
        XCTAssertNil(try settings.conversationConnection())
        var draft = WorkbenchModelConfiguration(provider: .openAICompatible, baseURL: "https://a.example.test/proxy/v1/",
                                               model: " model-1 ", embeddingModel: " embed-1 ", temperature: 0.6)
        try await settings.testConnection(draft, keyChange: .replace("test-token"))
        XCTAssertNil(defaults.data(forKey: WorkbenchModelSettings.storageKey))
        XCTAssertTrue(keychain.keys.isEmpty, "连接测试不能保存草稿或密钥")
        draft.isEnabled = true
        try settings.save(draft, keyChange: .replace("test-token"))
        let persistedData = try XCTUnwrap(defaults.data(forKey: WorkbenchModelSettings.storageKey))
        XCTAssertFalse(String(decoding: persistedData, as: UTF8.self).contains("test-token"))
        let reopened = WorkbenchModelSettings(defaults: defaults, keychain: keychain, client: client)
        XCTAssertEqual(reopened.configuration.model, "model-1")
        XCTAssertEqual(reopened.configuration.embeddingModel, "embed-1")
        XCTAssertEqual(reopened.configuration.temperature, 0.6)
        let saved = try XCTUnwrap(reopened.conversationConnection())
        let reply = try await saved.reply([.init(role: .user, content: "一般对话")])
        XCTAssertEqual(reply, "OK")

        draft.baseURL = "https://b.example.test/v1"
        try reopened.save(draft, keyChange: .keep)
        let switched = try XCTUnwrap(reopened.conversationConnection())
        XCTAssertNotEqual(switched.id, saved.id)
        _ = try await switched.reply([.init(role: .user, content: "新的端点")])
        draft.baseURL = "https://a.example.test/proxy/v1"
        try reopened.save(draft, keyChange: .remove)
        XCTAssertTrue(keychain.keys.isEmpty)
        let captured = await requests.requests
        XCTAssertEqual(captured.map { $0.url?.absoluteString }, [
            "https://a.example.test/proxy/v1/chat/completions", "https://a.example.test/proxy/v1/chat/completions",
            "https://b.example.test/v1/chat/completions"
        ])
        XCTAssertEqual(captured.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer test-token", "Bearer test-token", nil])
        XCTAssertTrue(captured.allSatisfy { $0.httpMethod == "POST" })
        let testRequest = try XCTUnwrap(captured.first?.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: testRequest) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "model-1")
        XCTAssertEqual(body["temperature"] as? Double, 0.6)
        XCTAssertEqual(body["messages"] as? [[String: String]], [["role": "user", "content": "请只回复 OK。"]])
        XCTAssertNil(body["tools"])
        XCTAssertFalse(String(decoding: testRequest, as: UTF8.self).contains("test-token"))
    }

    func testModelClientRejectsHTTPFailureAndMissingText() async throws {
        let configuration = WorkbenchModelConfiguration(model: "model-1")
        let url = try configuration.validatedBaseURL()
        for (status, content, expected): (Int, String, WorkbenchModelError) in [
            (401, "secret server detail", .http(401)),
            (307, "not forwarded", .http(307)),
            (200, #"{"choices":[{"message":{"content":null}}]}"#, .invalidResponse)
        ] {
            let client = WorkbenchModelClient { _ in (Data(content.utf8), status) }
            do {
                _ = try await client.reply(baseURL: url, configuration: configuration, key: nil, messages: [])
                XCTFail("应拒绝不可用响应")
            } catch let error as WorkbenchModelError {
                XCTAssertEqual(error, expected)
            }
        }
    }

    @MainActor
    func testConfiguredModelRunsTextAndToolOverLoopback() async throws {
        let listener = try CustomsSocket.listen(port: 0, lan: false)
        defer { listener.cancel() }
        let suite = "KriaTests.ModelToolHTTP.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = WorkbenchModelSettings(defaults: defaults, keychain: InMemoryModelKeychain())
        let configuration = WorkbenchModelConfiguration(isEnabled: true,
            baseURL: "http://127.0.0.1:\(listener.localPort)/v1", model: "fixture-tool-model")
        let toolReply = #"{"choices":[{"message":{"content":null,"tool_calls":[{"type":"function","function":{"name":"workbench_tool_help","arguments":"{\"tool\":\"random_clock\"}"}}]}}]}"#
        let openReply = #"{"choices":[{"message":{"content":null,"tool_calls":[{"type":"function","function":{"name":"open_workbench_skill","arguments":"{\"skill\":\"batch_access\"}"}}]}}]}"#
        let server = Task.detached {
            try Self.serveModelTestRequest(listener, status: "200 OK", body: toolReply, expectTools: true)
            try Self.serveModelTestRequest(listener, status: "200 OK",
                body: #"{"choices":[{"message":{"content":"极光来自带电粒子与高层大气的相互作用。"}}]}"#, expectTools: true)
            try Self.serveModelTestRequest(listener, status: "200 OK", body: toolReply, expectTools: true)
            try Self.serveModelTestRequest(listener, status: "200 OK", body: openReply, expectTools: true)
        }
        defer { server.cancel() }
        try await settings.testToolCalling(configuration, keyChange: .keep)
        XCTAssertNil(try settings.conversationConnection(), "测试工具能力不能启用模型")
        try settings.save(configuration, keyChange: .keep)
        var opened: [WorkbenchSkill] = []
        let session = ReminderAssistantSession(assistant: ReminderAssistant(store: .init(repository: nil)),
            openWorkspace: { opened.append($0) }, modelConnection: { try settings.conversationConnection() })
        session.expand()
        session.input = "用一句话解释极光"
        session.send()
        await waitForModelReply(session)
        XCTAssertTrue(session.history.last?.response.text.contains("带电粒子") == true)
        session.input = "教我配置一个不固定间隔的闹钟"
        session.send()
        await waitForModelReply(session)
        XCTAssertEqual(session.history.last?.response.toolLabel, "工作台使用说明")
        XCTAssertEqual(session.history.last?.response.text, WorkbenchSkill.randomClock.description)
        session.input = "打开批量访问工作区"
        session.send()
        await waitForModelReply(session)
        XCTAssertEqual(opened, [.batchAccess])
        XCTAssertEqual(session.history.last?.response.toolLabel, WorkbenchSkill.batchAccess.title)
        XCTAssertNil(session.history.last?.response.modelContextID)
        _ = try await server.value
    }

    func testModelHTTPTransportOnLoopbackAndDoesNotFollowRedirects() async throws {
        let listener = try CustomsSocket.listen(port: 0, lan: false)
        let redirectTarget = try CustomsSocket.listen(port: 0, lan: false)
        defer { listener.cancel(); redirectTarget.cancel() }
        let endpoint = "http://127.0.0.1:\(listener.localPort)/v1"
        let completion = #"{"choices":[{"message":{"content":"本机测试回复"}}]}"#
        let server = Task.detached {
            let first = try Self.serveModelTestRequest(listener, status: "200 OK", body: completion)
            let second = try Self.serveModelTestRequest(listener, status: "307 Temporary Redirect", body: "",
                headers: "Location: http://127.0.0.1:\(redirectTarget.localPort)/other\r\n")
            return [first, second]
        }
        defer { server.cancel() }
        let sink = Task.detached {
            // Serve any forwarded request immediately so a regression fails instead of hanging on a timeout.
            guard (try? redirectTarget.wait(Int16(POLLIN), deadline: Date().addingTimeInterval(3))) != nil else { return false }
            _ = try Self.serveModelTestRequest(redirectTarget, status: "200 OK", body: completion)
            return true
        }
        defer { sink.cancel() }
        let active = WorkbenchModelConfiguration(baseURL: endpoint, model: "model-1")
        let baseURL = try active.validatedBaseURL()
        let client = WorkbenchModelClient()
        let messages = [WorkbenchModelMessage(role: .user, content: "连接测试")]
        let reply = try await client.reply(baseURL: baseURL, configuration: active, key: "test-token", messages: messages)
        XCTAssertEqual(reply, "本机测试回复")
        do {
            _ = try await client.reply(baseURL: baseURL, configuration: active, key: "test-token", messages: messages)
            XCTFail("不应跟随重定向")
        } catch let error as WorkbenchModelError {
            XCTAssertEqual(error, .http(307))
        }
        let routes = try await server.value
        let followed = try await sink.value
        XCTAssertEqual(routes, Array(repeating: "POST /v1/chat/completions HTTP/1.1", count: 2))
        XCTAssertFalse(followed)
    }

    @discardableResult
    private static func serveModelTestRequest(_ listener: CustomsSocket, status: String, body: String,
                                              headers: String = "", expectTools: Bool = false) throws -> String {
        try listener.wait(Int16(POLLIN), deadline: Date().addingTimeInterval(5))
        let socket = try XCTUnwrap(listener.acceptClient())
        let transport = CustomsPlainTransport(socket)
        let reader = CustomsHTTPReader(transport)
        let request = try reader.head()
        if let field = request.fields.first(where: { $0.name.localizedLowercase == "content-length" }), let size = Int(field.value) {
            let payload = try reader.exact(size)
            if expectTools {
                let requestJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
                XCTAssertNotNil(requestJSON["tools"] as? [[String: Any]])
                XCTAssertEqual(requestJSON["model"] as? String, "fixture-tool-model")
            }
        } else if expectTools {
            XCTFail("缺少模型请求体")
        }
        try transport.write(Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\(headers)\r\n\(body)".utf8))
        return request.firstLine
    }

    @MainActor
    private func waitForModelReply(_ session: ReminderAssistantSession) async {
        let completed = expectation(description: "模型请求结束")
        let subscription = session.$isWaitingForModel.filter { !$0 }.first().sink { _ in completed.fulfill() }
        await fulfillment(of: [completed], timeout: 2)
        subscription.cancel()
    }

    private func databaseLocation() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory.appendingPathComponent("reminders.sqlite3")
    }
}

private actor ModelRequestRecorder {
    private(set) var requests: [[WorkbenchModelMessage]] = []
    func append(_ messages: [WorkbenchModelMessage]) { requests.append(messages) }
}

private actor URLRequestRecorder {
    private(set) var requests: [URLRequest] = []
    func append(_ request: URLRequest) { requests.append(request) }
}

private final class InMemoryModelKeychain: WorkbenchModelKeyStoring {
    private(set) var keys: [String: String] = [:]
    func key(for account: String) throws -> String? { keys[account] }
    func setKey(_ key: String?, for account: String) throws { keys[account] = key }
}

@MainActor
private final class InterruptedReceiptRepository: StrongReminderRepository {
    private let backing: SQLiteReminderRepository
    var receiptsReachable = false
    private(set) var writeCount = 0

    init(_ backing: SQLiteReminderRepository) { self.backing = backing }
    func load() throws -> [StrongReminderItem] { try backing.load() }
    func replace(_ items: [StrongReminderItem]) throws { try backing.replace(items) }
    func recentReceipts() throws -> [ReminderCreationReceipt] { try backing.recentReceipts() }
    func receipt(for operationID: UUID) throws -> ReminderCreationReceipt? {
        guard receiptsReachable else { throw StrongReminderStorageError.databaseFailure }
        return try backing.receipt(for: operationID)
    }
    func create(_ item: StrongReminderItem, receipt: ReminderCreationReceipt) throws -> (receipt: ReminderCreationReceipt, inserted: Bool) {
        writeCount += 1
        _ = try backing.create(item, receipt: receipt)
        throw StrongReminderStorageError.databaseFailure
    }
}
