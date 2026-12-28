import EventKit
import Foundation
import UIKit
import WidgetKit

/// 无 App Group（如免费 Apple ID 侧载）时小组件无法读取数据的细分原因
enum WidgetBridgeUnavailableReason: Equatable {
    case none
    case needsRemindersPermission
    case awaitingInitialSync
}

/// 免费 Apple ID 侧载无 App Group 权限时，借道系统「提醒事项（EventKit）」在主 App 与小组件扩展之间同步快照。
///
/// 工作原则：
/// - 仅在 `TransparentBackgroundStore.isAppGroupAvailable == false` 时启用；付费/TestFlight 包完全不触碰此通道。
/// - 使用独立列表（正式版「随手备忘同步」、测试版「随手备忘同步(测试)」），条目一律标记为已完成、无截止日期、无提醒闹钟、
///   完成日期设为 2001-01-01，确保不出现红点、不弹窗、不进入「今天/计划/全部未完成」，且 `RemindersStore` 会自动屏蔽该列表。
/// - 主 App 写 `[Snapshot]`，小组件快捷记一笔追加到 `[PendingLogs]`，互不覆盖；主 App 回到前台时按 ID 消费并合回主库。
enum EventKitWidgetBridge {

    static var snapshotTitle: String {
        TransparentBackgroundStore.urlScheme == "mousememo"
            ? "MouseMemoWidgetSnapshot"
            : "MouseMemoWidgetSnapshot.test"
    }

    static var pendingLogsTitle: String {
        TransparentBackgroundStore.urlScheme == "mousememo"
            ? "MouseMemoWidgetPendingLogs"
            : "MouseMemoWidgetPendingLogs.test"
    }

    static let snapshotNotesPrefix = "MMWB1:"
    static let pendingLogsNotesPrefix = "MMPL1:"

    /// 供 RemindersStore 屏蔽的全部内部同步列表名称（覆盖正式版与测试版）
    static let syncCalendarTitles: Set<String> = [
        "随手备忘同步",
        "随手备忘同步(测试)"
    ]

    /// 供 RemindersStore 屏蔽的内部同步条目标题（覆盖正式版与测试版）
    static let internalReminderTitles: Set<String> = [
        "MouseMemoWidgetSnapshot",
        "MouseMemoWidgetPendingLogs",
        "MouseMemoWidgetSnapshot.test",
        "MouseMemoWidgetPendingLogs.test"
    ]

    /// 当前构建（正式版 / 测试版）对应的同步列表名
    static var syncCalendarTitle: String {
        TransparentBackgroundStore.urlScheme == "mousememo"
            ? "随手备忘同步"
            : "随手备忘同步(测试)"
    }

    /// 单条提醒备注的安全字符上限（zlib + Base64 之后），超出时自动收窄历史窗口
    static let maxNotesLength = 48_000

    /// 默认同步近 14 天记录（覆盖今日进食、近期食物排序与近 7 天遛狗日均）
    static let defaultWindowDays = 14

    /// 同步条目的固定完成时间（2001-01-01），避免出现在系统「已完成 → 今天」分组顶部
    private static let archivedCompletionDate = Date(timeIntervalSinceReferenceDate: 0)

    /// 串行协调器：避免短时间连续 save 并发写入 EventKit 产生重复条目，并合并排队中的多次推送
    private actor PushCoordinator {
        private var isRunning = false
        private var pendingPayload: BridgePayload?

        func enqueue(_ payload: BridgePayload) async -> Bool {
            pendingPayload = payload
            guard !isRunning else { return false }
            isRunning = true
            var pushedAny = false
            while let next = pendingPayload {
                pendingPayload = nil
                let ok = await EventKitWidgetBridge.performPushSnapshot(next)
                if ok { pushedAny = true }
            }
            isRunning = false
            return pushedAny
        }
    }

    private static let pushCoordinator = PushCoordinator()

    /// 同步快照结构（仅保留小组件所需窗口内的轻量数据）
    struct BridgePayload: Codable {
        var formatVersion: Int
        var updatedAt: Date
        var pets: [PetProfile]
        var foods: [FoodItem]
        var logs: [FeedingLogEntry]
        var selectedPetID: UUID?
        var walkSessions: [WalkSession]
        var restDayMarks: [RestDayMark]

        init(
            formatVersion: Int = 1,
            updatedAt: Date = Date(),
            pets: [PetProfile],
            foods: [FoodItem],
            logs: [FeedingLogEntry],
            selectedPetID: UUID?,
            walkSessions: [WalkSession],
            restDayMarks: [RestDayMark]
        ) {
            self.formatVersion = formatVersion
            self.updatedAt = updatedAt
            self.pets = pets
            self.foods = foods
            self.logs = logs
            self.selectedPetID = selectedPetID
            self.walkSessions = walkSessions
            self.restDayMarks = restDayMarks
        }
    }

    // MARK: - Authorization & Filtering Helpers

    static var isRemindersAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    static func isInternalSyncCalendar(title: String) -> Bool {
        syncCalendarTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isInternalSyncReminder(title: String?, notes: String?) -> Bool {
        if let title, internalReminderTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return true
        }
        if let notes {
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix(snapshotNotesPrefix) || trimmed.hasPrefix(pendingLogsNotesPrefix) {
                return true
            }
        }
        return false
    }

    // MARK: - Pure Encoding / Trimming / Merging Logic (Testable)

    /// 裁剪近 N 天窗口内的记录，构造轻量快照
    static func makeTrimmedPayload(
        pets: [PetProfile],
        foods: [FoodItem],
        logs: [FeedingLogEntry],
        selectedPetID: UUID?,
        walkSessions: [WalkSession],
        restDayMarks: [RestDayMark],
        now: Date = Date(),
        windowDays: Int = defaultWindowDays
    ) -> BridgePayload {
        let clampedDays = max(0, windowDays)
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -clampedDays, to: now) ?? now
        let cutoffKey = PetFeedingStore.dayKey(for: cutoffDate)

        let recentLogs = logs.filter { $0.dayKey >= cutoffKey }
        let recentWalks = walkSessions.filter { $0.dayKey >= cutoffKey }
        let recentRestMarks = restDayMarks.filter { $0.dayKey >= cutoffKey }

        return BridgePayload(
            formatVersion: 1,
            updatedAt: now,
            pets: pets,
            foods: foods,
            logs: recentLogs,
            selectedPetID: selectedPetID,
            walkSessions: recentWalks,
            restDayMarks: recentRestMarks
        )
    }

    /// 构造并按体积上限自动收窄窗口后编码为可写入 `EKReminder.notes` 的字符串
    static func encodeAdaptivePayload(
        pets: [PetProfile],
        foods: [FoodItem],
        logs: [FeedingLogEntry],
        selectedPetID: UUID?,
        walkSessions: [WalkSession],
        restDayMarks: [RestDayMark],
        now: Date = Date(),
        maxLength: Int = maxNotesLength
    ) -> String? {
        let windows = [defaultWindowDays, 7, 2, 0]
        var lastEncoded: String?
        for days in windows {
            let payload = makeTrimmedPayload(
                pets: pets,
                foods: foods,
                logs: logs,
                selectedPetID: selectedPetID,
                walkSessions: walkSessions,
                restDayMarks: restDayMarks,
                now: now,
                windowDays: days
            )
            if let encoded = encodePayload(payload) {
                lastEncoded = encoded
                if encoded.count <= maxLength {
                    return encoded
                }
            }
        }
        return lastEncoded
    }

    static func encodePayload(_ payload: BridgePayload) -> String? {
        guard let raw = try? JSONEncoder().encode(payload),
              let compressed = try? (raw as NSData).compressed(using: .zlib) as Data else {
            return nil
        }
        return snapshotNotesPrefix + compressed.base64EncodedString()
    }

    static func decodePayload(from notes: String?) -> BridgePayload? {
        guard let rawNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawNotes.hasPrefix(snapshotNotesPrefix) else {
            return nil
        }
        let b64 = String(rawNotes.dropFirst(snapshotNotesPrefix.count))
        guard let compressed = Data(base64Encoded: b64),
              let decompressed = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let payload = try? JSONDecoder().decode(BridgePayload.self, from: decompressed) else {
            return nil
        }
        return payload
    }

    static func encodePendingLogs(_ entries: [FeedingLogEntry]) -> String? {
        guard let raw = try? JSONEncoder().encode(entries),
              let compressed = try? (raw as NSData).compressed(using: .zlib) as Data else {
            return nil
        }
        return pendingLogsNotesPrefix + compressed.base64EncodedString()
    }

    static func decodePendingLogs(from notes: String?) -> [FeedingLogEntry]? {
        guard let rawNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines),
              rawNotes.hasPrefix(pendingLogsNotesPrefix) else {
            return nil
        }
        let b64 = String(rawNotes.dropFirst(pendingLogsNotesPrefix.count))
        guard let compressed = Data(base64Encoded: b64),
              let decompressed = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let entries = try? JSONDecoder().decode([FeedingLogEntry].self, from: decompressed) else {
            return nil
        }
        return entries
    }

    /// 按记录 ID 去重合并快照日志与小组件待合并日志
    static func mergeLogs(base: [FeedingLogEntry], pending: [FeedingLogEntry]) -> [FeedingLogEntry] {
        guard !pending.isEmpty else { return base }
        var seen = Set(base.map(\.id))
        var merged = base
        for entry in pending where seen.insert(entry.id).inserted {
            merged.append(entry)
        }
        return merged
    }

    /// 从待合并队列中精确移除已被主 App 消费的记录 ID
    static func remainingPendingLogs(current: [FeedingLogEntry], consumedIDs: Set<UUID>) -> [FeedingLogEntry] {
        guard !consumedIDs.isEmpty else { return current }
        return current.filter { !consumedIDs.contains($0.id) }
    }

    // MARK: - EventKit Read / Write

    /// 主 App 异步排队推送最新快照并在成功后刷新小组件时间线
    @discardableResult
    static func pushSnapshot(
        pets: [PetProfile],
        foods: [FoodItem],
        logs: [FeedingLogEntry],
        selectedPetID: UUID?,
        walkSessions: [WalkSession],
        restDayMarks: [RestDayMark],
        reloadWidgets: Bool = true
    ) async -> Bool {
        guard isRemindersAuthorized else { return false }
        let payload = makeTrimmedPayload(
            pets: pets,
            foods: foods,
            logs: logs,
            selectedPetID: selectedPetID,
            walkSessions: walkSessions,
            restDayMarks: restDayMarks
        )
        let pushed = await pushCoordinator.enqueue(payload)
        if pushed && reloadWidgets {
            WidgetCenter.shared.reloadTimelines(ofKind: "PetFeedingWidget")
            WidgetCenter.shared.reloadTimelines(ofKind: "WalkWidget")
        }
        return pushed
    }

    /// 供小组件读取最新快照（自动合并尚未被主 App 消费的快捷记一笔记录）
    static func loadSnapshot() async -> PetFeedingStore.WidgetSnapshot? {
        guard isRemindersAuthorized else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let reminders = await fetchSyncReminders(in: store)

            var latestPayload: BridgePayload?
            var pendingEntries: [FeedingLogEntry] = []

            for reminder in reminders {
                if reminder.title == snapshotTitle, let payload = decodePayload(from: reminder.notes) {
                    if latestPayload == nil || payload.updatedAt > latestPayload!.updatedAt {
                        latestPayload = payload
                    }
                } else if reminder.title == pendingLogsTitle, let pending = decodePendingLogs(from: reminder.notes) {
                    pendingEntries = mergeLogs(base: pendingEntries, pending: pending)
                }
            }

            guard let payload = latestPayload else { return nil }
            let mergedLogs = mergeLogs(base: payload.logs, pending: pendingEntries)
            return PetFeedingStore.WidgetSnapshot(
                pets: payload.pets,
                foods: payload.foods,
                logs: mergedLogs,
                selectedPetID: payload.selectedPetID,
                walkSessions: payload.walkSessions,
                restDayMarks: payload.restDayMarks
            )
        }.value
    }

    /// 供小组件「快捷记一笔」写入待合并记录，并立即刷新进食小组件
    @discardableResult
    static func appendPendingLogs(_ newEntries: [FeedingLogEntry]) async -> Bool {
        guard !newEntries.isEmpty, isRemindersAuthorized else { return false }
        let saved = await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            guard let calendar = resolveOrCreateSyncCalendar(in: store) else { return false }
            let reminders = await fetchSyncReminders(in: store, preferredCalendar: calendar)
            let pendingMatches = reminders.filter { $0.title == pendingLogsTitle }

            var existing: [FeedingLogEntry] = []
            for item in pendingMatches {
                if let decoded = decodePendingLogs(from: item.notes) {
                    existing = mergeLogs(base: existing, pending: decoded)
                }
            }

            let merged = mergeLogs(base: existing, pending: newEntries)
            guard let encoded = encodePendingLogs(merged) else { return false }

            let target = pendingMatches.first ?? EKReminder(eventStore: store)
            configureSyncReminder(target, calendar: calendar, title: pendingLogsTitle, notes: encoded)

            do {
                try store.save(target, commit: true)
                for extra in pendingMatches.dropFirst() {
                    try? store.remove(extra, commit: true)
                }
                return true
            } catch {
                return false
            }
        }.value

        if saved {
            WidgetCenter.shared.reloadTimelines(ofKind: "PetFeedingWidget")
        }
        return saved
    }

    /// 主 App 读取尚未消费的小组件快捷记一笔记录
    static func peekPendingLogs() async -> [FeedingLogEntry] {
        guard isRemindersAuthorized else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let reminders = await fetchSyncReminders(in: store)
            var result: [FeedingLogEntry] = []
            for reminder in reminders {
                if reminder.title == pendingLogsTitle, let decoded = decodePendingLogs(from: reminder.notes) {
                    result = mergeLogs(base: result, pending: decoded)
                }
            }
            return result
        }.value
    }

    /// 主 App 合并并落盘后，按已消费的 ID 精准清理待合并队列（不误删并发新记入的条目）
    static func removePendingLogs(consumedIDs: Set<UUID>) async {
        guard !consumedIDs.isEmpty, isRemindersAuthorized else { return }
        await Task.detached(priority: .userInitiated) {
            let store = EKEventStore()
            let reminders = await fetchSyncReminders(in: store)
            let pendingMatches = reminders.filter { $0.title == pendingLogsTitle }
            guard !pendingMatches.isEmpty else { return }

            var existing: [FeedingLogEntry] = []
            for item in pendingMatches {
                if let decoded = decodePendingLogs(from: item.notes) {
                    existing = mergeLogs(base: existing, pending: decoded)
                }
            }

            let remaining = remainingPendingLogs(current: existing, consumedIDs: consumedIDs)
            if remaining.isEmpty {
                for item in pendingMatches {
                    try? store.remove(item, commit: true)
                }
                return
            }

            guard let encoded = encodePendingLogs(remaining),
                  let primary = pendingMatches.first else {
                return
            }
            let targetCalendar = primary.calendar ?? resolveOrCreateSyncCalendar(in: store)
            if let targetCalendar {
                configureSyncReminder(primary, calendar: targetCalendar, title: pendingLogsTitle, notes: encoded)
                try? store.save(primary, commit: true)
                for extra in pendingMatches.dropFirst() {
                    try? store.remove(extra, commit: true)
                }
            }
        }.value
    }

    // MARK: - Internal EventKit Helpers

    private static func performPushSnapshot(_ payload: BridgePayload) async -> Bool {
        await Task.detached(priority: .utility) {
            guard let encoded = encodeAdaptivePayload(
                pets: payload.pets,
                foods: payload.foods,
                logs: payload.logs,
                selectedPetID: payload.selectedPetID,
                walkSessions: payload.walkSessions,
                restDayMarks: payload.restDayMarks,
                now: payload.updatedAt
            ) else {
                return false
            }

            let store = EKEventStore()
            guard let calendar = resolveOrCreateSyncCalendar(in: store) else { return false }
            let reminders = await fetchSyncReminders(in: store, preferredCalendar: calendar)
            let snapshotMatches = reminders.filter { $0.title == snapshotTitle }

            let target = snapshotMatches.first ?? EKReminder(eventStore: store)
            configureSyncReminder(target, calendar: calendar, title: snapshotTitle, notes: encoded)

            do {
                try store.save(target, commit: true)
                for extra in snapshotMatches.dropFirst() {
                    try? store.remove(extra, commit: true)
                }
                return true
            } catch {
                return false
            }
        }.value
    }

    private static func configureSyncReminder(
        _ reminder: EKReminder,
        calendar: EKCalendar,
        title: String,
        notes: String
    ) {
        reminder.calendar = calendar
        reminder.title = title
        reminder.notes = notes
        reminder.dueDateComponents = nil
        reminder.startDateComponents = nil
        if let alarms = reminder.alarms {
            for alarm in alarms {
                reminder.removeAlarm(alarm)
            }
        }
        reminder.isCompleted = true
        reminder.completionDate = archivedCompletionDate
    }

    private static func resolveOrCreateSyncCalendar(in store: EKEventStore) -> EKCalendar? {
        let targetTitle = syncCalendarTitle
        let existingCalendars = store.calendars(for: .reminder)
        if let matched = existingCalendars.first(where: {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == targetTitle
        }) {
            return matched
        }

        let source: EKSource? =
            store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first(where: { $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveContains("iCloud") })
            ?? store.sources.first(where: { $0.sourceType == .local })
            ?? existingCalendars.first?.source

        if let source {
            let newCalendar = EKCalendar(for: .reminder, eventStore: store)
            newCalendar.title = targetTitle
            newCalendar.source = source
            newCalendar.cgColor = UIColor.systemGray.cgColor
            do {
                try store.saveCalendar(newCalendar, commit: true)
                return newCalendar
            } catch {
                // 极少数受管环境禁止创建新列表，回退到默认提醒列表（条目带唯一前缀且已屏蔽）
            }
        }
        return store.defaultCalendarForNewReminders() ?? existingCalendars.first
    }

    private static func fetchSyncReminders(
        in store: EKEventStore,
        preferredCalendar: EKCalendar? = nil
    ) async -> [EKReminder] {
        let targetTitle = syncCalendarTitle
        let allCalendars = store.calendars(for: .reminder)
        var searchCalendars: [EKCalendar] = []

        if let preferredCalendar {
            searchCalendars.append(preferredCalendar)
        } else {
            let matched = allCalendars.filter {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == targetTitle
            }
            if !matched.isEmpty {
                searchCalendars = matched
            } else if let fallback = store.defaultCalendarForNewReminders() {
                searchCalendars = [fallback]
            } else {
                searchCalendars = allCalendars
            }
        }

        guard !searchCalendars.isEmpty else { return [] }
        let predicate = store.predicateForReminders(in: searchCalendars)
        let fetched: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }
        return fetched.filter { isInternalSyncReminder(title: $0.title, notes: $0.notes) }
    }
}
