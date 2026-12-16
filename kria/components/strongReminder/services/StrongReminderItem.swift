import Foundation

nonisolated enum StrongReminderRepeat: String, Codable, CaseIterable, Identifiable {
    case never, daily, weekly, monthly, yearly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: return "不重复"
        case .daily: return "每天"
        case .weekly: return "每周"
        case .monthly: return "每月"
        case .yearly: return "每年"
        }
    }

    func nextDate(after date: Date, now: Date, calendar: Calendar = .current) -> Date? {
        let component: Calendar.Component
        switch self {
        case .never: return nil
        case .daily: component = .day
        case .weekly: component = .weekOfYear
        case .monthly: component = .month
        case .yearly: component = .year
        }
        // Calculate from the original date to avoid drifting Jan 31 -> Feb 28 -> Mar 28.
        let elapsed = calendar.dateComponents([component], from: date, to: now).value(for: component) ?? 0
        var interval = max(1, elapsed)
        while let candidate = calendar.date(byAdding: component, value: interval, to: date) {
            if candidate > now { return candidate }
            interval += 1
        }
        return nil
    }
}

nonisolated enum StrongReminderPriority: String, Codable, CaseIterable, Identifiable {
    case none, low, medium, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "无"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }
    var symbol: String {
        switch self {
        case .none: return ""
        case .low: return "!"
        case .medium: return "!!"
        case .high: return "!!!"
        }
    }
}

nonisolated struct StrongReminderItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var notes = ""
    var hasDate = false
    var hasTime = false
    var date = Date()
    var originalTimeZoneID: String?
    var repetition: StrongReminderRepeat = .never
    var recurrenceAnchor: Date?
    var nextOccurrenceID: UUID?
    var priority: StrongReminderPriority = .none
    var isFlagged = false
    var isCompleted = false
    var completedAt: Date?
    var snoozedUntil: Date?
    var strongAlert = true

    var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "新提醒事项" : title
    }

    mutating func setReminderDateTime(_ selectedDate: Date, calendar: Calendar = .current) {
        date = calendar.dateInterval(of: .minute, for: selectedDate)?.start ?? selectedDate
        hasDate = true
        hasTime = true
        snoozedUntil = nil
        recurrenceAnchor = nil
    }

    mutating func clearReminderDateTime() {
        hasDate = false
        hasTime = false
        repetition = .never
        snoozedUntil = nil
        recurrenceAnchor = nil
    }

    func dueDate(calendar: Calendar = .current) -> Date? {
        guard hasDate, !isCompleted else { return nil }
        if let snoozedUntil { return snoozedUntil }
        if hasTime { return date }
        // Match Reminders' morning alert for date-only items.
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date)
    }

    func isDue(at now: Date, calendar: Calendar = .current) -> Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let due = dueDate(calendar: calendar) else { return false }
        return due <= now
    }

    func nextOccurrence(after now: Date, calendar: Calendar = .current) -> StrongReminderItem? {
        guard hasDate else { return nil }
        let anchor = recurrenceAnchor ?? date
        let scheduledAnchor = hasTime ? anchor :
            (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: anchor) ?? anchor)
        let scheduledDate = hasTime ? date :
            (calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date)
        guard let next = repetition.nextDate(after: scheduledAnchor, now: max(now, scheduledDate), calendar: calendar) else {
            return nil
        }
        var item = self
        item.id = UUID()
        item.date = next
        item.recurrenceAnchor = scheduledAnchor
        item.nextOccurrenceID = nil
        item.isCompleted = false
        item.completedAt = nil
        item.snoozedUntil = nil
        return item
    }
}
