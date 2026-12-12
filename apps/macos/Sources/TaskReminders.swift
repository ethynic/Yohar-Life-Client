import Foundation
import Observation
import UserNotifications

@MainActor
protocol TaskNotificationScheduling {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws
    func pendingRequests() async -> [UNNotificationRequest]
    func remove(ids: [String])
    func add(_ request: UNNotificationRequest) async throws
}

private struct SystemTaskNotifications: TaskNotificationScheduling {
    let center: UNUserNotificationCenter

    func authorizationStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func requestAuthorization() async throws { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
    func pendingRequests() async -> [UNNotificationRequest] { await center.pendingNotificationRequests() }
    func remove(ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
}

@MainActor
@Observable
final class TaskReminders {
    enum Delivery: Equatable {
        case checking, scheduled, cleared, permissionRequired, expired, unverified, failed

        func message(locale: Locale = .current) -> String {
            switch self {
            case .checking: String(localized: "任务已保存。正在核对系统通知…", locale: locale)
            case .scheduled: String(localized: "任务已保存，提醒已安排。", locale: locale)
            case .cleared: String(localized: "任务已保存。提醒已清除。", locale: locale)
            case .permissionRequired: String(localized: "任务已保存。系统通知权限未开启，未安排提醒。", locale: locale)
            case .expired: String(localized: "提醒时间已过。", locale: locale)
            case .unverified: String(localized: "任务已保存。未能核对系统提醒。", locale: locale)
            case .failed: String(localized: "任务已保存。系统未能安排提醒。", locale: locale)
            }
        }

        var canRetry: Bool { self == .permissionRequired || self == .unverified || self == .failed }
    }

    private struct Schedule: Equatable {
        let title: String
        let date: Date
    }

    private let nativeCenter: UNUserNotificationCenter?
    private let notifications: any TaskNotificationScheduling
    private let now: () -> Date
    var center: UNUserNotificationCenter { nativeCenter ?? .current() }
    private var noticeText: String?
    var notice: String? {
        if let id = noticeTaskID, deliveries[id] != .expired,
           let time = desired[id]?.date, time <= now() { return nil }
        return noticeText
    }
    private var noticeTaskID: UUID?
    private(set) var deliveries: [UUID: Delivery] = [:]
    private var desired: [UUID: Schedule] = [:]
    private var queue: Task<Void, Never>?
    private static let scheduleDateKey = "yoharReminderDate"

    init(center: UNUserNotificationCenter = .current()) {
        nativeCenter = center
        notifications = SystemTaskNotifications(center: center)
        now = Date.init
    }

    init(notifications: any TaskNotificationScheduling, clock: @escaping () -> Date) {
        nativeCenter = nil
        self.notifications = notifications
        now = clock
    }

    func update(tasks: [TaskRecord], mayAskPermission: Bool, retryID: UUID? = nil, reconcilePending: Bool = false) {
        var next: [UUID: Schedule] = [:]
        for task in tasks where task.completedAt == nil {
            if let date = task.reminderAt { next[task.id] = Schedule(title: task.title, date: date) }
        }

        var changed = Set(desired.keys).union(next.keys).filter { desired[$0] != next[$0] }
        if let retryID { changed.insert(retryID) }
        desired = next
        let taskIDs = Set(tasks.map(\.id))
        deliveries = deliveries.filter { taskIDs.contains($0.key) }
        for id in changed where taskIDs.contains(id) { deliveries[id] = .checking }
        if mayAskPermission || (noticeTaskID.map(changed.contains) ?? false) { dismissNotice() }
        guard !changed.isEmpty || !mayAskPermission || reconcilePending else { return }

        let previous = queue
        queue = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            var ids = changed
            if !mayAskPermission || reconcilePending {
                let pending = await self.notifications.pendingRequests()
                let current = Set(self.desired.keys.map(identifier(for:)))
                let obsolete = pending.map(\.identifier).filter { $0.hasPrefix("task-reminder.") && !current.contains($0) }
                if !obsolete.isEmpty { self.notifications.remove(ids: obsolete) }
                if reconcilePending {
                    let status = await self.notifications.authorizationStatus()
                    ids.formUnion(taskIDs.filter { next[$0] == nil && self.deliveries[$0]?.canRetry == true })
                    for (id, schedule) in next where self.desired[id] == schedule && !ids.contains(id) {
                        if schedule.date <= self.now() {
                            self.record(.expired, id: id, explicit: false)
                        } else if Self.authorized(status), self.matches(pending, id: id, schedule: schedule) {
                            self.record(.scheduled, id: id, explicit: false)
                        } else {
                            ids.insert(id)
                        }
                    }
                }
            }
            for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) where self.desired[id] == next[id] {
                let identifier = self.identifier(for: id)
                let delivery: Delivery?
                if let schedule = next[id] {
                    delivery = await self.schedule(id: id, schedule: schedule, mayAskPermission: mayAskPermission)
                } else {
                    self.notifications.remove(ids: [identifier])
                    let pending = await self.notifications.pendingRequests()
                    delivery = pending.contains { $0.identifier == identifier } ? .unverified : .cleared
                }
                guard let delivery, self.desired[id] == next[id] else { continue }
                if taskIDs.contains(id) { self.record(delivery, id: id, explicit: id == retryID) }
            }
        }
    }

    func finishPendingUpdates(onlyIfAuthorized: Bool = false) async {
        guard let queue else { return }
        if onlyIfAuthorized {
            guard Self.authorized(await notifications.authorizationStatus()) else { return }
        }
        await queue.value
    }

    func dismissNotice() {
        noticeText = nil
        noticeTaskID = nil
    }

    private func record(_ delivery: Delivery, id: UUID, explicit: Bool) {
        deliveries[id] = delivery
        if explicit {
            noticeText = delivery.message()
            noticeTaskID = id
        } else if delivery == .permissionRequired {
            noticeText = String(localized: "有待办已设定提醒时间，但系统通知权限未开启。")
            noticeTaskID = id
        } else if delivery == .failed || delivery == .unverified {
            noticeText = String(localized: "有待办的提醒未能恢复。")
            noticeTaskID = id
        } else if noticeTaskID == id {
            dismissNotice()
        }
    }

    private func schedule(id: UUID, schedule: Schedule, mayAskPermission: Bool) async -> Delivery? {
        let identifier = identifier(for: id)
        guard schedule.date > now() else {
            notifications.remove(ids: [identifier])
            return .expired
        }

        do {
            var status = await notifications.authorizationStatus()
            guard desired[id] == schedule else { return nil }
            if status == .notDetermined, mayAskPermission {
                try await notifications.requestAuthorization()
                status = await notifications.authorizationStatus()
            }
            guard desired[id] == schedule else { return nil }
            guard Self.authorized(status) else {
                notifications.remove(ids: [identifier])
                return .permissionRequired
            }

            let seconds = schedule.date.timeIntervalSince(now())
            guard seconds > 0 else {
                notifications.remove(ids: [identifier])
                return .expired
            }
            let content = UNMutableNotificationContent()
            content.title = String(localized: "待办提醒")
            content.body = schedule.title
            content.sound = .default
            content.userInfo = [Self.scheduleDateKey: schedule.date.timeIntervalSince1970]
            let trigger = UNCalendarNotificationTrigger(dateMatching: Self.triggerComponents(schedule.date), repeats: false)
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            try await notifications.add(request)
            let pending = await notifications.pendingRequests()
            if schedule.date <= now() { return .expired }
            if matches(pending, id: id, schedule: schedule) { return .scheduled }
            if desired[id] == schedule { notifications.remove(ids: [identifier]) }
            return .unverified
        } catch {
            // An older request with the same ID must not fire after a failed reschedule.
            if desired[id] == schedule { notifications.remove(ids: [identifier]) }
            return .failed
        }
    }

    private func matches(_ pending: [UNNotificationRequest], id: UUID, schedule: Schedule) -> Bool {
        pending.contains { request in
            guard request.identifier == identifier(for: id), request.content.body == schedule.title,
                  request.content.userInfo[Self.scheduleDateKey] as? Double == schedule.date.timeIntervalSince1970,
                  let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats
            else { return false }
            let actual = trigger.dateComponents.date ?? Calendar(identifier: .gregorian).date(from: trigger.dateComponents)
            let expected = Self.triggerComponents(schedule.date).date
            return actual == expected && expected != nil
        }
    }

    private static func triggerComponents(_ date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.calendar = calendar
        components.timeZone = .gmt
        return components
    }

    private static func authorized(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional
    }

    private func identifier(for id: UUID) -> String {
        "task-reminder.\(id.uuidString)"
    }
}
