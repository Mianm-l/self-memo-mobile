import AppIntents
import WidgetKit

/// 供系统「快捷指令」App、操作按钮或锁屏控制按钮调用:拉起或更新锁屏实时活动
struct StartLiveActivityShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "挂起锁屏待办实时活动"
    static let description = IntentDescription("启动或更新锁屏实时活动卡片,可在锁屏直接点击勾选待办")
    /// ActivityKit 请求新实时活动必须在前台触发,设为 true 避免报 Target is not foreground
    static let openAppWhenRun: Bool = true

    @Parameter(title: "分类名称(留空为全部)")
    var listName: String?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let listID = RemindersStore.reminderListID(named: listName)
        _ = try await MemoLiveActivityManager.startOrRefresh(listID: listID)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// 后台静默刷新已存在的锁屏实时活动与小组件(不打开 App)
struct RefreshLiveActivityShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "刷新锁屏待办实时活动"
    static let description = IntentDescription("从系统提醒事项同步最新状态到已挂起的实时活动和小组件")
    static let openAppWhenRun: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        await MemoLiveActivityManager.refreshAll()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

/// 后台关闭当前锁屏实时活动
struct EndLiveActivityShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "关闭锁屏待办实时活动"
    static let description = IntentDescription("结束当前挂在锁屏与灵动岛上的待办实时活动")
    static let openAppWhenRun: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        await MemoLiveActivityManager.endAll()
        return .result()
    }
}

struct MemoAppShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartLiveActivityShortcutIntent(),
            phrases: [
                "用\(.applicationName)挂起锁屏待办",
                "\(.applicationName)锁屏待办"
            ],
            shortTitle: "挂起锁屏待办",
            systemImageName: "checklist"
        )
        AppShortcut(
            intent: RefreshLiveActivityShortcutIntent(),
            phrases: [
                "用\(.applicationName)刷新锁屏待办"
            ],
            shortTitle: "刷新锁屏待办",
            systemImageName: "arrow.clockwise"
        )
        AppShortcut(
            intent: EndLiveActivityShortcutIntent(),
            phrases: [
                "用\(.applicationName)关闭锁屏待办"
            ],
            shortTitle: "关闭锁屏待办",
            systemImageName: "xmark.circle"
        )
    }
}
