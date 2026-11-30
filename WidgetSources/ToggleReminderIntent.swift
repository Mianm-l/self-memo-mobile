import AppIntents
import WidgetKit

/// 小组件里点击待办行:直接写回系统提醒事项并刷新小组件与实时活动
struct ToggleReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "切换待办完成状态"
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
