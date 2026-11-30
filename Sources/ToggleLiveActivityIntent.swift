import ActivityKit
import AppIntents
import WidgetKit

/// 锁屏实时活动卡片内的待办勾选按钮(运行于主 App 进程,同时同步小组件)
struct ToggleLiveActivityReminderIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "在实时活动中切换待办状态"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "条目ID")
    var itemID: String?

    @Parameter(title: "目标状态")
    var setCompleted: Bool?

    init() {}

    func perform() async throws -> some IntentResult {
        guard let itemID, let setCompleted else { return .result() }
        try await RemindersStore.setCompleted(itemID: itemID, completed: setCompleted)
        await MemoLiveActivityManager.refreshAll()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// 锁屏实时活动卡片右上角手动刷新按钮
struct RefreshLiveActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "刷新实时活动"
    static var isDiscoverable: Bool { false }

    init() {}

    func perform() async throws -> some IntentResult {
        await MemoLiveActivityManager.refreshAll()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
