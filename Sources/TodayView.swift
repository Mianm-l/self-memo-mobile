import SwiftUI
import EventKit
import WidgetKit

struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var groups: [ReminderGroup] = []
    @State private var availableLists: [(id: String, name: String)] = []
    @State private var selectedListID: String? = nil
    @State private var status: EKAuthorizationStatus = RemindersStore.authorizationStatus
    @State private var loadError: String?
    @State private var activeLiveListName: String?
    @State private var liveActivityError: String?
    @State private var showingSlicePicker = false

    private static let mintGreen = Color(hex: "#10B981")
    private static let cobaltBlue = Color(hex: "#2563EB")

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .notDetermined:
                    ContentUnavailableView {
                        Label("需要提醒事项权限", systemImage: "checklist")
                    } description: {
                        Text("授权后,App 与桌面/锁屏小组件都会读取你的提醒事项")
                    } actions: {
                        Button("授权访问提醒事项") {
                            Task {
                                _ = await RemindersStore.requestAccess()
                                status = RemindersStore.authorizationStatus
                                await reload()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .denied, .restricted:
                    ContentUnavailableView {
                        Label("权限被拒绝", systemImage: "hand.raised")
                    } description: {
                        Text("请到 设置 → 随手备忘 → 提醒事项 里打开权限")
                    }
                default:
                    listView
                }
            }
            .navigationTitle("今日待办")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSlicePicker = true
                    } label: {
                        Image(systemName: "photo.on.rectangle.angled")
                    }
                }
            }
            .sheet(isPresented: $showingSlicePicker) {
                SlicePickerView()
            }
            .task { await reload() }
            .refreshable { await reload() }
            .onReceive(NotificationCenter.default.publisher(for: RemindersStore.remindersDidChangeNotification)) { _ in
                Task { await reload() }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await reload() }
                }
            }
        }
    }

    private var nonEmptyGroups: [ReminderGroup] {
        groups.filter { !$0.pending.isEmpty || !$0.completed.isEmpty }
    }

    private var visibleGroups: [ReminderGroup] {
        if let selectedListID {
            return nonEmptyGroups.filter { $0.listID == selectedListID }
        }
        return nonEmptyGroups
    }

    private var scopedStats: (pending: Int, completed: Int) {
        let source = selectedListID == nil ? nonEmptyGroups : visibleGroups
        let pending = source.reduce(0) { $0 + $1.pending.count }
        let completed = source.reduce(0) { $0 + $1.completed.count }
        return (pending, completed)
    }

    /// 点击行切换完成状态:先乐观更新界面,写回系统提醒事项并同步实时活动与小组件,失败则重读回滚
    private func toggle(group: ReminderGroup, item: ReminderItem, markCompleted done: Bool) async {
        guard let idx = groups.firstIndex(where: { $0.listID == group.listID }) else { return }
        var updated = groups[idx]
        if done {
            updated.pending.removeAll { $0.itemID == item.itemID }
            updated.completed.append(item)
        } else {
            updated.completed.removeAll { $0.itemID == item.itemID }
            updated.pending.insert(item, at: 0)
        }
        groups[idx] = updated
        do {
            try await RemindersStore.setCompleted(itemID: item.itemID, completed: done)
            await MemoLiveActivityManager.refreshAll()
            WidgetCenter.shared.reloadAllTimelines()
            syncLiveActivityStatus()
        } catch {
            await reload()
        }
    }

    private func reload() async {
        status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            syncLiveActivityStatus()
            return
        }
        availableLists = RemindersStore.reminderLists()
        do {
            groups = try await RemindersStore.fetchTodayGroups(includeEmpty: true)
            loadError = nil
            if let selectedListID, !nonEmptyGroups.contains(where: { $0.listID == selectedListID }) {
                self.selectedListID = nil
            }
            await MemoLiveActivityManager.refreshAll()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            loadError = error.localizedDescription
        }
        syncLiveActivityStatus()
    }

    private func syncLiveActivityStatus() {
        activeLiveListName = MemoLiveActivityManager.activeListInfo?.listName
    }

    private func pinLiveActivity(listID: String?) async {
        do {
            let started = try await MemoLiveActivityManager.startOrRefresh(listID: listID)
            liveActivityError = started ? nil : "请在 设置 → 随手备忘 → 实时活动 中开启权限"
            syncLiveActivityStatus()
        } catch {
            liveActivityError = "挂起失败:\(error.localizedDescription)"
        }
    }

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                heroCard
                if let loadError {
                    Text("读取失败:\(loadError)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(visibleGroups, id: \.listID) { group in
                    section(group)
                }
                if visibleGroups.isEmpty {
                    ContentUnavailableView(
                        "今天没有待办",
                        systemImage: "checkmark.circle",
                        description: Text("休息一下,或去提醒事项 App 添加"))
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var heroCard: some View {
        let stats = scopedStats
        let total = stats.pending + stats.completed
        let progress: Double = total == 0 ? 1 : Double(stats.completed) / Double(total)
        let pct = Int((progress * 100).rounded())
        let ringColor = stats.pending == 0 ? Self.mintGreen : Self.cobaltBlue

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 4.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 6) {
                    Text(stats.pending == 0 ? "今日待办已全部清空" : "还剩 \(stats.pending) 项待办（已完成 \(stats.completed)）")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(nonEmptyGroups, id: \.listID) { group in
                                let isSelected = selectedListID == group.listID
                                Button {
                                    selectedListID = isSelected ? nil : group.listID
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(group.color)
                                            .frame(width: 7, height: 7)
                                        Text("\(group.listName) \(group.pending.count)")
                                            .font(.caption.weight(.medium))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? group.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(isSelected ? group.color : .clear, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Circle()
                    .fill(activeLiveListName != nil ? Self.mintGreen : Color.secondary.opacity(0.5))
                    .frame(width: 8, height: 8)
                Text(activeLiveListName.map { "锁屏已挂起 · \($0)" } ?? "锁屏实时活动未挂起")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 6) {
                    if activeLiveListName != nil {
                        Button("刷新") {
                            let currentID = MemoLiveActivityManager.activeListInfo?.listID
                            Task { await pinLiveActivity(listID: currentID) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("关闭") {
                            Task {
                                await MemoLiveActivityManager.endAll()
                                syncLiveActivityStatus()
                            }
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button("挂锁屏") {
                            Task { await pinLiveActivity(listID: selectedListID) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Menu {
                        Button("全部") {
                            Task { await pinLiveActivity(listID: nil) }
                        }
                        ForEach(availableLists, id: \.id) { list in
                            Button(list.name) {
                                Task { await pinLiveActivity(listID: list.id) }
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .buttonStyle(.bordered)
                }
                .font(.caption.weight(.medium))
                .controlSize(.small)
            }

            if !MemoLiveActivityManager.areActivitiesEnabled {
                Text("系统未启用实时活动:请到 设置 → 随手备忘 → 实时活动 开启")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if let liveActivityError {
                Text(liveActivityError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func section(_ group: ReminderGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Circle()
                    .fill(group.color)
                    .frame(width: 10, height: 10)
                Text(group.listName)
                    .font(.headline)
                Spacer()
                Text("\(group.pending.count) 待办")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
            ForEach(group.pending, id: \.itemID) { item in
                Button {
                    Task { await toggle(group: group, item: item, markCompleted: true) }
                } label: {
                    TodoRowView(
                        title: item.title,
                        done: false,
                        circleColor: group.color,
                        timeTag: item.timeTag,
                        isOverdue: item.isOverdue)
                }
                .buttonStyle(.plain)
            }
            ForEach(group.completed, id: \.itemID) { item in
                Button {
                    Task { await toggle(group: group, item: item, markCompleted: false) }
                } label: {
                    TodoRowView(title: item.title, done: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
