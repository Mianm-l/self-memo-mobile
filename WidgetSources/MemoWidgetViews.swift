import SwiftUI
import WidgetKit

struct MemoWidgetView: View {
    let entry: MemoEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        widgetContent
        .containerBackground(for: .widget) {
            if family == .accessoryRectangular {
                Color.clear
            } else if entry.style == .transparent {
                Color.clear
            } else {
                Color(uiColor: .systemBackground)
            }
        }
        .widgetURL(URL(string: "reminders://"))
    }

    /// 超大/大号组件仅在已授权且有内容时使用专属布局,其余回退通用布局
    private var isRenderable: Bool {
        !entry.needsAuth && !(entry.pending.isEmpty && entry.completed.isEmpty)
    }

    @ViewBuilder
    private var widgetContent: some View {
        if family == .accessoryRectangular {
            lockScreenView
        } else if family == .systemExtraLarge && isRenderable {
            extraLargeView
        } else if #available(iOS 27.0, *), family == .systemExtraLargePortrait, isRenderable {
            singleColumnView(maxRows: 16)
        } else if family == .systemLarge && isRenderable {
            singleColumnView(maxRows: 10)
        } else {
            homeScreenView
        }
    }

    /// @Parameter 参数需默认构造后逐个赋值
    private func toggleIntent(_ item: ReminderItem, completed: Bool) -> ToggleReminderIntent {
        let intent = ToggleReminderIntent()
        intent.itemID = item.itemID
        intent.setCompleted = completed
        return intent
    }

    @ViewBuilder
    private var headerView: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(entry.listColor)
                .frame(width: 10, height: 10)
            Text(entry.listName)
                .font(.system(size: 14))
                .lineLimit(1)
            Spacer()
            if !entry.pending.isEmpty {
                Text("\(entry.pending.count)")
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(.blue, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private func columnHeader(_ title: String, count: Int, icon: String, tint: Color) -> some View {
        Label("\(title) \(count)", systemImage: icon)
            .font(.system(size: 14))
            .foregroundStyle(tint)
    }

    /// 小/中尺寸:紧凑单列
    @ViewBuilder
    private var homeScreenView: some View {
        if entry.needsAuth {
            VStack(spacing: 6) {
                Image(systemName: "lock.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                Text("打开随手备忘\n授权提醒事项")
                    .font(.system(size: 12))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entry.pending.isEmpty && entry.completed.isEmpty {
            VStack(spacing: 4) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(.green)
                Text("今天没有待办")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                headerView
                let shownPending = Array(entry.pending.prefix(maxRows))
                ForEach(shownPending, id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: true)) {
                        TodoRowView(
                            title: item.title,
                            done: false,
                            compact: true,
                            circleColor: entry.isAllLists ? item.color : entry.listColor)
                    }
                    .buttonStyle(.plain)
                }
                let remainingSlots = maxRows - shownPending.count
                if remainingSlots > 0 {
                    ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: false)) {
                            TodoRowView(title: item.title, done: true, compact: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                let total = entry.pending.count + entry.completed.count
                if total > maxRows {
                    Text("还有 \(total - maxRows) 项")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// 大号/特大竖版:舒适单列
    private func singleColumnView(maxRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            headerView
            Divider()
            let shownPending = Array(entry.pending.prefix(maxRows))
            ForEach(shownPending, id: \.itemID) { item in
                Button(intent: toggleIntent(item, completed: true)) {
                    TodoRowView(
                        title: item.title,
                        done: false,
                        circleColor: entry.isAllLists ? item.color : entry.listColor)
                }
                .buttonStyle(.plain)
            }
            let remainingSlots = maxRows - shownPending.count
            if remainingSlots > 0 {
                ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: false)) {
                        TodoRowView(title: item.title, done: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            let total = entry.pending.count + entry.completed.count
            if total > maxRows {
                Text("还有 \(total - maxRows) 项")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 超大:通栏双列,左待办右已完成,大字号排版
    private var extraLargeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerView
            Divider()
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    columnHeader("待办", count: entry.pending.count, icon: "circle", tint: entry.listColor)
                    let shownPending = Array(entry.pending.prefix(8))
                    ForEach(shownPending, id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: true)) {
                            TodoRowView(
                                title: item.title,
                                done: false,
                                circleColor: entry.isAllLists ? item.color : entry.listColor)
                        }
                        .buttonStyle(.plain)
                    }
                    if shownPending.isEmpty {
                        Text("待办已清空")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 12) {
                    columnHeader("已完成", count: entry.completed.count, icon: "checkmark.circle.fill", tint: .secondary)
                    let shownCompleted = Array(entry.completed.prefix(8))
                    ForEach(shownCompleted, id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: false)) {
                            TodoRowView(title: item.title, done: true)
                        }
                        .buttonStyle(.plain)
                    }
                    if shownCompleted.isEmpty {
                        Text("暂无已完成")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var maxRows: Int {
        switch family {
        case .systemLarge: return 10
        case .systemMedium: return 8
        case .accessoryRectangular: return 2
        default: return 4
        }
    }

    @ViewBuilder
    private var lockScreenView: some View {
        if entry.needsAuth {
            VStack(alignment: .leading, spacing: 2) {
                Text("随手备忘")
                    .font(.system(size: 12))
                Text("打开 App 授权提醒事项")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else if entry.pending.isEmpty && entry.completed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.listName)
                    .font(.system(size: 12))
                Label("今天没有待办", systemImage: "checkmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(entry.listName)
                        .font(.system(size: 12))
                        .lineLimit(1)
                    Spacer()
                    Text(entry.pending.isEmpty ? "已清空" : "\(entry.pending.count)待办")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                let shownPending = Array(entry.pending.prefix(maxRows))
                ForEach(shownPending, id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: true)) {
                        TodoRowView(title: item.title, done: false, lockScreen: true)
                    }
                    .buttonStyle(.plain)
                }
                let remainingSlots = maxRows - shownPending.count
                if remainingSlots > 0 {
                    ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: false)) {
                            TodoRowView(title: item.title, done: true, lockScreen: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
