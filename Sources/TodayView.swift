import SwiftUI
import EventKit
import WidgetKit
import UIKit

private enum TodayViewMode: String, CaseIterable, Identifiable {
    case grouped = "分组"
    case agenda = "清单"

    var id: String { rawValue }
}

private struct QuickCreateTarget: Identifiable {
    let id = UUID()
    let initialListID: String?
}

struct TodayView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @AppStorage("todayViewMode") private var viewModeRaw: String = TodayViewMode.grouped.rawValue
    @AppStorage("todayShowCompleted") private var showCompleted: Bool = true

    @State private var groups: [ReminderGroup] = []
    @State private var listOptions: [ReminderListOption] = []
    @State private var selectedListID: String? = nil
    @State private var status: EKAuthorizationStatus = RemindersStore.authorizationStatus
    @State private var loadError: String?
    @State private var activeLiveListName: String?
    @State private var liveActivityError: String?
    @State private var showingSlicePicker = false
    @State private var showingGlobalExport = false
    @State private var showingGlobalImport = false
    @State private var quickCreateTarget: QuickCreateTarget? = nil
    @State private var toggleGeneration: Int = 0

    private static let mintGreen = Color(hex: "#10B981")
    private static let cobaltBlue = Color(hex: "#2563EB")

    private var viewMode: TodayViewMode {
        TodayViewMode(rawValue: viewModeRaw) ?? .grouped
    }

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .notDetermined:
                    ContentUnavailableView {
                        Label("需要提醒事项权限", systemImage: "checklist")
                    } description: {
                        Text("授权后，App 与桌面/锁屏小组件都会读取你的提醒事项")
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
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if status == .fullAccess || status == .writeOnly {
                        Button {
                            quickCreateTarget = QuickCreateTarget(initialListID: selectedListID)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("新建今日待办")
                    }

                    Menu {
                        Button {
                            openSystemReminders()
                        } label: {
                            Label("打开系统提醒事项", systemImage: "checklist")
                        }

                        Button {
                            showingSlicePicker = true
                        } label: {
                            Label("小组件透明背景", systemImage: "photo.on.rectangle.angled")
                        }

                        Divider()

                        Button {
                            showingGlobalExport = true
                        } label: {
                            Label("全量数据导出（全部模块）", systemImage: "archivebox")
                        }

                        Button {
                            showingGlobalImport = true
                        } label: {
                            Label("全量数据导入（从 zip 恢复）", systemImage: "square.and.arrow.down.on.square")
                        }

                        Button {
                            Task { await reload() }
                        } label: {
                            Label("立即刷新", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showingSlicePicker) {
                SlicePickerView()
            }
            .sheet(isPresented: $showingGlobalExport) {
                GlobalDataExportSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore
                )
            }
            .sheet(isPresented: $showingGlobalImport) {
                GlobalDataImportSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore
                )
            }
            .sheet(item: $quickCreateTarget) { target in
                QuickCreateReminderSheet(
                    listOptions: listOptions,
                    initialListID: target.initialListID
                ) {
                    await reload()
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
            .onReceive(NotificationCenter.default.publisher(for: RemindersStore.remindersDidChangeNotification)) { _ in
                let currentGen = toggleGeneration
                Task { await reload(expectedGeneration: currentGen) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                let currentGen = toggleGeneration
                Task { await reload(expectedGeneration: currentGen) }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await reload() }
                }
            }
        }
    }

    // MARK: - Computed Data

    private var nonEmptyGroups: [ReminderGroup] {
        groups.filter { !$0.pending.isEmpty || !$0.completed.isEmpty }
    }

    private var visibleGroups: [ReminderGroup] {
        if let selectedListID {
            return nonEmptyGroups.filter { $0.listID == selectedListID }
        }
        return nonEmptyGroups
    }

    private var scopedStats: (pending: Int, completed: Int, overdue: Int) {
        let source = visibleGroups
        let pending = source.reduce(0) { $0 + $1.pending.count }
        let completed = source.reduce(0) { $0 + $1.completed.count }
        let overdue = source.reduce(0) { acc, group in
            acc + group.pending.filter(\.isOverdue).count
        }
        return (pending, completed, overdue)
    }

    private var totalAllPending: Int {
        nonEmptyGroups.reduce(0) { $0 + $1.pending.count }
    }

    private var agendaPendingItems: [ReminderItem] {
        let indexed = visibleGroups.flatMap(\.pending).enumerated().map { ($0.offset, $0.element) }
        return indexed.sorted { lhs, rhs in
            if lhs.1.hasDueTime != rhs.1.hasDueTime {
                return lhs.1.hasDueTime
            }
            if lhs.1.hasDueTime, let lDate = lhs.1.dueDate, let rDate = rhs.1.dueDate, lDate != rDate {
                return lDate < rDate
            }
            return lhs.0 < rhs.0
        }.map(\.1)
    }

    private var agendaCompletedItems: [ReminderItem] {
        visibleGroups.flatMap(\.completed)
    }

    // MARK: - Actions

    private func openSystemReminders() {
        if let primary = URL(string: "x-apple-reminderkit://"), UIApplication.shared.canOpenURL(primary) {
            openURL(primary)
        } else if let fallback = URL(string: "reminders://") {
            openURL(fallback)
        }
    }

    /// 点击行切换完成状态:先乐观更新界面,写回系统提醒事项并同步实时活动与小组件,再回刷最新 ID
    private func toggle(listID: String, item: ReminderItem, markCompleted done: Bool) async {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        toggleGeneration += 1
        let expectedGen = toggleGeneration

        if let idx = groups.firstIndex(where: { $0.listID == listID }) {
            var updated = groups[idx]
            withAnimation(.snappy(duration: 0.24)) {
                if done {
                    updated.pending.removeAll { $0.itemID == item.itemID }
                    updated.completed.append(item)
                } else {
                    updated.completed.removeAll { $0.itemID == item.itemID }
                    updated.pending.insert(item, at: 0)
                }
                groups[idx] = updated
            }
        }

        do {
            try await RemindersStore.setCompleted(itemID: item.itemID, completed: done)
            await MemoLiveActivityManager.refreshAll()
            WidgetCenter.shared.reloadAllTimelines()
            syncLiveActivityStatus()
            if expectedGen == toggleGeneration {
                await reload(expectedGeneration: expectedGen)
            }
        } catch {
            await reload()
        }
    }

    private func reload(expectedGeneration: Int? = nil) async {
        status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            syncLiveActivityStatus()
            return
        }
        listOptions = RemindersStore.reminderListOptions()
        do {
            let fetched = try await RemindersStore.fetchTodayGroups(includeEmpty: true)
            if let expectedGeneration, expectedGeneration != toggleGeneration {
                return
            }
            groups = fetched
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

    // MARK: - Main Layout

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                heroCard

                if let loadError {
                    Text("读取失败：\(loadError)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                if !visibleGroups.isEmpty {
                    toolbarControlStrip

                    if viewMode == .grouped {
                        ForEach(visibleGroups, id: \.listID) { group in
                            section(group)
                        }
                    } else {
                        agendaSection
                    }
                } else {
                    emptyTodayCard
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
        let isAllDone = total > 0 && stats.pending == 0
        let ringColor = (total == 0 || isAllDone) ? Self.mintGreen : Self.cobaltBlue
        let dateInfo = Self.formattedTodayHeader()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: min(max(progress, 0), 1))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.snappy(duration: 0.35), value: progress)

                    if isAllDone {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Self.mintGreen)
                    } else {
                        Text("\(pct)%")
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                    }
                }
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(dateInfo.solar)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.cobaltBlue)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(dateInfo.lunar)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if total > 0 {
                            Text("\(stats.completed)/\(total)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isAllDone ? Self.mintGreen : .secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (isAllDone ? Self.mintGreen.opacity(0.14) : Color(uiColor: .tertiarySystemFill)),
                                    in: Capsule()
                                )
                        }
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if total == 0 {
                            Text("今天暂无待办")
                                .font(.subheadline.weight(.bold))
                        } else if stats.pending == 0 {
                            Text("今日待办已全部清空")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Self.mintGreen)
                        } else {
                            Text("还剩 \(stats.pending) 项待办")
                                .font(.headline.weight(.bold))
                            if stats.overdue > 0 {
                                Text("· \(stats.overdue) 项已超时")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .lineLimit(1)
                }
            }

            if !nonEmptyGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        if nonEmptyGroups.count > 1 {
                            let allSelected = selectedListID == nil
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedListID = nil
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text("全部")
                                        .font(.caption.weight(.semibold))
                                    Text("\(totalAllPending)")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(allSelected ? Self.cobaltBlue : .secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    allSelected ? Self.cobaltBlue.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(allSelected ? Self.cobaltBlue : .clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(nonEmptyGroups, id: \.listID) { group in
                            let isSelected = selectedListID == group.listID
                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedListID = isSelected ? nil : group.listID
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(group.readableColor)
                                        .frame(width: 7, height: 7)
                                    Text(group.listName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    if group.pending.isEmpty {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(Self.mintGreen)
                                    } else {
                                        Text("\(group.pending.count)")
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .foregroundStyle(isSelected ? group.readableColor : .secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isSelected ? group.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(isSelected ? group.readableColor : .clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            liveActivityBar
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var liveActivityBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(activeLiveListName != nil ? Self.mintGreen : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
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
                        ForEach(listOptions) { list in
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
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.65), in: RoundedRectangle(cornerRadius: 11))

            if !MemoLiveActivityManager.areActivitiesEnabled {
                Text("系统未启用实时活动：请到 设置 → 随手备忘 → 实时活动 开启")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if let liveActivityError {
                Text(liveActivityError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }

    private var toolbarControlStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(TodayViewMode.allCases) { mode in
                    let active = viewMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            viewModeRaw = mode.rawValue
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode == .grouped ? "square.grid.2x2" : "list.bullet")
                                .font(.system(size: 11, weight: .semibold))
                            Text(mode.rawValue)
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            active ? Color(uiColor: .secondarySystemGroupedBackground) : Color.clear,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())

            Spacer()

            if scopedStats.completed > 0 {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        showCompleted.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showCompleted ? "eye" : "eye.slash")
                            .font(.system(size: 11, weight: .medium))
                        Text("已完成 \(scopedStats.completed)")
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Grouped Section Card

    private func section(_ group: ReminderGroup) -> some View {
        let total = group.pending.count + group.completed.count
        let allDone = group.pending.isEmpty && !group.completed.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(group.readableColor)
                    .frame(width: 4, height: 18)

                Text(group.listName)
                    .font(.headline.weight(.bold))

                Spacer()

                if allDone {
                    Label("已清空", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Self.mintGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Self.mintGreen.opacity(0.14), in: Capsule())
                } else {
                    Text(group.completed.isEmpty ? "\(group.pending.count) 项" : "剩 \(group.pending.count) / \(total)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(group.readableColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(group.color.opacity(0.14), in: Capsule())
                }

                Button {
                    quickCreateTarget = QuickCreateTarget(initialListID: group.listID)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(group.readableColor.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在 \(group.listName) 新建待办")
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)

            if !group.pending.isEmpty {
                Divider()
                    .padding(.horizontal, 14)

                ForEach(Array(group.pending.enumerated()), id: \.element.itemID) { index, item in
                    Button {
                        Task { await toggle(listID: group.listID, item: item, markCompleted: true) }
                    } label: {
                        TodayTaskRow(
                            item: item,
                            done: false,
                            showListBadge: false,
                            circleColor: group.readableColor
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)

                    if index < group.pending.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }

            if showCompleted, !group.completed.isEmpty {
                HStack(spacing: 8) {
                    Text("已完成 \(group.completed.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    VStack { Divider() }
                }
                .padding(.horizontal, 14)
                .padding(.top, group.pending.isEmpty ? 2 : 6)
                .padding(.bottom, 2)

                ForEach(Array(group.completed.enumerated()), id: \.element.itemID) { index, item in
                    Button {
                        Task { await toggle(listID: group.listID, item: item, markCompleted: false) }
                    } label: {
                        TodayTaskRow(
                            item: item,
                            done: true,
                            showListBadge: false,
                            circleColor: group.readableColor
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)

                    if index < group.completed.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Unified Agenda Section (Calendar-style)

    @ViewBuilder
    private var agendaSection: some View {
        let pending = agendaPendingItems
        let completed = agendaCompletedItems

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                Text("今日日程")
                    .font(.headline.weight(.bold))
                Spacer()
                Text(pending.isEmpty ? "已清空" : "\(pending.count) 项待办")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(pending.isEmpty ? Self.mintGreen : Self.cobaltBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (pending.isEmpty ? Self.mintGreen : Self.cobaltBlue).opacity(0.12),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)

            Divider()
                .padding(.horizontal, 14)

            if pending.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Self.mintGreen)
                    Text("今天所有待办均已完成")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
            } else {
                ForEach(Array(pending.enumerated()), id: \.element.itemID) { index, item in
                    Button {
                        Task { await toggle(listID: item.listID, item: item, markCompleted: true) }
                    } label: {
                        TodayTaskRow(
                            item: item,
                            done: false,
                            showListBadge: selectedListID == nil,
                            circleColor: item.readableColor
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)

                    if index < pending.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

        if showCompleted, !completed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Self.mintGreen)
                    Text("已完成")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(completed.count) 项")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 9)

                Divider()
                    .padding(.horizontal, 14)

                ForEach(Array(completed.enumerated()), id: \.element.itemID) { index, item in
                    Button {
                        Task { await toggle(listID: item.listID, item: item, markCompleted: false) }
                    } label: {
                        TodayTaskRow(
                            item: item,
                            done: true,
                            showListBadge: selectedListID == nil,
                            circleColor: item.readableColor
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)

                    if index < completed.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
            .padding(.bottom, 6)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var emptyTodayCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 36))
                .foregroundStyle(Self.mintGreen)
            Text("今天没有待办")
                .font(.headline)
            Text("只显示截止于今天或今天应执行的重复提醒；点击右上角 + 可快速添加今日待办。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            HStack(spacing: 10) {
                Button {
                    quickCreateTarget = QuickCreateTarget(initialListID: selectedListID)
                } label: {
                    Label("新建待办", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    openSystemReminders()
                } label: {
                    Text("系统提醒事项")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Date Formatting

    private static let solarFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private static func formattedTodayHeader(date: Date = Date()) -> (solar: String, lunar: String) {
        let solar = solarFormatter.string(from: date)
        let chineseCal = Calendar(identifier: .chinese)
        let comps = chineseCal.dateComponents([.month, .day, .isLeapMonth], from: date)
        let monthNames = ["正月", "二月", "三月", "四月", "五月", "六月", "七月", "八月", "九月", "十月", "冬月", "腊月"]
        let monthIdx = (comps.month ?? 1) - 1
        let baseMonth = (0..<monthNames.count).contains(monthIdx) ? monthNames[monthIdx] : ""
        let monthText = (comps.isLeapMonth == true ? "闰" : "") + baseMonth

        let dayNum = comps.day ?? 1
        let dayText: String = {
            let digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
            switch dayNum {
            case 1...10:
                return "初" + digits[dayNum]
            case 11...19:
                return "十" + digits[dayNum - 10]
            case 20:
                return "二十"
            case 21...29:
                return "廿" + digits[dayNum - 20]
            case 30:
                return "三十"
            default:
                return ""
            }
        }()

        return (solar, monthText + dayText)
    }
}

// MARK: - Rich App Row

private struct TodayTaskRow: View {
    let item: ReminderItem
    let done: Bool
    let showListBadge: Bool
    let circleColor: Color

    private static let mintGreen = Color(hex: "#10B981")

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                if done {
                    Circle()
                        .fill(Self.mintGreen.opacity(0.15))
                    Circle()
                        .strokeBorder(Self.mintGreen, lineWidth: 1.7)
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Self.mintGreen)
                } else {
                    Circle()
                        .strokeBorder(circleColor, lineWidth: 2.0)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 15.5, weight: done ? .regular : .medium))
                    .strikethrough(done, color: .secondary)
                    .foregroundStyle(done ? .secondary : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let notes = item.notes, !notes.isEmpty, !done {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if showListBadge, !item.listName.isEmpty {
                    Text(item.listName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(done ? Color.secondary : item.readableColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            done ? Color(uiColor: .tertiarySystemFill) : item.color.opacity(0.14),
                            in: Capsule()
                        )
                        .lineLimit(1)
                }

                if !done, let recurrence = item.recurrenceLabel {
                    HStack(spacing: 2.5) {
                        Image(systemName: "repeat")
                            .font(.system(size: 10, weight: .semibold))
                        Text(recurrence)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    .lineLimit(1)
                }

                if !done, let timeTag = item.timeTag {
                    if item.isOverdue {
                        Text(timeTag)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                            .lineLimit(1)
                    } else {
                        Text(timeTag)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .layoutPriority(1)
        }
        .padding(.vertical, 10.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Quick Create Today Reminder Sheet

private struct QuickCreateReminderSheet: View {
    @Environment(\.dismiss) private var dismiss

    let listOptions: [ReminderListOption]
    let initialListID: String?
    let onCreated: () async -> Void

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var selectedListID: String = ""
    @State private var includeDueTime: Bool = false
    @State private var dueTime: Date = Date()
    @State private var repeatOption: ReminderRepeatOption = .none
    @State private var isSaving: Bool = false
    @State private var errorMessage: String? = nil
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("内容") {
                    TextField("输入今日待办事项", text: $title)
                        .focused($isTitleFocused)
                    TextField("备注（可选）", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }

                if !listOptions.isEmpty {
                    Section("所属分类") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(listOptions) { option in
                                    let selected = selectedListID == option.id
                                    Button {
                                        selectedListID = option.id
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(option.readableColor)
                                                .frame(width: 8, height: 8)
                                            Text(option.name)
                                                .font(.subheadline.weight(.medium))
                                        }
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(
                                            selected ? option.color.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(selected ? option.readableColor : .clear, lineWidth: 1.2)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }

                Section("时间与重复") {
                    Toggle("设定具体时间", isOn: $includeDueTime)
                    if includeDueTime {
                        DatePicker("提醒时间", selection: $dueTime, displayedComponents: .hourAndMinute)
                    }
                    Picker("重复", selection: $repeatOption) {
                        ForEach(ReminderRepeatOption.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("新建今日待办")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let initialListID, listOptions.contains(where: { $0.id == initialListID }) {
                    selectedListID = initialListID
                } else if let first = listOptions.first {
                    selectedListID = first.id
                }
                isTitleFocused = true
            }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        let targetDate: Date = {
            let cal = Calendar.current
            let now = Date()
            guard includeDueTime else { return now }
            let comps = cal.dateComponents([.hour, .minute], from: dueTime)
            return cal.date(bySettingHour: comps.hour ?? 9, minute: comps.minute ?? 0, second: 0, of: now) ?? now
        }()

        do {
            _ = try await RemindersStore.createReminder(
                title: title,
                notes: notes,
                dueDate: targetDate,
                hasDueTime: includeDueTime,
                listID: selectedListID.isEmpty ? nil : selectedListID,
                repeatOption: repeatOption
            )
            await onCreated()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
