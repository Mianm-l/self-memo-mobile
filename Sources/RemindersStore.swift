import EventKit
import Foundation
import SwiftUI

struct ReminderItem: Sendable {
    let itemID: String
    let title: String
    let dueDate: Date?
    let hasDueTime: Bool
    let isOverdue: Bool
    let listName: String
    let colorHex: String

    init(
        itemID: String,
        title: String,
        dueDate: Date?,
        hasDueTime: Bool = false,
        isOverdue: Bool = false,
        listName: String = "",
        colorHex: String = "#2563EB"
    ) {
        self.itemID = itemID
        self.title = title
        self.dueDate = dueDate
        self.hasDueTime = hasDueTime
        self.isOverdue = isOverdue
        self.listName = listName
        self.colorHex = colorHex
    }

    var color: Color {
        Color(hex: colorHex)
    }

    var timeTag: String? {
        guard let dueDate else { return nil }
        let dayStart = Calendar.current.startOfDay(for: Date())
        if dueDate < dayStart {
            return "已逾期"
        }
        guard hasDueTime else { return nil }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: dueDate)
        guard let hour = comps.hour, let minute = comps.minute else { return nil }
        let hm = String(format: "%02d:%02d", hour, minute)
        return isOverdue ? "逾期 \(hm)" : hm
    }
}

struct ReminderGroup {
    let listName: String
    let listID: String
    let color: Color
    let colorHex: String
    var pending: [ReminderItem]
    var completed: [ReminderItem]
}

struct TodaySummary {
    let listName: String
    let listColor: Color
    let pending: [ReminderItem]
    let completed: [ReminderItem]
    let groups: [ReminderGroup]
}

extension CGColor {
    var srgbHex: String {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = converted(to: srgb, intent: .defaultIntent, options: nil),
              let comps = converted.components,
              comps.count >= 3 else {
            return "#2563EB"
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

enum ReminderCreateError: LocalizedError {
    case permissionDenied
    case noCalendarAvailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得系统「提醒事项」权限，请到 设置 → 随手备忘 → 提醒事项 中开启权限"
        case .noCalendarAvailable:
            return "系统中没有可用的提醒事项列表"
        }
    }
}

enum RemindersStore {

    static let remindersDidChangeNotification = Notification.Name("MouseMemoRemindersDidChange")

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

    /// 创建一条系统「提醒事项」（供复诊、疫苗、驱虫等联动第一页「今日待办」）
    static func createReminder(
        title: String,
        notes: String? = nil,
        dueDate: Date,
        hasDueTime: Bool = false,
        listID: String? = nil
    ) async throws -> (itemID: String, listName: String) {
        if authorizationStatus == .notDetermined {
            _ = await requestAccess()
        }
        let status = authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            throw ReminderCreateError.permissionDenied
        }

        let result = try await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let calendars = store.calendars(for: .reminder)
            let targetCalendar: EKCalendar?
            if let listID, let matched = calendars.first(where: { $0.calendarIdentifier == listID }) {
                targetCalendar = matched
            } else {
                targetCalendar = store.defaultCalendarForNewReminders() ?? calendars.first
            }
            guard let calendar = targetCalendar else {
                throw ReminderCreateError.noCalendarAvailable
            }

            let reminder = EKReminder(eventStore: store)
            reminder.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let notes {
                let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanNotes.isEmpty {
                    reminder.notes = cleanNotes
                }
            }
            reminder.calendar = calendar

            let cal = Calendar.current
            let components: Set<Calendar.Component> = hasDueTime
                ? [.year, .month, .day, .hour, .minute]
                : [.year, .month, .day]
            reminder.dueDateComponents = cal.dateComponents(components, from: dueDate)

            let alarmDate: Date
            if hasDueTime {
                alarmDate = dueDate
            } else {
                alarmDate = cal.date(bySettingHour: 9, minute: 0, second: 0, of: dueDate) ?? dueDate
            }
            reminder.addAlarm(EKAlarm(absoluteDate: alarmDate))

            try store.save(reminder, commit: true)
            let listName = calendar.title.isEmpty ? "默认列表" : calendar.title
            return (itemID: reminder.calendarItemIdentifier, listName: listName)
        }.value

        await MainActor.run {
            NotificationCenter.default.post(name: remindersDidChangeNotification, object: nil)
        }
        return result
    }

    /// 查询已关联系统提醒事项的当前状态（需 fullAccess）
    static func reminderStatus(itemID: String) -> (exists: Bool, isCompleted: Bool) {
        guard authorizationStatus == .fullAccess else { return (false, false) }
        let store = EKEventStore()
        guard let reminder = store.calendarItem(withIdentifier: itemID) as? EKReminder else {
            return (false, false)
        }
        return (true, reminder.isCompleted)
    }

    static func reminderLists() -> [(id: String, name: String)] {
        let store = EKEventStore()
        return store.calendars(for: .reminder)
            .map { ($0.calendarIdentifier, $0.title.isEmpty ? "未命名分类" : $0.title) }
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
    /// 待办 = 未完成且截止日期在今天(忽略往日已逾期);已完成 = 今天内完成的。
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
                ? [ReminderGroup(listName: "全部", listID: "", color: Color(UIColor.systemBlue), colorHex: "#2563EB", pending: [], completed: [])]
                : []
        }

        let predicate = store.predicateForReminders(in: calendars)
        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        let calendar = Calendar.current
        let now = Date()

        let metaByList = Dictionary(uniqueKeysWithValues: calendars.map { cal in
            let title = cal.title.isEmpty ? "未命名分类" : cal.title
            let hex = cal.cgColor?.srgbHex ?? "#2563EB"
            return (cal.calendarIdentifier, (title: title, hex: hex))
        })

        struct Bucket {
            var pending: [ReminderItem] = []
            var completed: [(Date, ReminderItem)] = []
        }
        var byList: [String: Bucket] = [:]

        for reminder in reminders {
            let dueDate = reminder.dueDateComponents.flatMap { $0.date ?? calendar.date(from: $0) }
            let completedAt: Date?
            if reminder.isCompleted {
                guard let when = reminder.completionDate ?? dueDate,
                      calendar.isDate(when, inSameDayAs: now) else { continue }
                completedAt = when
            } else {
                // 只读取当天待办,忽略往日已逾期条目
                guard let due = dueDate, calendar.isDate(due, inSameDayAs: now) else { continue }
                completedAt = nil
            }

            let list = reminder.calendar?.calendarIdentifier ?? ""
            let meta = metaByList[list] ?? (title: "未命名分类", hex: "#2563EB")
            let hasDueTime = reminder.dueDateComponents?.hour != nil
            let overdue = completedAt == nil && hasDueTime && (dueDate.map { $0 < now } ?? false)
            let item = ReminderItem(
                itemID: reminder.calendarItemIdentifier,
                title: reminder.title ?? "",
                dueDate: dueDate,
                hasDueTime: hasDueTime,
                isOverdue: overdue,
                listName: meta.title,
                colorHex: meta.hex)

            if let completedAt {
                byList[list, default: Bucket()].completed.append((completedAt, item))
            } else {
                byList[list, default: Bucket()].pending.append(item)
            }
        }

        return calendars.compactMap { ekCalendar in
            let id = ekCalendar.calendarIdentifier
            let meta = metaByList[id] ?? (title: "未命名分类", hex: "#2563EB")
            let color = Color(hex: meta.hex)
            if let bucket = byList[id] {
                let pending = bucket.pending.sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
                let completed = bucket.completed.sorted { $0.0 < $1.0 }.map(\.1)
                return ReminderGroup(
                    listName: meta.title,
                    listID: id,
                    color: color,
                    colorHex: meta.hex,
                    pending: pending,
                    completed: completed)
            }
            return includeEmpty
                ? ReminderGroup(
                    listName: meta.title,
                    listID: id,
                    color: color,
                    colorHex: meta.hex,
                    pending: [],
                    completed: [])
                : nil
        }
    }

    /// 供小组件与实时活动使用:listID 为 nil 时合并全部分类并保留各分组明细,否则返回指定分类
    static func fetchTodaySummary(listID: String? = nil) async throws -> TodaySummary {
        let groups = try await fetchTodayGroups(listID: listID, includeEmpty: true)
        if listID != nil, let group = groups.first {
            return TodaySummary(
                listName: group.listName,
                listColor: group.color,
                pending: group.pending,
                completed: group.completed,
                groups: groups)
        }
        let mergedPending = groups.flatMap(\.pending)
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
        let mergedCompleted = groups.flatMap(\.completed)
        return TodaySummary(
            listName: "全部",
            listColor: Color(hex: "#2563EB"),
            pending: mergedPending,
            completed: mergedCompleted,
            groups: groups)
    }
}
