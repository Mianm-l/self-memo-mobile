import EventKit
import SwiftUI

struct ReminderItem {
    let title: String
    let dueDate: Date?
}

struct ReminderGroup {
    let listName: String
    let listID: String
    let color: Color
    let pending: [ReminderItem]
    let completed: [ReminderItem]
}

enum RemindersStore {

    static var authorizationStatus: EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .reminder)
    }

    static func requestAccess() async -> Bool {
        let store = EKEventStore()
        do {
            return try await store.requestFullAccessToReminders()
        } catch {
            return false
        }
    }

    static func reminderLists() -> [(id: String, name: String)] {
        let store = EKEventStore()
        return store.calendars(for: .reminderType)
            .map { ($0.calendarIdentifier, $0.title) }
    }

    /// 抓取"今天"的待办与已完成,按提醒事项分类分组。
    /// 待办 = 未完成且截止日期在今天或已逾期;已完成 = 今天内完成的。
    /// - Parameters:
    ///   - listID: 传 nil 汇总全部分类
    ///   - includeEmpty: true 时保留没有今天条目的分类(小组件需要展示空态)
    static func fetchTodayGroups(listID: String? = nil, includeEmpty: Bool = false) async throws -> [ReminderGroup] {
        let status = authorizationStatus
        guard status == .fullAccess || status == .writeOnly else { return [] }

        let store = EKEventStore()
        let calendars = store.calendars(for: .reminder)
            .filter { listID == nil || $0.calendarIdentifier == listID }
        guard !calendars.isEmpty else {
            return includeEmpty
                ? [ReminderGroup(listName: "全部", listID: "", color: Color(UIColor.systemBlue), pending: [], completed: [])]
                : []
        }

        let predicate = store.predicateForReminders(in: calendars)
        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Date())
        let dayEnd = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: dayStart) ?? dayStart

        struct Bucket {
            var pending: [ReminderItem] = []
            var completed: [(Date, ReminderItem)] = []
        }
        var byList: [String: Bucket] = [:]

        for reminder in reminders {
            let list = reminder.calendar?.calendarIdentifier ?? ""
            let title = reminder.title ?? ""
            if reminder.isCompleted {
                let when = reminder.completionDate ?? reminder.dueDateComponents?.date ?? dayStart
                if when >= dayStart && when <= dayEnd {
                    byList[list, default: Bucket()].completed.append(
                        (when, ReminderItem(title: title, dueDate: reminder.dueDateComponents?.date)))
                }
            } else if let due = reminder.dueDateComponents?.date, due <= dayEnd {
                byList[list, default: Bucket()].pending.append(
                    ReminderItem(title: title, dueDate: due))
            }
        }

        return calendars.compactMap { ekCalendar in
            let id = ekCalendar.calendarIdentifier
            if let bucket = byList[id] {
                let pending = bucket.pending.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
                let completed = bucket.completed.sorted { $0.0 < $1.0 }.map(\.1)
                return ReminderGroup(
                    listName: ekCalendar.title.isEmpty ? "未命名分类" : ekCalendar.title,
                    listID: id,
                    color: Color(cgColor: ekCalendar.cgColor ?? UIColor.systemBlue.cgColor),
                    pending: pending,
                    completed: completed)
            }
            return includeEmpty
                ? ReminderGroup(
                    listName: ekCalendar.title.isEmpty ? "未命名分类" : ekCalendar.title,
                    listID: id,
                    color: Color(cgColor: ekCalendar.cgColor ?? UIColor.systemBlue.cgColor),
                    pending: [], completed: [])
                : nil
        }
    }
}
