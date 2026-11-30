import SwiftUI
import EventKit
import WidgetKit

struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var groups: [ReminderGroup] = []
    @State private var availableLists: [(id: String, name: String)] = []
    @State private var status: EKAuthorizationStatus = RemindersStore.authorizationStatus
    @State private var loadError: String?
    @State private var activeLiveListName: String?
    @State private var liveActivityError: String?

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
            .task { await reload() }
            .refreshable { await reload() }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await reload() }
                }
            }
        }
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
            groups = try await RemindersStore.fetchTodayGroups()
            loadError = nil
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
            LazyVStack(alignment: .leading, spacing: 16) {
                liveActivityCard
                if let loadError {
                    Text("读取失败:\(loadError)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.listID) { group in
                    if !group.pending.isEmpty || !group.completed.isEmpty {
                        section(group)
                    }
                }
                if groups.allSatisfy({ $0.pending.isEmpty && $0.completed.isEmpty }) {
                    ContentUnavailableView(
                        "今天没有待办",
                        systemImage: "checkmark.circle",
                        description: Text("休息一下,或去提醒事项 App 添加"))
                }
            }
            .padding(.horizontal)
        }
    }

    private var liveActivityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: activeLiveListName != nil ? "lock.rectangle.on.rectangle" : "rectangle.badge.plus")
                    .foregroundStyle(activeLiveListName != nil ? .green : .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("锁屏实时活动")
                        .font(.subheadline.weight(.semibold))
                    Text(activeLiveListName.map { "已挂起: \($0)（锁屏可直接勾选）" } ?? "将今日待办常驻锁屏与灵动岛")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                            Task { await pinLiveActivity(listID: nil) }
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
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func section(_ group: ReminderGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(group.color)
                    .frame(width: 9, height: 9)
                Text(group.listName)
                    .font(.headline)
                Spacer()
                Text("\(group.pending.count) 待办")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(group.pending, id: \.itemID) { item in
                Button {
                    Task { await toggle(group: group, item: item, markCompleted: true) }
                } label: {
                    TodoRowView(title: item.title, done: false, circleColor: group.color)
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
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}
