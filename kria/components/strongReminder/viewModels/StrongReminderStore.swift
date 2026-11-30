import Combine
import Foundation

@MainActor
final class StrongReminderStore: ObservableObject {
    static let shared = StrongReminderStore()
    @Published private(set) var items: [StrongReminderItem] = []
    @Published private(set) var activeIDs: Set<UUID> = []
    @Published private(set) var persistenceError: String?
    private let defaults: UserDefaults
    private let storageKey: String
    private var canSave = true
    private var clockTask: Task<Void, Never>?
    private var schedulingActivity: NSObjectProtocol?
    private let alertCoordinator: any StrongReminderAlertPresenting

    init(defaults: UserDefaults = .standard, storageKey: String = "Kria.StrongReminder.items.v1",
         alertCoordinator: (any StrongReminderAlertPresenting)? = nil) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.alertCoordinator = alertCoordinator ?? StrongReminderAlertCoordinator()
        if let data = defaults.data(forKey: storageKey) {
            do {
                items = try JSONDecoder().decode([StrongReminderItem].self, from: data)
            } catch {
                canSave = false
                persistenceError = "提醒数据无法读取，已保留原数据。请先备份本地数据再处理。"
            }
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
        items.append(item)
        save()
        return item.id
    }

    func update(_ item: StrongReminderItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let previous = items[index]
        var item = item
        if previous.date != item.date || previous.repetition != item.repetition || previous.hasTime != item.hasTime {
            item.recurrenceAnchor = nil
        }
        items[index] = item
        // An already presented alarm remains acknowledged only by an explicit action.
        // Editing its title/schedule or changing the system clock must not dismiss it.
        if item.isCompleted { activeIDs.remove(item.id) }
        save()
        if isRunning { checkDueItems() }
        else { reconcileAlert() }
    }

    func delete(id: UUID) {
        items.removeAll { $0.id == id }
        activeIDs.remove(id)
        save()
        reconcileAlert()
    }

    func setCompleted(id: UUID, completed: Bool, now: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].isCompleted != completed else { return }
        var item = items[index]
        let successor = item.nextOccurrenceID.flatMap { self.item(id: $0) }
        if completed {
            if successor == nil, let next = item.nextOccurrence(after: now) {
                items.append(next)
                item.nextOccurrenceID = next.id
            }
        } else if let successor, let completedAt = item.completedAt,
                  var expected = item.nextOccurrence(after: completedAt) {
            expected.id = successor.id
            // Roll back an untouched generated occurrence; retain edited/completed future work.
            if successor == expected {
                items.removeAll { $0.id == successor.id }
                activeIDs.remove(successor.id)
                item.nextOccurrenceID = nil
            }
        }
        item.isCompleted = completed
        item.completedAt = completed ? now : nil
        item.snoozedUntil = nil
        guard let currentIndex = items.firstIndex(where: { $0.id == id }) else { return }
        items[currentIndex] = item
        activeIDs.remove(id)
        save()
        reconcileAlert()
    }

    func snooze(ids: Set<UUID>, minutes: Int = 5, now: Date = Date()) {
        for index in items.indices where ids.contains(items[index].id) && !items[index].isCompleted {
            items[index].snoozedUntil = now.addingTimeInterval(TimeInterval(max(1, minutes)) * 60)
        }
        activeIDs.subtract(ids)
        save()
        reconcileAlert()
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
        // Catch up persisted overdue reminders without waiting for the editor to appear.
        updateSchedulingActivity()
        checkDueItems()
    }

    func stop() {
        clockTask?.cancel()
        clockTask = nil
        updateSchedulingActivity()
        activeIDs.removeAll()
        reconcileAlert()
    }

    func checkDueItems(at now: Date = Date()) {
        let due = Set(dueItems(at: now).map(\.id))
        let newIDs = due.subtracting(activeIDs)
        activeIDs.formUnion(due)
        if !newIDs.isEmpty { alertCoordinator.present(store: self) }
        reconcileAlert()
    }

    private func reconcileAlert() {
        alertCoordinator.refresh(store: self)
    }

    private func updateSchedulingActivity() {
        let needsActivity = isRunning && items.contains {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.dueDate() != nil
        }
        if needsActivity && schedulingActivity == nil {
            // Prevent App Nap delaying background alarms, but still allow normal system sleep.
            schedulingActivity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "强力提醒正在等待到期时间"
            )
        } else if !needsActivity, let schedulingActivity {
            ProcessInfo.processInfo.endActivity(schedulingActivity)
            self.schedulingActivity = nil
        }
    }

    private func save() {
        updateSchedulingActivity()
        guard canSave else { return }
        do {
            defaults.set(try JSONEncoder().encode(items), forKey: storageKey)
            persistenceError = nil
        } catch {
            persistenceError = "提醒保存失败：\(error.localizedDescription)"
        }
    }
}
