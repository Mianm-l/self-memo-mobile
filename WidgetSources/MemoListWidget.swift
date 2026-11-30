import WidgetKit
import SwiftUI
import AppIntents

struct MemoEntry: TimelineEntry {
    let date: Date
    let listName: String
    let listColor: Color
    let pending: [ReminderItem]
    let completed: [ReminderItem]
    let needsAuth: Bool
    let style: WidgetBackgroundStyle

    static func sample(family: WidgetFamily) -> MemoEntry {
        .init(
            date: .now,
            listName: "工作",
            listColor: .blue,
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
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: .blue,
                pending: [], completed: [],
                needsAuth: true,
                style: configuration.style)
        }
        do {
            let groups = try await RemindersStore.fetchTodayGroups(
                listID: configuration.list?.id, includeEmpty: true)
            let group = groups.first ?? ReminderGroup(
                listName: configuration.list?.name ?? "全部",
                listID: "", color: .blue, pending: [], completed: [])
            return .init(
                date: .now,
                listName: group.listName,
                listColor: group.color,
                pending: group.pending,
                completed: group.completed,
                needsAuth: false,
                style: configuration.style)
        } catch {
            return .init(
                date: .now,
                listName: configuration.list?.name ?? "全部",
                listColor: .blue,
                pending: [], completed: [],
                needsAuth: false,
                style: configuration.style)
        }
    }
}

struct MemoListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "MemoListWidget", intent: PickReminderList.self, provider: MemoProvider()) { entry in
            MemoWidgetView(entry: entry)
        }
        .configurationDisplayName("今日待办")
        .description("显示提醒事项里当天的待办和已完成,可按分类分别添加小组件")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
