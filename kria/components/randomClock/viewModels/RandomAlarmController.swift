import Combine
import Foundation

struct RandomClockInterval: Equatable, Sendable {
    static let limits = 1...120
    let minimum: Int
    let maximum: Int

    init?(minimum: String, maximum: String) {
        guard let min = Int(minimum.trimmingCharacters(in: .whitespacesAndNewlines)),
              let max = Int(maximum.trimmingCharacters(in: .whitespacesAndNewlines)),
              Self.limits.contains(min), Self.limits.contains(max), min <= max else { return nil }
        self.minimum = min
        self.maximum = max
    }
}

@MainActor
final class RandomClockViewModel: ObservableObject {
    static let shared = RandomClockViewModel()
    @Published private(set) var isEnabled = false
    @Published private(set) var statusText = "未开启"
    @Published private(set) var minIntervalMinutes = 3
    @Published private(set) var maxIntervalMinutes = 5

    private var randomClockLoopTask: Task<Void, Never>?
    private let reminderWindowCoordinator = RandomClockReminderWindowCoordinator()
    private let reminderTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    deinit {
        randomClockLoopTask?.cancel()
    }

    var skillStatusText: String {
        let state = isEnabled ? "已开启" : "未开启"
        let detail = isEnabled && statusText != "未开启" ? " · \(statusText)" : ""
        return "随机闹钟\(state)，间隔 \(minIntervalMinutes)–\(maxIntervalMinutes) 分钟\(detail)。"
    }

    func setRandomClockEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }

        if enabled {
            isEnabled = true
            startRandomClockLoop()
        } else {
            stopRandomClockLoop()
        }
    }

    func setInterval(_ interval: RandomClockInterval) {
        minIntervalMinutes = interval.minimum
        maxIntervalMinutes = interval.maximum
    }

    private func startRandomClockLoop() {
        randomClockLoopTask?.cancel()

        randomClockLoopTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled, self.isEnabled {
                let minSeconds = self.minIntervalMinutes * 60
                let maxSeconds = self.maxIntervalMinutes * 60
                let delaySeconds = Int.random(in: minSeconds ... maxSeconds)
                let fireTime = Date().addingTimeInterval(TimeInterval(delaySeconds))
                self.statusText = "下一次提醒：\(self.reminderTimeFormatter.string(from: fireTime))"

                do {
                    try await Task.sleep(for: .seconds(delaySeconds))
                } catch {
                    break
                }

                guard !Task.isCancelled, self.isEnabled else {
                    break
                }

                self.statusText = "提醒中..."
                _ = await self.reminderWindowCoordinator.presentRandomClockReminder(timeout: 10)
                self.statusText = self.isEnabled ? "已关闭提醒，准备下一次随机闹钟..." : "未开启"
            }

            if !self.isEnabled {
                self.statusText = "未开启"
            }
        }
    }

    private func stopRandomClockLoop() {
        isEnabled = false
        randomClockLoopTask?.cancel()
        randomClockLoopTask = nil
        reminderWindowCoordinator.dismissReminderIfNeeded()
        statusText = "未开启"
    }
}
