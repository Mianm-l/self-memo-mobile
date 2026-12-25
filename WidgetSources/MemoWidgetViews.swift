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
                    // 壁纸切片上垫一层半透明系统底色：透明 / Liquid Glass 外观下仍保证文字与勾选态可读
                    Color.clear
                        .overlay {
                            if let slice = entry.transparentSlice {
                                Image(uiImage: slice)
                                    .resizable()
                                    .scaledToFill()
                            }
                        }
                        .overlay {
                            WidgetTheme.containerFill(isTransparent: true)
                        }
                        .clipped()
                } else {
                    AppTheme.cardBackground
                }
            }
            .widgetURL(URL(string: "reminders://"))
    }

    /// 大号/超大组件仅在已授权且有内容时使用专属布局,其余回退通用状态视图
    private var isRenderable: Bool {
        !entry.needsAuth && !(entry.pending.isEmpty && entry.completed.isEmpty)
    }

    private var isTransparent: Bool {
        entry.style == .transparent
    }

    private var innerCardColor: Color {
        WidgetTheme.innerFill(isTransparent: isTransparent)
    }

    private var trackColor: Color {
        WidgetTheme.track(isTransparent: isTransparent)
    }

    @ViewBuilder
    private var widgetContent: some View {
        if family == .accessoryRectangular {
            lockScreenView
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
        } else if family == .systemExtraLarge && isRenderable {
            extraLargeView
        } else if #available(iOS 27.0, *), family == .systemExtraLargePortrait, isRenderable {
            singleColumnView(maxRows: 16)
        } else if family == .systemLarge && isRenderable {
            singleColumnView(maxRows: 10)
        } else {
            homeScreenView
                .padding(12)
        }
    }

    /// @Parameter 参数需默认构造后逐个赋值
    private func toggleIntent(_ item: ReminderItem, completed: Bool) -> ToggleReminderIntent {
        let intent = ToggleReminderIntent()
        intent.itemID = item.itemID
        intent.setCompleted = completed
        return intent
    }

    private func completionProgress(pending: Int, completed: Int) -> Double {
        let total = pending + completed
        return total == 0 ? 1.0 : Double(completed) / Double(total)
    }

    @ViewBuilder
    private var headerView: some View {
        let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: entry.listColor)
        HStack(spacing: 6) {
            Circle()
                .fill(entry.listColor)
                .frame(width: 9, height: 9)
            Text(entry.listName)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer()
            WidgetCountBadge(text: "\(entry.pending.count)", color: accent)
        }
    }

    @ViewBuilder
    private func columnHeader(_ title: String, count: Int, icon: String, tint: Color) -> some View {
        Label("\(title) \(count)", systemImage: icon)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(tint)
    }

    // MARK: - 小号 & 中号 & 空态/未授权通用状态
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
            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(WidgetTheme.success)
                Text("今天没有待办")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if family == .systemMedium {
            mediumContent
        } else {
            smallContent
        }
    }

    /// 规格 ①：小号桌面小组件（4 行 + 胶囊进度条）
    private var smallContent: some View {
        let total = entry.pending.count + entry.completed.count
        let progress = completionProgress(pending: entry.pending.count, completed: entry.completed.count)
        let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: entry.listColor)
        let maxRows = 4
        let shownPending = Array(entry.pending.prefix(maxRows))
        let remainingSlots = maxRows - shownPending.count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(entry.listColor)
                    .frame(width: 8, height: 8)
                Text(entry.listName)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                Spacer()
                WidgetCountBadge(text: "\(entry.pending.count)", color: accent)
            }

            ForEach(shownPending, id: \.itemID) { item in
                Button(intent: toggleIntent(item, completed: true)) {
                    TodoRowView(
                        title: item.title,
                        done: false,
                        compact: true,
                        circleColor: entry.isAllLists ? item.readableColor : entry.listColor)
                }
                .buttonStyle(.plain)
            }

            if remainingSlots > 0 {
                ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: false)) {
                        TodoRowView(title: item.title, done: true, compact: true)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                WidgetProgressBar(progress: progress, tint: accent, track: trackColor, height: 4)
                Text("\(entry.completed.count)/\(total)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 规格 ②：中号桌面小组件（全部=三栏同屏；单分类=左进度环+右宽栏）
    @ViewBuilder
    private var mediumContent: some View {
        let columns = prioritizedColumns(limit: 3)
        if entry.isAllLists && columns.count >= 2 {
            mediumThreeColumnView(columns)
        } else {
            mediumFocusView
        }
    }

    private func prioritizedColumns(limit: Int) -> [ReminderGroup] {
        let nonEmpty = entry.groups.filter { !$0.pending.isEmpty || !$0.completed.isEmpty }
        let empty = entry.groups.filter { $0.pending.isEmpty && $0.completed.isEmpty }
        return Array((nonEmpty + empty).prefix(limit))
    }

    private func mediumThreeColumnView(_ columns: [ReminderGroup]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(columns, id: \.listID) { group in
                let maxColRows = 3
                let shownPending = Array(group.pending.prefix(maxColRows))
                let remaining = maxColRows - shownPending.count
                let badgeColor = WidgetTheme.todoAccent(pendingCount: group.pending.count, listColor: group.readableColor)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(group.readableColor)
                            .frame(width: 7, height: 7)
                        Text(group.listName)
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        WidgetCountBadge(
                            text: group.pending.isEmpty ? "✓" : "\(group.pending.count)",
                            color: badgeColor
                        )
                    }

                    if group.pending.isEmpty && group.completed.isEmpty {
                        Spacer(minLength: 0)
                        Text("已清空")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                        Spacer(minLength: 0)
                    } else {
                        ForEach(shownPending, id: \.itemID) { item in
                            Button(intent: toggleIntent(item, completed: true)) {
                                TodoRowView(
                                    title: item.title,
                                    done: false,
                                    compact: true,
                                    circleColor: group.readableColor)
                            }
                            .buttonStyle(.plain)
                        }
                        if remaining > 0 {
                            ForEach(group.completed.prefix(remaining), id: \.itemID) { item in
                                Button(intent: toggleIntent(item, completed: false)) {
                                    TodoRowView(title: item.title, done: true, compact: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(innerCardColor, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mediumFocusView: some View {
        let total = entry.pending.count + entry.completed.count
        let progress = completionProgress(pending: entry.pending.count, completed: entry.completed.count)
        let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: entry.listColor)
        let maxRows = 4
        let shownPending = Array(entry.pending.prefix(maxRows))
        let remainingSlots = maxRows - shownPending.count

        return HStack(spacing: 12) {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(entry.listColor)
                        .frame(width: 8, height: 8)
                    Text(entry.listName)
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)

                WidgetProgressRing(progress: progress, lineWidth: 5, tint: accent, track: trackColor) {
                    Text("\(entry.pending.count)")
                        .font(.system(size: 14, weight: .heavy, design: .serif).monospacedDigit())
                }
                .frame(width: 52, height: 52)

                Spacer(minLength: 0)

                Text("\(entry.completed.count)/\(total) 完成")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(10)
            .frame(width: 96)
            .frame(maxHeight: .infinity)
            .background(innerCardColor, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 9) {
                ForEach(shownPending, id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: true)) {
                        TodoRowView(
                            title: item.title,
                            done: false,
                            compact: true,
                            circleColor: entry.isAllLists ? item.readableColor : entry.listColor,
                            timeTag: item.timeTag,
                            isOverdue: item.isOverdue)
                    }
                    .buttonStyle(.plain)
                }
                if remainingSlots > 0 {
                    ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: false)) {
                            TodoRowView(title: item.title, done: true, compact: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
                Text(total > maxRows ? "还有 \(total - maxRows) 项" : "今日待办已完整展示")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 大号 / iOS 27 特大竖版 / 超大双列
    private func singleColumnView(maxRows: Int) -> some View {
        let total = entry.pending.count + entry.completed.count
        let progress = completionProgress(pending: entry.pending.count, completed: entry.completed.count)
        let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: entry.listColor)

        return VStack(alignment: .leading, spacing: 10) {
            headerView
            WidgetProgressBar(progress: progress, tint: accent, track: trackColor, height: 4)
            let shownPending = Array(entry.pending.prefix(maxRows))
            ForEach(shownPending, id: \.itemID) { item in
                Button(intent: toggleIntent(item, completed: true)) {
                    TodoRowView(
                        title: item.title,
                        done: false,
                        circleColor: entry.isAllLists ? item.readableColor : entry.listColor,
                        timeTag: item.timeTag,
                        isOverdue: item.isOverdue)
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
            Spacer(minLength: 0)
            if total > maxRows {
                Text("还有 \(total - maxRows) 项")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var extraLargeView: some View {
        let total = entry.pending.count + entry.completed.count
        let progress = completionProgress(pending: entry.pending.count, completed: entry.completed.count)
        let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: entry.listColor)

        return VStack(alignment: .leading, spacing: 12) {
            headerView
            WidgetProgressBar(progress: progress, tint: accent, track: trackColor, height: 4)
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 13) {
                    columnHeader("待办", count: entry.pending.count, icon: "circle", tint: entry.listColor)
                    let shownPending = Array(entry.pending.prefix(8))
                    ForEach(shownPending, id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: true)) {
                            TodoRowView(
                                title: item.title,
                                done: false,
                                circleColor: entry.isAllLists ? item.readableColor : entry.listColor,
                                timeTag: item.timeTag,
                                isOverdue: item.isOverdue)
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
                VStack(alignment: .leading, spacing: 13) {
                    columnHeader("已完成", count: entry.completed.count, icon: "checkmark.circle.fill", tint: WidgetTheme.success)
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
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 规格 ③：锁屏矩形小组件
    @ViewBuilder
    private var lockScreenView: some View {
        if entry.needsAuth {
            VStack(alignment: .leading, spacing: 3) {
                Text("随手备忘")
                    .font(.system(size: 12, weight: .semibold))
                Text("打开 App 授权提醒事项")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else if entry.pending.isEmpty && entry.completed.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.listName)
                    .font(.system(size: 12, weight: .semibold))
                Label("今天没有待办", systemImage: "checkmark.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            let maxRows = 2
            let shownPending = Array(entry.pending.prefix(maxRows))
            let remainingSlots = maxRows - shownPending.count
            let progress = completionProgress(pending: entry.pending.count, completed: entry.completed.count)
            let accent = WidgetTheme.todoAccent(pendingCount: entry.pending.count, listColor: WidgetTheme.brand)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(entry.listColor)
                        .frame(width: 6, height: 6)
                    Text(entry.listName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(entry.pending.isEmpty ? "已清空" : "\(entry.pending.count) 待办")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                WidgetProgressBar(progress: progress, tint: accent, track: Color.primary.opacity(0.18), height: 3)
                ForEach(shownPending, id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: true)) {
                        TodoRowView(
                            title: item.title,
                            done: false,
                            lockScreen: true,
                            listPrefix: entry.isAllLists ? item.listName : nil)
                    }
                    .buttonStyle(.plain)
                }
                if remainingSlots > 0 {
                    ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                        Button(intent: toggleIntent(item, completed: false)) {
                            TodoRowView(
                                title: item.title,
                                done: true,
                                lockScreen: true,
                                listPrefix: entry.isAllLists ? item.listName : nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
