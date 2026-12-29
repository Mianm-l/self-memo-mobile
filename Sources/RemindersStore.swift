import EventKit
import Foundation
import SwiftUI

struct ReminderItem: Sendable {
    let itemID: String
    let title: String
    let dueDate: Date?
    let hasDueTime: Bool
    let isOverdue: Bool
    let listID: String
    let listName: String
    let colorHex: String
    let notes: String?
    let recurrenceLabel: String?
    let isProjectedRecurring: Bool
    let originalDueDate: Date?

    init(
        itemID: String,
        title: String,
        dueDate: Date?,
        hasDueTime: Bool = false,
        isOverdue: Bool = false,
        listID: String = "",
        listName: String = "",
        colorHex: String = "#2563EB",
        notes: String? = nil,
        recurrenceLabel: String? = nil,
        isProjectedRecurring: Bool = false,
        originalDueDate: Date? = nil
    ) {
        self.itemID = itemID
        self.title = title
        self.dueDate = dueDate
        self.hasDueTime = hasDueTime
        self.isOverdue = isOverdue
        self.listID = listID
        self.listName = listName
        self.colorHex = colorHex
        self.notes = notes
        self.recurrenceLabel = recurrenceLabel
        self.isProjectedRecurring = isProjectedRecurring
        self.originalDueDate = originalDueDate
    }

    var color: Color {
        Color(hex: colorHex)
    }

    var readableColor: Color {
        Color.readableAccent(hex: colorHex)
    }

    var timeTag: String? {
        guard let dueDate else { return nil }
        let dayStart = Calendar.current.startOfDay(for: Date())
        if !isProjectedRecurring && dueDate < dayStart {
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

    var readableColor: Color {
        Color.readableAccent(hex: colorHex)
    }
}

struct ReminderListOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let colorHex: String

    var color: Color { Color(hex: colorHex) }
    var readableColor: Color { Color.readableAccent(hex: colorHex) }
}

enum ReminderRepeatOption: String, CaseIterable, Identifiable {
    case none = "不重复"
    case daily = "每天"
    case weekdays = "工作日"
    case weekly = "每周"
    case monthly = "每月"

    var id: String { rawValue }

    func makeRule() -> EKRecurrenceRule? {
        switch self {
        case .none:
            return nil
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekdays:
            let days: [EKWeekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
            return EKRecurrenceRule(
                recurrenceWith: .weekly,
                interval: 1,
                daysOfTheWeek: days.map { EKRecurrenceDayOfWeek($0) },
                daysOfTheMonth: nil,
                monthsOfTheYear: nil,
                weeksOfTheYear: nil,
                daysOfTheYear: nil,
                setPositions: nil,
                end: nil
            )
        case .weekly:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        case .monthly:
            return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)
        }
    }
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
    /// hex 字符串（如 "#2563EB"）→ Color；App 与小组件共用（定义在 RemindersStore.swift）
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

    /// 对亮黄色等高亮度分类色做适度加深，保证在浅色卡片上文字和线条清晰可读
    static func readableAccent(hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else {
            return Color(UIColor.systemBlue)
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if luminance > 0.66 {
            let factor = 0.76
            return Color(.sRGB, red: r * factor, green: g * factor, blue: b * factor, opacity: 1)
        }
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

enum RecurrenceEvaluator {
    static var gregorianCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Calendar.current.timeZone
        cal.firstWeekday = Calendar.current.firstWeekday
        return cal
    }

    static func occursOnDay(
        _ targetDay: Date,
        anchorDueDate: Date,
        rules: [EKRecurrenceRule],
        calendar: Calendar = gregorianCalendar
    ) -> Bool {
        let target = calendar.startOfDay(for: targetDay)
        let anchor = calendar.startOfDay(for: anchorDueDate)
        return rules.contains { occursOnDay(target, anchorDay: anchor, rule: $0, calendar: calendar) }
    }

    static func occursOnDay(
        _ targetDay: Date,
        anchorDay: Date,
        rule: EKRecurrenceRule,
        calendar: Calendar = gregorianCalendar
    ) -> Bool {
        guard targetDay >= anchorDay else { return false }
        if let endDate = rule.recurrenceEnd?.endDate {
            let endDay = calendar.startOfDay(for: endDate)
            guard targetDay <= endDay else { return false }
        }
        guard matchesPattern(targetDay, anchorDay: anchorDay, rule: rule, calendar: calendar) else {
            return false
        }
        if let maxCount = rule.recurrenceEnd?.occurrenceCount, maxCount > 0 {
            let interval = max(1, rule.interval)
            let isSimpleDaily = rule.frequency == .daily
                && (rule.daysOfTheWeek ?? []).isEmpty
                && (rule.daysOfTheMonth ?? []).isEmpty
                && (rule.monthsOfTheYear ?? []).isEmpty
                && (rule.daysOfTheYear ?? []).isEmpty
                && (rule.weeksOfTheYear ?? []).isEmpty
                && (rule.setPositions ?? []).isEmpty
            if isSimpleDaily {
                let dayDiff = calendar.dateComponents([.day], from: anchorDay, to: targetDay).day ?? 0
                return (dayDiff / interval) + 1 <= maxCount
            }
            let count = countOccurrences(from: anchorDay, through: targetDay, rule: rule, limit: maxCount, calendar: calendar)
            return count <= maxCount
        }
        return true
    }

    static func countOccurrences(
        from anchorDay: Date,
        through endDay: Date,
        rule: EKRecurrenceRule,
        limit: Int = Int.max,
        calendar: Calendar = gregorianCalendar
    ) -> Int {
        guard endDay >= anchorDay else { return 0 }
        var cursor = anchorDay
        var count = 0
        var guardSteps = 0
        let maxSteps = 50_000
        while cursor <= endDay && guardSteps < maxSteps {
            guardSteps += 1
            if matchesPattern(cursor, anchorDay: anchorDay, rule: rule, calendar: calendar) {
                count += 1
                if count > limit { return count }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return count
    }

    static func summaryLabel(for rules: [EKRecurrenceRule]?) -> String? {
        guard let rule = rules?.first else { return nil }
        let interval = max(1, rule.interval)
        let daysOfWeek = (rule.daysOfTheWeek ?? []).map { $0.dayOfTheWeek.rawValue }.sorted()

        if daysOfWeek == [2, 3, 4, 5, 6] && interval == 1 && (rule.frequency == .weekly || rule.frequency == .daily) {
            return "工作日"
        }
        if daysOfWeek == [1, 7] && interval == 1 && (rule.frequency == .weekly || rule.frequency == .daily) {
            return "周末"
        }

        switch rule.frequency {
        case .daily:
            return interval == 1 ? "每天" : "每\(interval)天"
        case .weekly:
            if interval == 1 {
                if daysOfWeek == [1, 2, 3, 4, 5, 6, 7] { return "每天" }
                if !daysOfWeek.isEmpty && daysOfWeek.count <= 3 {
                    let names = daysOfWeek.compactMap { shortWeekdayName($0) }
                    if !names.isEmpty {
                        return "每" + names.joined(separator: "、")
                    }
                }
                return "每周"
            }
            return "每\(interval)周"
        case .monthly:
            return interval == 1 ? "每月" : "每\(interval)月"
        case .yearly:
            return interval == 1 ? "每年" : "每\(interval)年"
        @unknown default:
            return "重复"
        }
    }

    private static func shortWeekdayName(_ weekday: Int) -> String? {
        switch weekday {
        case 1: return "周日"
        case 2: return "周一"
        case 3: return "周二"
        case 4: return "周三"
        case 5: return "周四"
        case 6: return "周五"
        case 7: return "周六"
        default: return nil
        }
    }

    private static func matchesPattern(
        _ targetDay: Date,
        anchorDay: Date,
        rule: EKRecurrenceRule,
        calendar: Calendar
    ) -> Bool {
        let interval = max(1, rule.interval)
        let daysOfWeek = rule.daysOfTheWeek ?? []
        let daysOfMonth = (rule.daysOfTheMonth ?? []).map(\.intValue)
        let monthsOfYear = (rule.monthsOfTheYear ?? []).map(\.intValue)
        let daysOfYear = (rule.daysOfTheYear ?? []).map(\.intValue)
        let weeksOfYear = (rule.weeksOfTheYear ?? []).map(\.intValue)
        let setPositions = (rule.setPositions ?? []).map(\.intValue)

        switch rule.frequency {
        case .daily:
            guard let dayDiff = calendar.dateComponents([.day], from: anchorDay, to: targetDay).day,
                  dayDiff >= 0, dayDiff % interval == 0 else { return false }
            if !monthsOfYear.isEmpty {
                let m = calendar.component(.month, from: targetDay)
                if !monthsOfYear.contains(m) { return false }
            }
            if !daysOfMonth.isEmpty, !matchesDaysOfMonth(targetDay, daysOfMonth: daysOfMonth, calendar: calendar) {
                return false
            }
            if !daysOfWeek.isEmpty {
                let wd = calendar.component(.weekday, from: targetDay)
                if !daysOfWeek.contains(where: { $0.dayOfTheWeek.rawValue == wd }) { return false }
            }
            return true

        case .weekly:
            var weekCal = calendar
            if (1...7).contains(rule.firstDayOfTheWeek) {
                weekCal.firstWeekday = rule.firstDayOfTheWeek
            }
            let anchorWeekStart = startOfWeek(for: anchorDay, calendar: weekCal)
            let targetWeekStart = startOfWeek(for: targetDay, calendar: weekCal)
            guard let dayDiff = weekCal.dateComponents([.day], from: anchorWeekStart, to: targetWeekStart).day,
                  dayDiff >= 0 else { return false }
            let weekDiff = dayDiff / 7
            guard weekDiff % interval == 0 else { return false }
            if !monthsOfYear.isEmpty {
                let m = calendar.component(.month, from: targetDay)
                if !monthsOfYear.contains(m) { return false }
            }
            if !daysOfMonth.isEmpty, !matchesDaysOfMonth(targetDay, daysOfMonth: daysOfMonth, calendar: calendar) {
                return false
            }
            let allowedWeekdays = daysOfWeek.isEmpty
                ? [calendar.component(.weekday, from: anchorDay)]
                : daysOfWeek.map { $0.dayOfTheWeek.rawValue }
            let targetWd = calendar.component(.weekday, from: targetDay)
            guard allowedWeekdays.contains(targetWd) else { return false }
            if !setPositions.isEmpty {
                var candidates: [Date] = []
                for offset in 0..<7 {
                    if let d = weekCal.date(byAdding: .day, value: offset, to: targetWeekStart) {
                        let wd = weekCal.component(.weekday, from: d)
                        if allowedWeekdays.contains(wd) {
                            candidates.append(d)
                        }
                    }
                }
                return matchesSetPositions(targetDay, candidates: candidates, setPositions: setPositions, calendar: weekCal)
            }
            return true

        case .monthly:
            let anchorYM = calendar.dateComponents([.year, .month], from: anchorDay)
            let targetYM = calendar.dateComponents([.year, .month], from: targetDay)
            guard let ay = anchorYM.year, let am = anchorYM.month,
                  let ty = targetYM.year, let tm = targetYM.month else { return false }
            let monthDiff = (ty - ay) * 12 + (tm - am)
            guard monthDiff >= 0, monthDiff % interval == 0 else { return false }
            if !monthsOfYear.isEmpty, !monthsOfYear.contains(tm) { return false }

            let targetDayNum = calendar.component(.day, from: targetDay)
            if daysOfMonth.isEmpty && daysOfWeek.isEmpty {
                return targetDayNum == calendar.component(.day, from: anchorDay)
            }

            let monthDays = calendar.range(of: .day, in: .month, for: targetDay)?.count ?? 31
            var candidateDays = Array(1...monthDays)
            if !daysOfMonth.isEmpty {
                let allowed = Set(daysOfMonth.compactMap { resolvePositiveIndex($0, total: monthDays) })
                candidateDays = candidateDays.filter { allowed.contains($0) }
            }
            if !daysOfWeek.isEmpty {
                candidateDays = candidateDays.filter { dayNum in
                    guard let date = calendar.date(from: DateComponents(year: ty, month: tm, day: dayNum)) else { return false }
                    let wd = calendar.component(.weekday, from: date)
                    let nthFromStart = ((dayNum - 1) / 7) + 1
                    let nthFromEnd = -(((monthDays - dayNum) / 7) + 1)
                    return daysOfWeek.contains { ruleDay in
                        guard ruleDay.dayOfTheWeek.rawValue == wd else { return false }
                        if ruleDay.weekNumber == 0 { return true }
                        return ruleDay.weekNumber > 0 ? (nthFromStart == ruleDay.weekNumber) : (nthFromEnd == ruleDay.weekNumber)
                    }
                }
            }
            if !setPositions.isEmpty {
                let allowedPositions = Set(setPositions.compactMap { resolvePositiveIndex($0, total: candidateDays.count) })
                candidateDays = candidateDays.enumerated().compactMap { idx, dayNum in
                    allowedPositions.contains(idx + 1) ? dayNum : nil
                }
            }
            return candidateDays.contains(targetDayNum)

        case .yearly:
            let ay = calendar.component(.year, from: anchorDay)
            let ty = calendar.component(.year, from: targetDay)
            let yearDiff = ty - ay
            guard yearDiff >= 0, yearDiff % interval == 0 else { return false }

            if monthsOfYear.isEmpty && daysOfMonth.isEmpty && daysOfWeek.isEmpty && daysOfYear.isEmpty && weeksOfYear.isEmpty {
                return calendar.component(.month, from: targetDay) == calendar.component(.month, from: anchorDay)
                    && calendar.component(.day, from: targetDay) == calendar.component(.day, from: anchorDay)
            }

            let tm = calendar.component(.month, from: targetDay)
            if !monthsOfYear.isEmpty, !monthsOfYear.contains(tm) { return false }

            if !daysOfYear.isEmpty {
                guard let doy = calendar.ordinality(of: .day, in: .year, for: targetDay),
                      let yearDays = calendar.range(of: .day, in: .year, for: targetDay)?.count else { return false }
                let allowed = Set(daysOfYear.compactMap { resolvePositiveIndex($0, total: yearDays) })
                if !allowed.contains(doy) { return false }
            }

            if !weeksOfYear.isEmpty {
                var weekCal = calendar
                if (1...7).contains(rule.firstDayOfTheWeek) {
                    weekCal.firstWeekday = rule.firstDayOfTheWeek
                }
                let woy = weekCal.component(.weekOfYear, from: targetDay)
                let totalWeeks = weekCal.range(of: .weekOfYear, in: .yearForWeekOfYear, for: targetDay)?.count ?? 52
                let allowed = Set(weeksOfYear.compactMap { resolvePositiveIndex($0, total: totalWeeks) })
                if !allowed.contains(woy) { return false }
            }

            if !daysOfMonth.isEmpty {
                if !matchesDaysOfMonth(targetDay, daysOfMonth: daysOfMonth, calendar: calendar) { return false }
            } else if daysOfWeek.isEmpty && daysOfYear.isEmpty && weeksOfYear.isEmpty && !monthsOfYear.isEmpty {
                if calendar.component(.day, from: targetDay) != calendar.component(.day, from: anchorDay) { return false }
            }

            if !daysOfWeek.isEmpty {
                let targetWd = calendar.component(.weekday, from: targetDay)
                let dayNum = calendar.component(.day, from: targetDay)
                let monthDays = calendar.range(of: .day, in: .month, for: targetDay)?.count ?? 31
                let matched = daysOfWeek.contains { ruleDay in
                    guard ruleDay.dayOfTheWeek.rawValue == targetWd else { return false }
                    if ruleDay.weekNumber == 0 { return true }
                    if !monthsOfYear.isEmpty {
                        let nthFromStart = ((dayNum - 1) / 7) + 1
                        let nthFromEnd = -(((monthDays - dayNum) / 7) + 1)
                        return ruleDay.weekNumber > 0 ? (nthFromStart == ruleDay.weekNumber) : (nthFromEnd == ruleDay.weekNumber)
                    } else {
                        guard let doy = calendar.ordinality(of: .day, in: .year, for: targetDay),
                              let yearDays = calendar.range(of: .day, in: .year, for: targetDay)?.count else { return false }
                        let nthFromStart = ((doy - 1) / 7) + 1
                        let nthFromEnd = -(((yearDays - doy) / 7) + 1)
                        return ruleDay.weekNumber > 0 ? (nthFromStart == ruleDay.weekNumber) : (nthFromEnd == ruleDay.weekNumber)
                    }
                }
                if !matched { return false }
            }

            return true

        @unknown default:
            return false
        }
    }

    private static func startOfWeek(for date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let wd = calendar.component(.weekday, from: day)
        let offset = (wd - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: day) ?? day
    }

    private static func resolvePositiveIndex(_ raw: Int, total: Int) -> Int? {
        guard total > 0 else { return nil }
        if raw > 0 {
            return raw <= total ? raw : nil
        }
        if raw < 0 {
            let resolved = total + 1 + raw
            return (1...total).contains(resolved) ? resolved : nil
        }
        return nil
    }

    private static func matchesDaysOfMonth(_ targetDay: Date, daysOfMonth: [Int], calendar: Calendar) -> Bool {
        let total = calendar.range(of: .day, in: .month, for: targetDay)?.count ?? 31
        let dayNum = calendar.component(.day, from: targetDay)
        let allowed = Set(daysOfMonth.compactMap { resolvePositiveIndex($0, total: total) })
        return allowed.contains(dayNum)
    }

    private static func matchesSetPositions(
        _ targetDay: Date,
        candidates: [Date],
        setPositions: [Int],
        calendar: Calendar
    ) -> Bool {
        let allowed = Set(setPositions.compactMap { resolvePositiveIndex($0, total: candidates.count) })
        for (idx, candidate) in candidates.enumerated() where allowed.contains(idx + 1) {
            if calendar.isDate(candidate, inSameDayAs: targetDay) {
                return true
            }
        }
        return false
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

    /// 切换完成状态,写回系统提醒事项；若为往日未结清但命中今天的重复提醒，先推至今天再标为完成，避免回弹到往日积压队列
    static func setCompleted(itemID: String, completed: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let status = EKEventStore.authorizationStatus(for: .reminder)
            guard status == .fullAccess else { return }
            guard let reminder = store.calendarItem(withIdentifier: itemID) as? EKReminder else { return }

            if completed, !reminder.isCompleted,
               let rules = reminder.recurrenceRules, !rules.isEmpty {
                let calendar = RecurrenceEvaluator.gregorianCalendar
                let now = Date()
                let dayStart = calendar.startOfDay(for: now)
                if let originalDue = resolveDueDate(for: reminder, calendar: calendar),
                   originalDue < dayStart,
                   RecurrenceEvaluator.occursOnDay(dayStart, anchorDueDate: originalDue, rules: rules, calendar: calendar) {
                    advanceRecurringReminderToToday(
                        reminder,
                        originalDue: originalDue,
                        dayStart: dayStart,
                        rules: rules,
                        calendar: calendar
                    )
                    try store.save(reminder, commit: true)
                    if let refreshed = store.calendarItem(withIdentifier: itemID) as? EKReminder {
                        refreshed.isCompleted = true
                        try store.save(refreshed, commit: true)
                        return
                    }
                }
            }

            reminder.isCompleted = completed
            try store.save(reminder, commit: true)
        }.value
    }

    /// 创建一条系统「提醒事项」（供今日待办快捷新建与复诊/疫苗/驱虫联动）
    static func createReminder(
        title: String,
        notes: String? = nil,
        dueDate: Date,
        hasDueTime: Bool = false,
        listID: String? = nil,
        repeatOption: ReminderRepeatOption = .none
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

            if let rule = repeatOption.makeRule() {
                reminder.addRecurrenceRule(rule)
            }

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
            .filter { !EventKitWidgetBridge.isInternalSyncCalendar(title: $0.title) }
            .map { ($0.calendarIdentifier, $0.title.isEmpty ? "未命名分类" : $0.title) }
    }

    static func reminderListOptions() -> [ReminderListOption] {
        let store = EKEventStore()
        return store.calendars(for: .reminder)
            .filter { !EventKitWidgetBridge.isInternalSyncCalendar(title: $0.title) }
            .map { cal in
                ReminderListOption(
                    id: cal.calendarIdentifier,
                    name: cal.title.isEmpty ? "未命名分类" : cal.title,
                    colorHex: cal.cgColor?.srgbHex ?? "#2563EB"
                )
            }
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
    /// 待办 = 截止日期在今天，或往日未结清但按重复规则(如每天/工作日/每N天)应出现在今天的重复事项；
    /// 非重复的往日逾期事项不计入当天；已完成 = 今天内完成的。
    /// - Parameters:
    ///   - listID: 传 nil 汇总全部分类
    ///   - includeEmpty: true 时保留没有今天条目的分类(小组件需要展示空态)
    static func fetchTodayGroups(listID: String? = nil, includeEmpty: Bool = false) async throws -> [ReminderGroup] {
        let status = authorizationStatus
        guard status == .fullAccess || status == .writeOnly else { return [] }

        let store = EKEventStore()
        let calendars = store.calendars(for: .reminder)
            .filter { !EventKitWidgetBridge.isInternalSyncCalendar(title: $0.title) }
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

        let calendar = RecurrenceEvaluator.gregorianCalendar
        let now = Date()
        let dayStart = calendar.startOfDay(for: now)

        let metaByList = Dictionary(uniqueKeysWithValues: calendars.map { cal in
            let title = cal.title.isEmpty ? "未命名分类" : cal.title
            let hex = cal.cgColor?.srgbHex ?? "#2563EB"
            return (cal.calendarIdentifier, (title: title, hex: hex))
        })

        struct Bucket {
            var pending: [(order: Int, item: ReminderItem)] = []
            var completed: [(when: Date, order: Int, item: ReminderItem)] = []
        }
        var byList: [String: Bucket] = [:]

        for (index, reminder) in reminders.enumerated() {
            if EventKitWidgetBridge.isInternalSyncReminder(title: reminder.title, notes: reminder.notes) {
                continue
            }
            let hasDueTime = reminder.dueDateComponents?.hour != nil
            let rawDueDate = resolveDueDate(for: reminder, calendar: calendar)
            let list = reminder.calendar?.calendarIdentifier ?? ""
            let meta = metaByList[list] ?? (title: "未命名分类", hex: "#2563EB")
            let cleanNotes = reminder.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = (cleanNotes?.isEmpty == false) ? cleanNotes : nil
            let recurrenceLabel = RecurrenceEvaluator.summaryLabel(for: reminder.recurrenceRules)

            if reminder.isCompleted {
                guard let when = reminder.completionDate ?? rawDueDate,
                      calendar.isDate(when, inSameDayAs: now) else { continue }
                let item = ReminderItem(
                    itemID: reminder.calendarItemIdentifier,
                    title: reminder.title ?? "",
                    dueDate: rawDueDate,
                    hasDueTime: hasDueTime,
                    isOverdue: false,
                    listID: list,
                    listName: meta.title,
                    colorHex: meta.hex,
                    notes: notes,
                    recurrenceLabel: recurrenceLabel,
                    isProjectedRecurring: false,
                    originalDueDate: rawDueDate
                )
                byList[list, default: Bucket()].completed.append((when: when, order: index, item: item))
                continue
            }

            guard let due = rawDueDate else { continue }

            let effectiveDueDate: Date
            let isProjectedRecurring: Bool

            if calendar.isDate(due, inSameDayAs: now) {
                effectiveDueDate = due
                isProjectedRecurring = false
            } else if due < dayStart,
                      let rules = reminder.recurrenceRules, !rules.isEmpty,
                      RecurrenceEvaluator.occursOnDay(dayStart, anchorDueDate: due, rules: rules, calendar: calendar) {
                if hasDueTime {
                    let timeComps = calendar.dateComponents([.hour, .minute, .second], from: due)
                    effectiveDueDate = calendar.date(
                        bySettingHour: timeComps.hour ?? 0,
                        minute: timeComps.minute ?? 0,
                        second: timeComps.second ?? 0,
                        of: dayStart
                    ) ?? dayStart
                } else {
                    effectiveDueDate = dayStart
                }
                isProjectedRecurring = true
            } else {
                continue
            }

            let overdue = hasDueTime && (effectiveDueDate < now)
            let item = ReminderItem(
                itemID: reminder.calendarItemIdentifier,
                title: reminder.title ?? "",
                dueDate: effectiveDueDate,
                hasDueTime: hasDueTime,
                isOverdue: overdue,
                listID: list,
                listName: meta.title,
                colorHex: meta.hex,
                notes: notes,
                recurrenceLabel: recurrenceLabel,
                isProjectedRecurring: isProjectedRecurring,
                originalDueDate: due
            )
            byList[list, default: Bucket()].pending.append((order: index, item: item))
        }

        return calendars.compactMap { ekCalendar in
            let id = ekCalendar.calendarIdentifier
            let meta = metaByList[id] ?? (title: "未命名分类", hex: "#2563EB")
            let color = Color(hex: meta.hex)
            if let bucket = byList[id] {
                let pending = sortPendingEntries(bucket.pending)
                let completed = bucket.completed.sorted {
                    if $0.when != $1.when { return $0.when < $1.when }
                    return $0.order < $1.order
                }.map(\.item)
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
        let mergedPending = sortPendingEntries(
            groups.flatMap(\.pending).enumerated().map { (order: $0.offset, item: $0.element) }
        )
        let mergedCompleted = groups.flatMap(\.completed)
        return TodaySummary(
            listName: "全部",
            listColor: AppTheme.brand,
            pending: mergedPending,
            completed: mergedCompleted,
            groups: groups)
    }

    private static func sortPendingEntries(_ entries: [(order: Int, item: ReminderItem)]) -> [ReminderItem] {
        entries.sorted { lhs, rhs in
            if lhs.item.hasDueTime != rhs.item.hasDueTime {
                return lhs.item.hasDueTime
            }
            if lhs.item.hasDueTime, let lDate = lhs.item.dueDate, let rDate = rhs.item.dueDate, lDate != rDate {
                return lDate < rDate
            }
            return lhs.order < rhs.order
        }.map(\.item)
    }

    private static func resolveDueDate(for reminder: EKReminder, calendar: Calendar) -> Date? {
        guard let comps = reminder.dueDateComponents else { return nil }
        if comps.hour == nil, let year = comps.year, let month = comps.month, let day = comps.day {
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        return comps.date ?? calendar.date(from: comps)
    }

    private static func resolveDate(from comps: DateComponents, calendar: Calendar) -> Date? {
        if comps.hour == nil, let year = comps.year, let month = comps.month, let day = comps.day {
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        return comps.date ?? calendar.date(from: comps)
    }

    private static func advanceRecurringReminderToToday(
        _ reminder: EKReminder,
        originalDue: Date,
        dayStart: Date,
        rules: [EKRecurrenceRule],
        calendar: Calendar
    ) {
        let originalDay = calendar.startOfDay(for: originalDue)
        let dayDelta = calendar.dateComponents([.day], from: originalDay, to: dayStart).day ?? 0
        guard dayDelta > 0 else { return }

        let todayComps = calendar.dateComponents([.year, .month, .day], from: dayStart)
        var newDue = reminder.dueDateComponents ?? DateComponents()
        newDue.year = todayComps.year
        newDue.month = todayComps.month
        newDue.day = todayComps.day
        reminder.dueDateComponents = newDue

        if var startComps = reminder.startDateComponents,
           let startDate = resolveDate(from: startComps, calendar: calendar),
           let shiftedStart = calendar.date(byAdding: .day, value: dayDelta, to: startDate) {
            let shiftedComps = calendar.dateComponents([.year, .month, .day], from: shiftedStart)
            startComps.year = shiftedComps.year
            startComps.month = shiftedComps.month
            startComps.day = shiftedComps.day
            reminder.startDateComponents = startComps
        }

        if let alarms = reminder.alarms, !alarms.isEmpty {
            for alarm in alarms {
                if let absDate = alarm.absoluteDate, absDate < dayStart,
                   let shifted = calendar.date(byAdding: .day, value: dayDelta, to: absDate) {
                    reminder.removeAlarm(alarm)
                    reminder.addAlarm(EKAlarm(absoluteDate: shifted))
                }
            }
        }

        if rules.contains(where: { ($0.recurrenceEnd?.occurrenceCount ?? 0) > 0 }),
           let yesterday = calendar.date(byAdding: .day, value: -1, to: dayStart),
           yesterday >= originalDay {
            let updatedRules: [EKRecurrenceRule] = rules.map { rule in
                guard let count = rule.recurrenceEnd?.occurrenceCount, count > 0 else { return rule }
                let missed = RecurrenceEvaluator.countOccurrences(
                    from: originalDay,
                    through: yesterday,
                    rule: rule,
                    limit: count,
                    calendar: calendar
                )
                let remaining = max(1, count - missed)
                return EKRecurrenceRule(
                    recurrenceWith: rule.frequency,
                    interval: rule.interval,
                    daysOfTheWeek: rule.daysOfTheWeek,
                    daysOfTheMonth: rule.daysOfTheMonth,
                    monthsOfTheYear: rule.monthsOfTheYear,
                    weeksOfTheYear: rule.weeksOfTheYear,
                    daysOfTheYear: rule.daysOfTheYear,
                    setPositions: rule.setPositions,
                    end: EKRecurrenceEnd(occurrenceCount: remaining)
                )
            }
            reminder.recurrenceRules = updatedRules
        }
    }
}
