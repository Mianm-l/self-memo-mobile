import AppIntents
import WidgetKit

/// 小组件里点击待办行:直接写回系统提醒事项并刷新时间线
struct ToggleReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "切换待办完成状态"

    @Parameter(title: "条目ID")
    var itemID: String?

    @Parameter(title: "目标状态")
    var setCompleted: Bool?

    func perform() async throws -> some IntentResult {
        guard let itemID, let setCompleted else { return .result() }
        try await RemindersStore.setCompleted(itemID: itemID, completed: setCompleted)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
