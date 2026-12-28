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
    @EnvironmentObject private var router: AppRouter

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @AppStorage("todayViewMode") private var viewModeRaw: String = TodayViewMode.grouped.rawValue
    @AppStorage("todayShowCompleted") private var showCompleted: Bool = false

    @State private var groups: [ReminderGroup] = []
    @State private var listOptions: [ReminderListOption] = []
    @State private var selectedListID: String? = nil
    @State private var status: EKAuthorizationStatus = RemindersStore.authorizationStatus
    @State private var loadError: String?
    @State private var activeLiveListName: String?
    @State private var liveActivityError: String?
    @State private var quickCreateTarget: QuickCreateTarget? = nil
    @State private var toggleGeneration: Int = 0
    @State private var showingGlobalSearch = false

    private var viewMode: TodayViewMode {
        TodayViewMode(rawValue: viewModeRaw) ?? .grouped
    }

    var body: some View {
        NavigationStack {
            Group {
                switch status {
                case .notDetermined:
                    permissionStateView(
                        icon: "checklist",
                        title: "需要提醒事项权限",
                        message: "授权后，App 与桌面/锁屏小组件都会读取你的提醒事项",
                        primaryTitle: "授权访问提醒事项",
                        primaryAction: {
                            Task {
                                _ = await RemindersStore.requestAccess()
                                status = RemindersStore.authorizationStatus
                                feedingStore.syncWidgetBridgeIfNeeded(forcePush: true)
                                await reload()
                            }
                        }
                    )
                case .denied, .restricted:
                    permissionStateView(
                        icon: "hand.raised.fill",
                        title: "权限被拒绝",
                        message: "请到 设置 → 随手备忘 → 提醒事项 里打开权限",
                        primaryTitle: "前往系统设置",
                        primaryAction: {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        },
                        secondaryTitle: "重新检查权限",
                        secondaryAction: {
                            status = RemindersStore.authorizationStatus
                            if status == .fullAccess || status == .writeOnly {
                                feedingStore.syncWidgetBridgeIfNeeded(forcePush: true)
                                Task { await reload() }
                            }
                        }
                    )
                default:
                    listView
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $quickCreateTarget) { target in
                QuickCreateReminderSheet(
                    listOptions: listOptions,
                    initialListID: target.initialListID
                ) {
                    await reload()
                }
            }
            .sheet(isPresented: $showingGlobalSearch) {
                GlobalSearchView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore,
                    reminders: groups.flatMap { $0.pending + $0.completed }
                )
                .environmentObject(router)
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
            // 逾期优先（含全天逾期），其后按具体时间升序，无时间的排最后
            if lhs.1.isOverdue != rhs.1.isOverdue {
                return lhs.1.isOverdue
            }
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
            // 轻量短动画：连续勾选多条时不整块卡片大幅跳动
            withAnimation(.easeInOut(duration: 0.2)) {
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
        // 用户去系统设置打开实时活动后回到 App，清掉过期的权限提示（挂起失败原因保留到下次操作）
        if MemoLiveActivityManager.areActivitiesEnabled,
           let error = liveActivityError,
           !error.hasPrefix("挂起失败") {
            liveActivityError = nil
        }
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

    // MARK: - Unified Compact Header

    private var headerStatusInfo: (text: String, color: Color) {
        guard status == .fullAccess || status == .writeOnly else {
            return ("需要权限", AppTheme.warning)
        }
        let stats = scopedStats
        let total = stats.pending + stats.completed
        if total == 0 {
            return ("无待办", AppTheme.success)
        }
        if stats.pending == 0 {
            return ("已清空", AppTheme.success)
        }
        return ("\(stats.completed)/\(total)", stats.overdue > 0 ? AppTheme.warning : AppTheme.brand)
    }

    private var pageHeader: some View {
        let info = headerStatusInfo
        return AppPageHeader(
            title: "今日待办",
            statusText: info.text,
            statusColor: info.color
        ) {
            Button {
                showingGlobalSearch = true
            } label: {
                AppHeaderIcon(systemName: "magnifyingglass")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全局搜索与时间线")

            AppHeaderToolDivider()

            if status == .fullAccess || status == .writeOnly {
                Button {
                    quickCreateTarget = QuickCreateTarget(initialListID: selectedListID)
                } label: {
                    AppHeaderIcon(systemName: "plus")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新建今日待办")

                AppHeaderToolDivider()
            }

            Menu {
                Button {
                    Task { await reload() }
                } label: {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                }

                Button {
                    openSystemReminders()
                } label: {
                    Label("打开系统提醒事项", systemImage: "checklist")
                }
            } label: {
                AppHeaderIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多操作")
        }
    }

    // MARK: - Main Layout

    private var listView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                pageHeader
                heroCard

                if let loadError {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .appFont(.system(size: 10, weight: .semibold))
                            .padding(.top, 1.5)
                        Text("读取失败：\(loadError)")
                            .appFont(.footnote.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        AppTheme.soft(AppTheme.danger, opacity: 0.12),
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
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
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
    }

    /// 进度 Hero 卡：上层状态摘要（52pt 进度环 + 日期农历 + 状态文案），下层快捷筛选 + 锁屏实时活动条
    private var heroCard: some View {
        let stats = scopedStats
        let total = stats.pending + stats.completed
        let isAllDone = total > 0 && stats.pending == 0
        let hasNothing = total == 0
        let progress: Double = total == 0 ? 0 : Double(stats.completed) / Double(total)
        let pct = Int((progress * 100).rounded())
        let isPositive = hasNothing || isAllDone
        // 状态色：无待办/全完成 = 柔和薄荷绿；存在未完成 = 主强调钴蓝
        let ringColor = isPositive ? AppTheme.success : AppTheme.brand
        let ringProgress: Double = hasNothing ? 0 : (isAllDone ? 1 : progress)
        let dateInfo = Self.formattedTodayHeader()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(AppTheme.innerFill, lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: min(max(ringProgress, 0), 1))
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.snappy(duration: 0.3), value: ringProgress)

                    if isPositive {
                        Image(systemName: "checkmark")
                            .appFont(.system(size: 16, weight: .bold))
                            .foregroundStyle(AppTheme.success)
                    } else {
                        Text("\(pct)%")
                            .appFont(.system(size: 13, weight: .bold).design(.serif).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(dateInfo.solar)
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.brand)
                            .lineLimit(1)
                        Text("·")
                            .appFont(.caption)
                            .foregroundStyle(.tertiary)
                        Text(dateInfo.lunar)
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        heroStatusCapsule(
                            total: total,
                            completed: stats.completed,
                            isAllDone: isAllDone,
                            hasNothing: hasNothing
                        )
                    }

                    statusLine(stats: stats, total: total, isAllDone: isAllDone)
                }
            }

            AppDashedDivider()

            VStack(alignment: .leading, spacing: 10) {
                if !nonEmptyGroups.isEmpty {
                    categoryFilterRow
                }
                liveActivityBar
            }
        }
        .appCard(heroWash: isPositive ? AppTheme.success : AppTheme.brand)
    }

    @ViewBuilder
    private func heroStatusCapsule(total: Int, completed: Int, isAllDone: Bool, hasNothing: Bool) -> some View {
        if hasNothing {
            // 无待办：中性灰胶囊，与「已清空」的薄荷绿区分
            Text("无待办")
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AppTheme.innerFill, in: Capsule())
                .fixedSize()
        } else if isAllDone {
            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .appFont(.system(size: 9, weight: .bold))
                Text("已清空")
                    .appFont(.caption.weight(.semibold))
            }
            .foregroundStyle(AppTheme.success)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppTheme.soft(AppTheme.success), in: Capsule())
            .fixedSize()
        } else {
            Text("\(completed)/\(total)")
                .appFont(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(AppTheme.innerFill, in: Capsule())
                .fixedSize()
        }
    }

    @ViewBuilder
    private func statusLine(stats: (pending: Int, completed: Int, overdue: Int), total: Int, isAllDone: Bool) -> some View {
        if total == 0 {
            Text("今天暂无待办")
                .appFont(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        } else if isAllDone {
            Text("今日待办已全部清空")
                .appFont(.subheadline.weight(.bold))
                .foregroundStyle(AppTheme.success)
                .lineLimit(1)
        } else {
            HStack(spacing: 6) {
                Text("还剩 \(stats.pending) 项待办")
                    .appFont(.headline.weight(.bold).design(.serif))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if stats.overdue > 0 {
                    // 超时统一归入暖琥珀警示语义
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .appFont(.system(size: 9, weight: .semibold))
                        Text("\(stats.overdue) 项已超时")
                            .appFont(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(AppTheme.warning)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(AppTheme.soft(AppTheme.warning), in: Capsule())
                    .fixedSize()
                }
            }
        }
    }

    private var categoryFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                if nonEmptyGroups.count > 1 {
                    let allSelected = selectedListID == nil
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedListID = nil
                        }
                    } label: {
                        TodayChip(title: "全部", accent: AppTheme.brand, isSelected: allSelected) {
                            Text("\(totalAllPending)")
                                .appFont(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(allSelected ? AppTheme.brand : .secondary)
                        }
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
                        TodayChip(
                            title: group.listName,
                            dotColor: group.readableColor,
                            accent: group.readableColor,
                            isSelected: isSelected
                        ) {
                            if group.pending.isEmpty {
                                Image(systemName: "checkmark")
                                    .appFont(.system(size: 10, weight: .bold))
                                    .foregroundStyle(AppTheme.success)
                            } else {
                                Text("\(group.pending.count)")
                                    .appFont(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(isSelected ? group.readableColor : .secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    /// 实时活动异常提示：未启用 = 暖琥珀轻提示；挂起失败 = 珊瑚红轻提示；不挤压主条
    private var liveActivityNotice: (text: String, color: Color)? {
        if !MemoLiveActivityManager.areActivitiesEnabled {
            return ("系统未启用实时活动：请到 设置 → 随手备忘 → 实时活动 开启", AppTheme.warning)
        }
        if let liveActivityError {
            let isFailure = liveActivityError.hasPrefix("挂起失败")
            return (liveActivityError, isFailure ? AppTheme.danger : AppTheme.warning)
        }
        return nil
    }

    private var liveActivityBar: some View {
        let pinnedName = activeLiveListName

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(pinnedName != nil ? AppTheme.success : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text(pinnedName.map { "锁屏已挂起 · \($0)" } ?? "锁屏实时活动未挂起")
                    .appFont(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)

                if pinnedName != nil {
                    Button("刷新") {
                        let currentID = MemoLiveActivityManager.activeListInfo?.listID
                        Task { await pinLiveActivity(listID: currentID) }
                    }
                    .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))

                    Button("关闭") {
                        Task {
                            await MemoLiveActivityManager.endAll()
                            liveActivityError = nil
                            syncLiveActivityStatus()
                        }
                    }
                    .buttonStyle(AppTintedCapsuleButtonStyle(tint: Color(uiColor: .secondaryLabel)))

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
                            .appFont(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择锁屏实时活动分类")
                } else {
                    Button("挂锁屏") {
                        Task { await pinLiveActivity(listID: selectedListID) }
                    }
                    .buttonStyle(TodayPrimaryPillButtonStyle(tint: AppTheme.brand))
                    .accessibilityLabel("挂起锁屏实时活动")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 7)
            .background(
                AppTheme.innerFill,
                in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
            )

            if let notice = liveActivityNotice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .appFont(.system(size: 10, weight: .semibold))
                        .padding(.top, 1)
                    Text(notice.text)
                        .appFont(.caption2.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(notice.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    AppTheme.soft(notice.color, opacity: 0.12),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AppTheme.soft(notice.color, opacity: 0.22), lineWidth: 1)
                )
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
                                .appFont(.system(size: 11, weight: .semibold))
                            Text(mode.rawValue)
                                .appFont(.caption.weight(.semibold))
                        }
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(
                            active ? AppTheme.cardBackground : Color.clear,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(active ? Color.primary.opacity(0.06) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(AppTheme.innerFill, in: Capsule())

            Spacer()

            if scopedStats.completed > 0 {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        showCompleted.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showCompleted ? "eye" : "eye.slash")
                            .appFont(.system(size: 11, weight: .medium))
                        Text("已完成 \(scopedStats.completed)")
                            .appFont(.caption.weight(.medium).monospacedDigit())
                    }
                    .foregroundStyle(showCompleted ? Color.secondary : AppTheme.brand)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(AppTheme.cardBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
    }

    // MARK: - Grouped Section Card

    private func section(_ group: ReminderGroup) -> some View {
        let allDone = group.pending.isEmpty && !group.completed.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(group.listName)
                    .appFont(.headline.weight(.bold))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if allDone {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .appFont(.system(size: 10, weight: .semibold))
                        Text("已清空")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.success)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.soft(AppTheme.success), in: Capsule())
                    .fixedSize()
                } else {
                    Text("剩 \(group.pending.count)")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(group.readableColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(group.color.opacity(0.14), in: Capsule())
                        .fixedSize()
                }

                Button {
                    quickCreateTarget = QuickCreateTarget(initialListID: group.listID)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .appFont(.system(size: 20))
                        .foregroundStyle(group.readableColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("在 \(group.listName) 新建待办")
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)

            if !group.pending.isEmpty {
                AppDashedDivider()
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
                    .transition(.opacity)

                    if index < group.pending.count - 1 {
                        AppDashedDivider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }

            if showCompleted, !group.completed.isEmpty {
                HStack(spacing: 8) {
                    Text("已完成 \(group.completed.count)")
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    AppDashedDivider()
                }
                .padding(.horizontal, 14)
                .padding(.top, group.pending.isEmpty ? 2 : 8)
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
                    .opacity(0.78)
                    .transition(.opacity)

                    if index < group.completed.count - 1 {
                        AppDashedDivider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .appCard(padding: 0, leftStripe: group.readableColor)
    }

    // MARK: - Unified Agenda Section (Calendar-style)

    @ViewBuilder
    private var agendaSection: some View {
        let pending = agendaPendingItems
        let completed = agendaCompletedItems

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "calendar")
                    .appFont(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.brand)
                Text("今日日程")
                    .appFont(.headline.weight(.bold))
                Spacer()
                if pending.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .appFont(.system(size: 10, weight: .semibold))
                        Text("已清空")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.success)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.soft(AppTheme.success), in: Capsule())
                } else {
                    Text("\(pending.count) 项待办")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.brand)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.soft(AppTheme.brand), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 10)

            AppDashedDivider()
                .padding(.horizontal, 14)

            if pending.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppTheme.success)
                    Text("今天所有待办均已完成")
                        .appFont(.subheadline)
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
                    .transition(.opacity)

                    if index < pending.count - 1 {
                        AppDashedDivider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
        }
        .padding(.bottom, 6)
        .appCard(padding: 0, leftStripe: AppTheme.brand)

        if showCompleted, !completed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .appFont(.subheadline)
                        .foregroundStyle(AppTheme.success)
                    Text("已完成")
                        .appFont(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(completed.count) 项")
                        .appFont(.caption.weight(.medium).monospacedDigit())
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
                    .opacity(0.78)
                    .transition(.opacity)

                    if index < completed.count - 1 {
                        Divider()
                            .padding(.leading, 48)
                            .padding(.trailing, 14)
                    }
                }
            }
            .padding(.bottom, 6)
            .appCard(padding: 0)
        }
    }

    private var emptyTodayCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(AppTheme.soft(AppTheme.success, opacity: 0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: "checkmark.seal.fill")
                    .appFont(.system(size: 32))
                    .foregroundStyle(AppTheme.success)
            }
            VStack(spacing: 6) {
                Text("今天没有待办")
                    .appFont(.headline.weight(.bold))
                Text("只显示截止于今天或今天应执行的重复提醒；点击右上角 + 可快速添加今日待办。")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
            HStack(spacing: 10) {
                Button {
                    quickCreateTarget = QuickCreateTarget(initialListID: selectedListID)
                } label: {
                    Label("新建待办", systemImage: "plus")
                }
                .buttonStyle(
                    TodayPrimaryPillButtonStyle(
                        tint: AppTheme.brand,
                        font: .subheadline.weight(.semibold),
                        horizontalPadding: 16,
                        verticalPadding: 9
                    )
                )

                Button {
                    openSystemReminders()
                } label: {
                    Text("系统提醒事项")
                }
                .buttonStyle(
                    TodaySecondaryPillButtonStyle(
                        font: .subheadline.weight(.semibold),
                        horizontalPadding: 16,
                        verticalPadding: 9
                    )
                )
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 16)
        .appCard(padding: 0)
    }

    /// 权限空态：居中留白 + 明确主次按钮
    private func permissionStateView(
        icon: String,
        title: String,
        message: String,
        primaryTitle: String,
        primaryAction: @escaping () -> Void,
        secondaryTitle: String? = nil,
        secondaryAction: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 0) {
            pageHeader
                .padding(.horizontal, 16)
                .padding(.top, 8)

            Spacer()

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(AppTheme.soft(AppTheme.brand, opacity: 0.12))
                        .frame(width: 72, height: 72)
                    Image(systemName: icon)
                        .appFont(.system(size: 30, weight: .medium))
                        .foregroundStyle(AppTheme.brand)
                }
                VStack(spacing: 6) {
                    Text(title)
                        .appFont(.headline.weight(.bold))
                    Text(message)
                        .appFont(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                VStack(spacing: 8) {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(AppPrimaryPillButtonStyle())
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(AppSecondaryPillButtonStyle())
                    }
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.pageBackground)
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

/// 待办行：未完成突出标题（15.5pt）+ 右侧逾期/时间标签，备注/重复/分类降为标题下辅助信息；
/// 已完成统一删除线 + 浅色收口，不再显示备注与时间。
private struct TodayTaskRow: View {
    let item: ReminderItem
    let done: Bool
    let showListBadge: Bool
    let circleColor: Color

    private var notesText: String {
        (item.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasMeta: Bool {
        !notesText.isEmpty || item.recurrenceLabel != nil || (showListBadge && !item.listName.isEmpty)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                if done {
                    Circle()
                        .fill(AppTheme.soft(AppTheme.success, opacity: 0.15))
                    Circle()
                        .strokeBorder(AppTheme.success, lineWidth: 1.7)
                    Image(systemName: "checkmark")
                        .appFont(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(AppTheme.success)
                } else {
                    Circle()
                        .strokeBorder(circleColor, lineWidth: 2.0)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .strikethrough(done, color: .secondary)
                    .appFont(.system(size: 15.5, weight: done ? .regular : .medium))
                    .foregroundStyle(done ? .secondary : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !done, hasMeta {
                    metaLine
                }
            }

            Spacer(minLength: 8)

            if !done, let timeTag = item.timeTag {
                timeBadge(timeTag)
            }
        }
        .padding(.vertical, done ? 9 : 10.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// 辅助信息行：分类徽标（仅清单模式）/ 重复标签 / 备注，统一弱化为次要文字
    private var metaLine: some View {
        HStack(spacing: 6) {
            if showListBadge, !item.listName.isEmpty {
                HStack(spacing: 3.5) {
                    Circle()
                        .fill(item.readableColor)
                        .frame(width: 5, height: 5)
                    Text(item.listName)
                        .appFont(.system(size: 11, weight: .semibold))
                        .foregroundStyle(item.readableColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(item.color.opacity(0.14), in: Capsule())
                .fixedSize()
            }

            if let recurrence = item.recurrenceLabel {
                HStack(spacing: 2.5) {
                    Image(systemName: "repeat")
                        .appFont(.system(size: 9.5, weight: .semibold))
                    Text(recurrence)
                        .appFont(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .fixedSize()
            }

            if !notesText.isEmpty {
                Text(notesText)
                    .appFont(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func timeBadge(_ text: String) -> some View {
        if item.isOverdue {
            // 逾期统一暖琥珀警示，醒目但不刺眼
            Text(text)
                .appFont(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(AppTheme.warning)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.soft(AppTheme.warning), in: Capsule())
                .lineLimit(1)
                .fixedSize()
        } else {
            Text(text)
                .appFont(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

// MARK: - Shared Chips & Pill Buttons

/// 统一分类/筛选胶囊：可选圆点 + 文案 + 尾部内容；选中态 = 语义色 16% 底 + 1pt 语义色描边
private struct TodayChip<Trailing: View>: View {
    let title: String
    let dotColor: Color?
    let accent: Color
    let isSelected: Bool
    let trailing: Trailing

    init(
        title: String,
        dotColor: Color? = nil,
        accent: Color,
        isSelected: Bool,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.dotColor = dotColor
        self.accent = accent
        self.isSelected = isSelected
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 5) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
            }
            Text(title)
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            trailing
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isSelected ? accent.opacity(0.16) : AppTheme.innerFill,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(isSelected ? accent : Color.clear, lineWidth: 1)
        )
        .contentShape(Capsule())
    }
}

/// 主操作胶囊按钮：语义色填充 + 白字
private struct TodayPrimaryPillButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    var font: AppFont = .caption.weight(.semibold)
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(font)
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(tint.opacity(configuration.isPressed ? 0.82 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 次操作胶囊按钮：浅灰底 + 主文字色，与主按钮形成一级/二级层次
private struct TodaySecondaryPillButtonStyle: ButtonStyle {
    var font: AppFont = .caption.weight(.semibold)
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(font)
            .foregroundStyle(.primary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                AppTheme.innerFill.opacity(configuration.isPressed ? 0.95 : 0.65),
                in: Capsule()
            )
            .contentShape(Capsule())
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
                .listRowBackground(AppTheme.cardBackground)

                if !listOptions.isEmpty {
                    Section("所属分类") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(listOptions) { option in
                                    let selected = selectedListID == option.id
                                    Button {
                                        withAnimation(.snappy(duration: 0.2)) {
                                            selectedListID = option.id
                                        }
                                    } label: {
                                        TodayChip(
                                            title: option.name,
                                            dotColor: option.readableColor,
                                            accent: option.readableColor,
                                            isSelected: selected
                                        ) {
                                            EmptyView()
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                Section("时间与重复") {
                    Toggle("设定具体时间", isOn: $includeDueTime)
                        .tint(AppTheme.brand)
                    // 开启后再展开时间选择器，减少初始表单高度
                    if includeDueTime {
                        DatePicker("提醒时间", selection: $dueTime, displayedComponents: .hourAndMinute)
                            .transition(.opacity)
                    }
                    Picker("重复", selection: $repeatOption) {
                        ForEach(ReminderRepeatOption.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .appFont(.footnote)
                            .foregroundStyle(AppTheme.danger)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .animation(.snappy(duration: 0.2), value: includeDueTime)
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
        .presentationDragIndicator(.visible)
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
