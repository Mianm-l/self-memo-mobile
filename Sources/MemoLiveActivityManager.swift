import ActivityKit
import Foundation

enum MemoLiveActivityManager {
    static let maxDisplayRows = 4
    private static let maxTitleLength = 60

    static var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    static var activeActivities: [Activity<MemoActivityAttributes>] {
        Activity<MemoActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
    }

    static var activeListInfo: (listID: String?, listName: String)? {
        guard let first = activeActivities.first else { return nil }
        return (first.attributes.listID, first.attributes.listName)
    }

    /// 启动或更新锁屏实时活动;同一时间保留一张卡片,避免灵动岛与锁屏重复堆叠
    @discardableResult
    static func startOrRefresh(listID: String? = nil) async throws -> Bool {
        guard areActivitiesEnabled else { return false }

        let (attributes, state) = try await buildPayload(listID: listID)
        let content = ActivityContent(state: state, staleDate: nextStaleDate())

        let existingList = activeActivities
        if let matched = existingList.first(where: { $0.attributes.listID == listID }) {
            for extra in existingList where extra.id != matched.id {
                await end(extra)
            }
            await matched.update(content)
            return true
        }

        for old in existingList {
            await end(old)
        }

        _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
        return true
    }

    /// 重新读取系统提醒事项并同步所有运行中的实时活动卡片
    static func refreshAll() async {
        for activity in activeActivities {
            guard let (_, state) = try? await buildPayload(listID: activity.attributes.listID) else {
                continue
            }
            let content = ActivityContent(state: state, staleDate: nextStaleDate())
            await activity.update(content)
        }
    }

    static func endAll() async {
        for activity in activeActivities {
            await end(activity)
        }
    }

    private static func end(_ activity: Activity<MemoActivityAttributes>) async {
        let finalContent = ActivityContent(state: activity.content.state, staleDate: .now)
        await activity.end(finalContent, dismissalPolicy: .immediate)
    }

    private static func nextStaleDate() -> Date {
        Date().addingTimeInterval(60 * 60 * 8)
    }

    private static func buildPayload(listID: String?) async throws -> (MemoActivityAttributes, MemoActivityAttributes.ContentState) {
        let summary = try await RemindersStore.fetchTodaySummary(listID: listID)
        let shownPending = summary.pending.prefix(maxDisplayRows).map {
            MemoActivityAttributes.TaskRow(
                itemID: $0.itemID,
                title: String($0.title.prefix(maxTitleLength)),
                done: false,
                colorHex: $0.colorHex,
                timeTag: $0.timeTag,
                isOverdue: $0.isOverdue)
        }
        let remaining = maxDisplayRows - shownPending.count
        let shownCompleted: [MemoActivityAttributes.TaskRow] = remaining > 0
            ? summary.completed.prefix(remaining).map {
                MemoActivityAttributes.TaskRow(
                    itemID: $0.itemID,
                    title: String($0.title.prefix(maxTitleLength)),
                    done: true,
                    colorHex: $0.colorHex,
                    timeTag: nil,
                    isOverdue: false)
            }
            : []

        let activeGroups = summary.groups.filter { !$0.pending.isEmpty || !$0.completed.isEmpty }
        let statSource = activeGroups.isEmpty ? summary.groups : activeGroups
        let stats = statSource.prefix(4).map {
            MemoActivityAttributes.CategoryStat(
                listID: $0.listID,
                name: $0.listName,
                colorHex: $0.colorHex,
                pendingCount: $0.pending.count)
        }

        let attributes = MemoActivityAttributes(listID: listID, listName: summary.listName)
        let state = MemoActivityAttributes.ContentState(
            rows: shownPending + shownCompleted,
            stats: stats,
            pendingCount: summary.pending.count,
            completedCount: summary.completed.count,
            updatedAt: Date())
        return (attributes, state)
    }
}
