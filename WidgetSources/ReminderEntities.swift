import AppIntents
import EventKit

struct ReminderListEntity: AppEntity {
    static let defaultQuery = ReminderListQuery()

    let id: String
    let name: String

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "提醒事项分类")
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct ReminderListQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ReminderListEntity] {
        try await fetchAll().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ReminderListEntity] {
        try await fetchAll().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [ReminderListEntity] {
        try await fetchAll()
    }

    private func fetchAll() async throws -> [ReminderListEntity] {
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else { return [] }
        return RemindersStore.reminderLists().map { ReminderListEntity(id: $0.id, name: $0.name) }
    }
}

/// 小组件背景样式:卡片(白底)/ 透明
enum WidgetBackgroundStyle: String, AppEnum, CaseIterable {
    case card
    case transparent

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "背景样式")
    static var caseDisplayRepresentations: [WidgetBackgroundStyle: DisplayRepresentation] = [
        .card: DisplayRepresentation(title: "卡片"),
        .transparent: DisplayRepresentation(title: "透明"),
    ]
}

/// 透明背景在桌面网格上的定位（默认跟随 App 内该尺寸当前选定位置）
enum WidgetTransparentPosition: String, AppEnum, CaseIterable {
    case auto
    case topLeft
    case topRight
    case middleLeft
    case middleRight
    case bottomLeft
    case bottomRight
    case top
    case middle
    case bottom
    case full

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "透明定位")
    static var caseDisplayRepresentations: [WidgetTransparentPosition: DisplayRepresentation] = [
        .auto: DisplayRepresentation(title: "跟随 App 定位"),
        .topLeft: DisplayRepresentation(title: "小 · 左上"),
        .topRight: DisplayRepresentation(title: "小 · 右上"),
        .middleLeft: DisplayRepresentation(title: "小 · 左中"),
        .middleRight: DisplayRepresentation(title: "小 · 右中"),
        .bottomLeft: DisplayRepresentation(title: "小 · 左下"),
        .bottomRight: DisplayRepresentation(title: "小 · 右下"),
        .top: DisplayRepresentation(title: "中/大 · 上"),
        .middle: DisplayRepresentation(title: "中 · 中"),
        .bottom: DisplayRepresentation(title: "中/大 · 下"),
        .full: DisplayRepresentation(title: "特大竖版 · 整页"),
    ]
}

struct PickReminderList: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "选择分类"
    static let description = IntentDescription("小组件显示哪个分类的今日待办,不选则显示全部")

    @Parameter(title: "分类")
    var list: ReminderListEntity?

    @Parameter(title: "背景样式", default: WidgetBackgroundStyle.card)
    var style: WidgetBackgroundStyle

    @Parameter(title: "透明定位", default: WidgetTransparentPosition.auto)
    var position: WidgetTransparentPosition
}
