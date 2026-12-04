import WidgetKit
import SwiftUI
import AppIntents

struct MemoEntry: TimelineEntry {
    let date: Date
    let listName: String
    let listColor: Color
    let isAllLists: Bool
    let pending: [ReminderItem]
    let completed: [ReminderItem]
    let groups: [ReminderGroup]
    let needsAuth: Bool
    /// 背景样式为透明时,展示用户配置的桌面截图切片
    let transparentSlice: UIImage?
    let style: WidgetBackgroundStyle

    static func sample(family: WidgetFamily) -> MemoEntry {
        let workPending = [
            ReminderItem(itemID: "sample-w1", title: "确认接口联调排期", dueDate: Date().addingTimeInterval(-1800), hasDueTime: true, isOverdue: true, listName: "工作", colorHex: "#2563EB"),
            ReminderItem(itemID: "sample-w2", title: "补充 1.3 更新日志", dueDate: Date().addingTimeInterval(3600), hasDueTime: true, isOverdue: false, listName: "工作", colorHex: "#2563EB"),
        ]
        let workDone = [
            ReminderItem(itemID: "sample-w3", title: "晨会同步本周进度", dueDate: nil, listName: "工作", colorHex: "#2563EB")
        ]
        let lifePending = [
            ReminderItem(itemID: "sample-l1", title: "下班顺路取丰巢快递", dueDate: Date().addingTimeInterval(7200), hasDueTime: true, isOverdue: false, listName: "生活", colorHex: "#10B981")
        ]
        let buyPending = [
            ReminderItem(itemID: "sample-b1", title: "买牛奶和全麦面包", dueDate: nil, listName: "采购", colorHex: "#F59E0B")
        ]
        let sampleGroups = [
            ReminderGroup(listName: "工作", listID: "g-work", color: Color(hex: "#2563EB"), colorHex: "#2563EB", pending: workPending, completed: workDone),
            ReminderGroup(listName: "生活", listID: "g-life", color: Color(hex: "#10B981"), colorHex: "#10B981", pending: lifePending, completed: []),
            ReminderGroup(listName: "采购", listID: "g-buy", color: Color(hex: "#F59E0B"), colorHex: "#F59E0B", pending: buyPending, completed: []),
        ]
        return .init(
            date: .now,
            listName: "全部",
            listColor: Color(hex: "#2563EB"),
            isAllLists: true,
            pending: workPending + lifePending + buyPending,
            completed: workDone,
            groups: sampleGroups,
            needsAuth: false,
            transparentSlice: nil,
            style: .card)
    }
}

struct MemoProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MemoEntry {
        .sample(family: context.family)
    }

    func snapshot(for configuration: PickReminderList, in context: Context) async -> MemoEntry {
        await current(configuration: configuration, family: context.family, displaySize: context.displaySize)
    }

    func timeline(for configuration: PickReminderList, in context: Context) async -> Timeline<MemoEntry> {
        let entry = await current(configuration: configuration, family: context.family, displaySize: context.displaySize)
        let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        return Timeline(entries: [entry], policy: .after(refresh))
    }

    private func current(configuration: PickReminderList, family: WidgetFamily, displaySize: CGSize) async -> MemoEntry {
        let isAllLists = configuration.list == nil
        TransparentBackgroundStore.recordDisplaySize(displaySize, family: family)
        let slice = configuration.style == .transparent
            ? TransparentBackgroundStore.load(family: family, positionKey: configuration.position.rawValue)
            : nil
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: Color(hex: "#2563EB"),
                isAllLists: isAllLists,
                pending: [], completed: [], groups: [],
                needsAuth: true,
                transparentSlice: slice,
                style: configuration.style)
        }
        do {
            let summary = try await RemindersStore.fetchTodaySummary(listID: configuration.list?.id)
            return .init(
                date: .now,
                listName: summary.listName,
                listColor: summary.listColor,
                isAllLists: isAllLists,
                pending: summary.pending,
                completed: summary.completed,
                groups: summary.groups,
                needsAuth: false,
                transparentSlice: slice,
                style: configuration.style)
        } catch {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: Color(hex: "#2563EB"),
                isAllLists: isAllLists,
                pending: [], completed: [], groups: [],
                needsAuth: false,
                transparentSlice: slice,
                style: configuration.style)
        }
    }
}

struct MemoListWidget: Widget {
    /// systemExtraLargePortrait 为 iOS 27.0+ 家族,低版本系统不声明
    private var supportedFamilies: [WidgetFamily] {
        var families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .accessoryRectangular]
        if #available(iOS 27.0, *) {
            families.append(.systemExtraLargePortrait)
        }
        return families
    }

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MemoListWidget", intent: PickReminderList.self, provider: MemoProvider()) { entry in
            MemoWidgetView(entry: entry)
        }
        .configurationDisplayName("今日待办")
        .description("显示提醒事项里当天的待办和已完成,可添加到桌面与锁屏并直接勾选")
        .supportedFamilies(supportedFamilies)
        .contentMarginsDisabled()
        // 允许系统在透明(Clear)外观下剥掉组件背景,套用 Liquid Glass 材质
        .containerBackgroundRemovable(true)
    }
}
