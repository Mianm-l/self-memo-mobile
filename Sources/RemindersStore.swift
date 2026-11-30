import EventKit
import Foundation
import SwiftUI

struct ReminderItem: Sendable {
    let itemID: String
    let title: String
    let dueDate: Date?
    let colorHex: String

    init(itemID: String, title: String, dueDate: Date?, colorHex: String = "#007AFF") {
        self.itemID = itemID
        self.title = title
        self.dueDate = dueDate
        self.colorHex = colorHex
    }

    var color: Color {
        Color(hex: colorHex)
    }
}

struct ReminderGroup {
    let listName: String
    let listID: String
    let color: Color
    var pending: [ReminderItem]
    var completed: [ReminderItem]
}

struct TodaySummary {
    let listName: String
    let listColor: Color
    let pending: [ReminderItem]
    let completed: [ReminderItem]
}

extension CGColor {
    var srgbHex: String {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components,
              comps.count >= 3 else {
            return "#007AFF"
        }
        let r = Int((min(max(comps[0], 0), 1) * 255).rounded())
        let g = Int((min(max(comps[1], 0), 1) * 255).rounded())
        let b = Int((min(max(comps[2], 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else {
            self.init(UIColor.systemBlue)
            return
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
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

    /// 切换完成状态,写回系统提醒事项
    static func setCompleted(itemID: String, completed: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let status = EKEventStore.authorizationStatus(for: .reminder)
            guard status == .fullAccess else { return }
            guard let reminder = store.calendarItem(withIdentifier: itemID) as? EKReminder else { return }
            reminder.isCompleted = completed
            try store.save(reminder, commit: true)
        }.value
    }

    static func reminderLists() -> [(id: String, name: String)] {
        let store = EKEventStore()
        return store.calendars(for: .reminder)
            .map { ($0.calendarIdentifier, $0.title) }
    }

    static func reminderListID(named name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "全部" else {
            return nil
        }
        return reminderLists().first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }?.id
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

        let hexByList = Dictionary(uniqueKeysWithValues: calendars.map {
            ($0.calendarIdentifier, $0.cgColor?.srgbHex ?? "#007AFF")
        })

        struct Bucket {
            var pending: [ReminderItem] = []
            var completed: [(Date, ReminderItem)] = []
        }
        var byList: [String: Bucket] = [:]

        for reminder in reminders {
            let list = reminder.calendar?.calendarIdentifier ?? ""
            let item = ReminderItem(
                itemID: reminder.calendarItemIdentifier,
                title: reminder.title ?? "",
                dueDate: reminder.dueDateComponents?.date,
                colorHex: hexByList[list] ?? "#007AFF")
            if reminder.isCompleted {
                let when = reminder.completionDate ?? reminder.dueDateComponents?.date ?? dayStart
                if when >= dayStart && when <= dayEnd {
                    byList[list, default: Bucket()].completed.append((when, item))
                }
            } else if let due = item.dueDate, due <= dayEnd {
                byList[list, default: Bucket()].pending.append(item)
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

    /// 供小组件与实时活动使用:listID 为 nil 时合并全部分类,否则返回指定分类
    static func fetchTodaySummary(listID: String? = nil) async throws -> TodaySummary {
        let groups = try await fetchTodayGroups(listID: listID, includeEmpty: true)
        if listID != nil, let group = groups.first {
            return TodaySummary(
                listName: group.listName,
                listColor: group.color,
                pending: group.pending,
                completed: group.completed)
        }
        let mergedPending = groups.flatMap(\.pending)
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        let mergedCompleted = groups.flatMap(\.completed)
        return TodaySummary(
            listName: "全部",
            listColor: Color(UIColor.systemBlue),
            pending: mergedPending,
            completed: mergedCompleted)
    }
}
