import AppKit
import Combine
import Foundation

@MainActor
final class StrongReminderStore: ObservableObject {
    private static let legacyKey = "Kria.StrongReminder.items.v1"
    private static let migrationKey = "Kria.StrongReminder.sqliteActivated.v1"
    static let shared: StrongReminderStore = {
        // Library hosts and XCTest must not open the user's Workbench database.
        guard Bundle.main.bundleIdentifier == "childe.kria.workbench" else {
            return StrongReminderStore(defaults: .standard, storageKey: "Kria.StrongReminder.preview.items")
        }
        let defaults = UserDefaults.standard
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            let url = support.appendingPathComponent("childe.kria.workbench/StrongReminder/reminders.sqlite3")
            let directory = url.deletingLastPathComponent()
            let lease = try ReminderDatabaseLease(directory: directory)
            let marker = directory.appendingPathComponent("migration-v1.complete")
            let migrated = defaults.bool(forKey: migrationKey) || FileManager.default.fileExists(atPath: marker.path)
            let repository = try SQLiteReminderRepository(url: url, requireExisting: migrated, lease: lease) {
                // Old builds do not participate in the lease. Refuse first import if one is running.
                guard NSRunningApplication.runningApplications(withBundleIdentifier: "childe.kria.workbench")
                    .allSatisfy({ $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }) else {
                    throw StrongReminderStorageError.concurrentChange
                }
                return try DefaultsReminderRepository(defaults: defaults, key: legacyKey).load()
            }
            let store = StrongReminderStore(repository: repository)
            if store.persistenceError == nil {
                // Record independently of database and preferences before exposing writes or scheduling.
                if !FileManager.default.fileExists(atPath: marker.path) {
                    try Data("1\n".utf8).write(to: marker, options: .atomic)
                }
                defaults.set(true, forKey: migrationKey)
            }
            return store
        } catch {
            return StrongReminderStore(repository: nil)
        }
    }()

    @Published private(set) var items: [StrongReminderItem] = []
    @Published private(set) var activeIDs: Set<UUID> = []
    @Published private(set) var persistenceError: String?
    private let repository: (any StrongReminderRepository)?
    private var loaded = false
    private var clockTask: Task<Void, Never>?
    private var schedulingActivity: NSObjectProtocol?
    private var wakeObserver: AnyCancellable?
    private var clockObserver: AnyCancellable?
    private let alertCoordinator: any StrongReminderAlertPresenting

    convenience init(defaults: UserDefaults, storageKey: String, alertCoordinator: (any StrongReminderAlertPresenting)? = nil) {
        self.init(repository: DefaultsReminderRepository(defaults: defaults, key: storageKey), alertCoordinator: alertCoordinator)
    }

    init(repository: (any StrongReminderRepository)?, alertCoordinator: (any StrongReminderAlertPresenting)? = nil) {
        self.repository = repository
        self.alertCoordinator = alertCoordinator ?? StrongReminderAlertCoordinator()
        do {
            guard let repository else { throw StrongReminderStorageError.unavailable }
            items = try repository.load()
            loaded = true
        } catch {
            persistenceError = "无法打开本机提醒库，原数据未被覆盖。请检查可用空间，并关闭其他版本的工作台后重启。"
        }
    }

    deinit {
        clockTask?.cancel()
        if let schedulingActivity { ProcessInfo.processInfo.endActivity(schedulingActivity) }
    }

    var isRunning: Bool { clockTask != nil }
    var pendingCount: Int { items.filter { !$0.isCompleted }.count }
    var activeItems: [StrongReminderItem] { items.filter { activeIDs.contains($0.id) && !$0.isCompleted } }

    func item(id: UUID) -> StrongReminderItem? { items.first { $0.id == id } }

    @discardableResult
    func add() -> UUID {
        let item = StrongReminderItem()
        commit(items + [item])
        return item.id
    }

    func update(_ item: StrongReminderItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let previous = items[index]
        var item = item
        if previous.date != item.date || previous.repetition != item.repetition ||
            previous.hasTime != item.hasTime || previous.hasDate != item.hasDate {
            item.recurrenceAnchor = nil
            item.originalTimeZoneID = nil
        }
        guard previous != item else { return }
        var nextItems = items
        nextItems[index] = item
        guard commit(nextItems) else { return }
        // Editing a displayed alarm must not acknowledge it.
        if item.isCompleted { activeIDs.remove(item.id) }
        if isRunning { checkDueItems() } else { reconcileAlert() }
    }

    func delete(id: UUID) {
        let nextItems = items.filter { $0.id != id }
        guard nextItems.count != items.count, commit(nextItems) else { return }
        activeIDs.remove(id)
        reconcileAlert()
    }

    func setCompleted(id: UUID, completed: Bool, now: Date = Date()) {
        guard var item = item(id: id), item.isCompleted != completed else { return }
        var nextItems = items
        var acknowledged = Set([id])
        let successor = item.nextOccurrenceID.flatMap { self.item(id: $0) }
        if completed {
            if successor == nil, let next = item.nextOccurrence(after: now) {
                nextItems.append(next)
                item.nextOccurrenceID = next.id
            }
        } else if let successor, let completedAt = item.completedAt,
                  var expected = item.nextOccurrence(after: completedAt) {
            expected.id = successor.id
            if successor == expected {
                nextItems.removeAll { $0.id == successor.id }
                acknowledged.insert(successor.id)
                item.nextOccurrenceID = nil
            }
        }
        item.isCompleted = completed
        item.completedAt = completed ? now : nil
        item.snoozedUntil = nil
        guard let index = nextItems.firstIndex(where: { $0.id == id }) else { return }
        nextItems[index] = item
        guard commit(nextItems) else { return }
        activeIDs.subtract(acknowledged)
        reconcileAlert()
    }

    @discardableResult
    func snooze(ids: Set<UUID>, minutes: Int = 5, now: Date = Date()) -> Bool {
        var nextItems = items
        for index in nextItems.indices where ids.contains(nextItems[index].id) && !nextItems[index].isCompleted {
            nextItems[index].snoozedUntil = now.addingTimeInterval(TimeInterval(max(1, minutes)) * 60)
        }
        guard nextItems == items || commit(nextItems) else { return false }
        activeIDs.subtract(ids)
        reconcileAlert()
        return true
    }

    func creationReceipt(for operationID: UUID) throws -> ReminderCreationReceipt? {
        guard loaded, let repository else { throw StrongReminderStorageError.unavailable }
        return try repository.receipt(for: operationID)
    }

    func verifyCreation(operationID: UUID) throws -> ReminderCreationReceipt? {
        guard let receipt = try creationReceipt(for: operationID), let repository else { return nil }
        if let current = try? repository.load() {
            if current != items { publish(current) }
            if isRunning { checkDueItems() }
        }
        return receipt
    }

    func recentCreationReceipts() throws -> [ReminderCreationReceipt] {
        guard loaded, let repository else { throw StrongReminderStorageError.unavailable }
        return try repository.recentReceipts()
    }

    func create(_ item: StrongReminderItem, receipt: ReminderCreationReceipt) throws -> ReminderCreationReceipt {
        guard loaded, let repository else { throw StrongReminderStorageError.unavailable }
        let result: (receipt: ReminderCreationReceipt, inserted: Bool)
        do {
            result = try repository.create(item, receipt: receipt)
        } catch StrongReminderStorageError.concurrentChange {
            if let current = try? repository.load() { publish(current) }
            throw StrongReminderStorageError.concurrentChange
        }
        if result.inserted { publish(items + [item]) }
        if isRunning { checkDueItems() }
        return result.receipt
    }

    func dueItems(at now: Date) -> [StrongReminderItem] { items.filter { $0.isDue(at: now) } }

    func start() {
        guard clockTask == nil else { return }
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { break }
                guard let self else { break }
                self.checkDueItems()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    self.checkDueItems()
                }
            }
        clockObserver = NotificationCenter.default.publisher(for: .NSSystemClockDidChange)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    self.checkDueItems()
                }
            }
        updateSchedulingActivity()
        checkDueItems()
    }

    func stop() {
        clockTask?.cancel()
        clockTask = nil
        wakeObserver = nil
        clockObserver = nil
        updateSchedulingActivity()
        activeIDs.removeAll()
        reconcileAlert()
    }

    func checkDueItems(at now: Date = Date()) {
        guard loaded else { return }
        let due = Set(dueItems(at: now).map(\.id))
        let newIDs = due.subtracting(activeIDs)
        activeIDs.formUnion(due)
        if !newIDs.isEmpty { alertCoordinator.present(store: self) }
        reconcileAlert()
    }

    private func reconcileAlert() { alertCoordinator.refresh(store: self) }

    private func updateSchedulingActivity() {
        let needsActivity = isRunning && items.contains {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.dueDate() != nil
        }
        if needsActivity && schedulingActivity == nil {
            schedulingActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "强力提醒正在等待到期时间")
        } else if !needsActivity, let schedulingActivity {
            ProcessInfo.processInfo.endActivity(schedulingActivity)
            self.schedulingActivity = nil
        }
    }

    @discardableResult
    private func commit(_ nextItems: [StrongReminderItem]) -> Bool {
        guard loaded, let repository else { return false }
        do {
            try repository.replace(nextItems)
            publish(nextItems)
            return true
        } catch StrongReminderStorageError.concurrentChange {
            if let current = try? repository.load() { publish(current) }
            persistenceError = "另一工作台已修改提醒。请关闭其他窗口中的工作台副本后重启。"
        } catch {
            persistenceError = "提醒未能保存，请检查可用空间后重试。现有提醒仍保留。"
        }
        return false
    }

    private func publish(_ nextItems: [StrongReminderItem]) {
        items = nextItems
        persistenceError = nil
        updateSchedulingActivity()
    }
}
