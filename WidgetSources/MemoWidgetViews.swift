import SwiftUI
import WidgetKit

struct MemoWidgetView: View {
    let entry: MemoEntry
    @Environment(\.widgetFamily) private var family

    private static let mintGreen = Color(hex: "#10B981")

    var body: some View {
        widgetContent
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular {
                    Color.clear
                } else if entry.style == .transparent {
                    if let slice = entry.transparentSlice {
                        Color.clear
                            .overlay {
                                Image(uiImage: slice)
                                    .resizable()
                                    .scaledToFill()
                            }
                            .clipped()
                    } else {
                        Color.clear
                    }
                } else {
                    Color(uiColor: .systemBackground)
                }
            }
            .widgetURL(URL(string: "reminders://"))
    }

    /// 大号/超大组件仅在已授权且有内容时使用专属布局,其余回退通用状态视图
    private var isRenderable: Bool {
        !entry.needsAuth && !(entry.pending.isEmpty && entry.completed.isEmpty)
    }

    private var innerCardColor: Color {
        entry.style == .transparent ? Color.primary.opacity(0.06) : Color(uiColor: .secondarySystemBackground)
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

    @ViewBuilder
    private var headerView: some View {
        let accent = entry.pending.isEmpty ? Self.mintGreen : entry.listColor
        HStack(spacing: 6) {
            Circle()
                .fill(entry.listColor)
                .frame(width: 9, height: 9)
            Text(entry.listName)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Text("\(entry.pending.count)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(accent, in: Capsule())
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
                    .foregroundStyle(Self.mintGreen)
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

    /// 规格 ①：小号桌面小组件（4行+进度条）
    private var smallContent: some View {
        let total = entry.pending.count + entry.completed.count
        let progress = total == 0 ? 1.0 : Double(entry.completed.count) / Double(total)
        let accent = entry.pending.isEmpty ? Self.mintGreen : entry.listColor
        let maxRows = 4
        let shownPending = Array(entry.pending.prefix(maxRows))
        let remainingSlots = maxRows - shownPending.count

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Circle()
                    .fill(entry.listColor)
                    .frame(width: 8, height: 8)
                Text(entry.listName)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                Spacer()
                Text("\(entry.pending.count)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(accent, in: Capsule())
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

            ProgressView(value: min(max(progress, 0), 1))
                .tint(accent)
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
                let badgeColor = group.pending.isEmpty ? Self.mintGreen : group.readableColor

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(group.readableColor)
                            .frame(width: 7, height: 7)
                        Text(group.listName)
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Text("\(group.pending.count)")
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(badgeColor)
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
                .background(innerCardColor, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mediumFocusView: some View {
        let total = entry.pending.count + entry.completed.count
        let progress = total == 0 ? 1.0 : Double(entry.completed.count) / Double(total)
        let accent = entry.pending.isEmpty ? Self.mintGreen : entry.listColor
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

                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: min(max(progress, 0), 1))
                        .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(entry.pending.count)")
                        .font(.system(size: 14, weight: .heavy).monospacedDigit())
                }
                .frame(width: 50, height: 50)

                Spacer(minLength: 0)

                Text("\(entry.completed.count)/\(total) 完成")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(10)
            .frame(width: 96)
            .frame(maxHeight: .infinity)
            .background(innerCardColor, in: RoundedRectangle(cornerRadius: 14))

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
        VStack(alignment: .leading, spacing: 10) {
            headerView
            Divider()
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

    private var extraLargeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerView
            Divider()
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
                    columnHeader("已完成", count: entry.completed.count, icon: "checkmark.circle.fill", tint: Self.mintGreen)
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

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(entry.listName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(entry.pending.isEmpty ? "已清空" : "\(entry.pending.count)待办")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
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
