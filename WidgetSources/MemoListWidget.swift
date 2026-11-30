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
    let needsAuth: Bool
    let style: WidgetBackgroundStyle

    static func sample(family: WidgetFamily) -> MemoEntry {
        .init(
            date: .now,
            listName: "工作",
            listColor: .blue,
            isAllLists: false,
            pending: [
                ReminderItem(itemID: "sample-pending-1", title: "回复邮件", dueDate: nil),
                ReminderItem(itemID: "sample-pending-2", title: "准备周报", dueDate: nil),
            ],
            completed: [ReminderItem(itemID: "sample-completed-1", title: "晨会", dueDate: nil)],
            needsAuth: false,
            style: .card)
    }
}

struct MemoProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MemoEntry {
        .sample(family: context.family)
    }

    func snapshot(for configuration: PickReminderList, in context: Context) async -> MemoEntry {
        await current(configuration: configuration)
    }

    func timeline(for configuration: PickReminderList, in context: Context) async -> Timeline<MemoEntry> {
        let entry = await current(configuration: configuration)
        let refresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        return Timeline(entries: [entry], policy: .after(refresh))
    }

    private func current(configuration: PickReminderList) async -> MemoEntry {
        let isAllLists = configuration.list == nil
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: .blue,
                isAllLists: isAllLists,
                pending: [], completed: [],
                needsAuth: true,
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
                needsAuth: false,
                style: configuration.style)
        } catch {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: .blue,
                isAllLists: isAllLists,
                pending: [], completed: [],
                needsAuth: false,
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
        // 允许系统在透明(Clear)外观下剥掉组件背景,套用 Liquid Glass 材质
        .containerBackgroundRemovable(true)
    }
}
