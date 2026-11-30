import SwiftUI
import EventKit

struct TodayView: View {
    @State private var groups: [ReminderGroup] = []
    @State private var status: EKAuthorizationStatus = RemindersStore.authorizationStatus
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .notDetermined:
                    ContentUnavailableView {
                        Label("需要提醒事项权限", systemImage: "checklist")
                    } description: {
                        Text("授权后,App 与桌面小组件都会读取你的提醒事项")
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
        }
    }

    /// 点击行切换完成状态:先乐观更新界面,写回系统提醒事项,失败则重读回滚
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
        } catch {
            await reload()
        }
    }

    private func reload() async {
        status = RemindersStore.authorizationStatus
        do {
            groups = try await RemindersStore.fetchTodayGroups()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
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
