import SwiftUI

/// 遛狗统计页（方案 §11.6）：日/周/月/自定义分段、历史翻页、汇总卡、柱状图、轨迹重叠单图、全部提示、记录
struct WalkStatsView: View {
    @ObservedObject var store: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    enum Period: Int, CaseIterable, Identifiable {
        case day = 0
        case week = 1
        case month = 2
        case custom = 3

        var id: Int { rawValue }
        var label: String {
            switch self {
            case .day: return "日"
            case .week: return "周"
            case .month: return "月"
            case .custom: return "自定义"
            }
        }
    }

    private struct DateRange: Equatable {
        var start: Date // startOfDay, inclusive
        var end: Date   // startOfDay, inclusive

        var dayCount: Int {
            let diff = Calendar.current.dateComponents([.day], from: start, to: end).day ?? 0
            return max(1, diff + 1)
        }
    }

    @State private var period: Period = .week
    @State private var weekOffset: Int = 0
    @State private var monthOffset: Int = 0
    @State private var customStartDate: Date = {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return cal.date(byAdding: .day, value: -6, to: today) ?? today
    }()
    @State private var customEndDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var routeCache: [UUID: WalkRoute] = [:]
    @State private var highlightedRouteID: UUID?
    @State private var detailTarget: WalkHomeView.DetailTarget?
    @State private var clockNow = Date()
    // 列表行左滑删除：和主页同一套组件与语义；确认框由 WalkSwipeableRow 挂在删除按钮上
    @State private var swipedRowID: UUID?

    private static let monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    private static let rangeDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let rangeYearDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M/d"
        return formatter
    }()

    /// 当前宠物的强度口径：中高强度和速度分区按它的品种/年龄/体重算
    private var intensityProfile: WalkIntensityProfile {
        WalkIntensityProfile(pet: store.activePet, now: clockNow)
    }

    private var todayStart: Date {
        Calendar.current.startOfDay(for: clockNow)
    }

    /// 当前选中周期的起止日期（含首尾）
    private var currentRange: DateRange {
        let cal = Calendar.current
        let today = todayStart
        switch period {
        case .day:
            return DateRange(start: today, end: today)
        case .week:
            // 周一=0 … 周日=6
            let weekdayIndex = (cal.component(.weekday, from: today) + 5) % 7
            let thisMonday = cal.date(byAdding: .day, value: -weekdayIndex, to: today) ?? today
            let start = cal.date(byAdding: .day, value: weekOffset * 7, to: thisMonday) ?? thisMonday
            let end = cal.date(byAdding: .day, value: 6, to: start) ?? start
            return DateRange(start: start, end: end)
        case .month:
            let comps = cal.dateComponents([.year, .month], from: today)
            let thisMonthStart = cal.date(from: comps) ?? today
            let start = cal.date(byAdding: .month, value: monthOffset, to: thisMonthStart) ?? thisMonthStart
            let nextMonthStart = cal.date(byAdding: .month, value: 1, to: start) ?? start
            let end = cal.date(byAdding: .day, value: -1, to: nextMonthStart) ?? start
            return DateRange(start: start, end: end)
        case .custom:
            let a = cal.startOfDay(for: customStartDate)
            let b = cal.startOfDay(for: customEndDate)
            let rawStart = min(a, b)
            let rawEnd = max(a, b)
            let clampedEnd = min(rawEnd, today)
            let clampedStart = min(rawStart, clampedEnd)
            return DateRange(start: clampedStart, end: clampedEnd)
        }
    }

    /// 上一对比周期（环比用）
    private var previousRange: DateRange? {
        let cal = Calendar.current
        let range = currentRange
        switch period {
        case .day:
            return nil
        case .week:
            guard let prevEnd = cal.date(byAdding: .day, value: -1, to: range.start),
                  let prevStart = cal.date(byAdding: .day, value: -6, to: prevEnd) else { return nil }
            return DateRange(start: prevStart, end: prevEnd)
        case .month:
            let comps = cal.dateComponents([.year, .month], from: range.start)
            guard let monthStart = cal.date(from: comps),
                  let prevEnd = cal.date(byAdding: .day, value: -1, to: monthStart) else { return nil }
            let prevComps = cal.dateComponents([.year, .month], from: prevEnd)
            guard let prevStart = cal.date(from: prevComps) else { return nil }
            return DateRange(start: prevStart, end: prevEnd)
        case .custom:
            let span = range.dayCount
            guard let prevEnd = cal.date(byAdding: .day, value: -1, to: range.start),
                  let prevStart = cal.date(byAdding: .day, value: -(span - 1), to: prevEnd) else { return nil }
            return DateRange(start: prevStart, end: prevEnd)
        }
    }

    /// 当前周期的日聚合（含区间内每一天；未来日期在统计时自然为 unknown）
    private func dailyStats(for range: DateRange, clampToToday: Bool = false) -> [WalkDailyStat] {
        guard let pet = store.activePet else { return [] }
        let cal = Calendar.current
        let effectiveEnd = clampToToday ? min(range.end, todayStart) : range.end
        guard range.start <= effectiveEnd else { return [] }
        let sessionsByDay = Dictionary(grouping: store.walkSessions(for: pet.id), by: \.dayKey)
        let marksByDay = Dictionary(grouping: store.restDayMarks.filter { $0.petID == pet.id }, by: \.dayKey)
        let profile = intensityProfile
        var result: [WalkDailyStat] = []
        var cursor = range.start
        while cursor <= effectiveEnd {
            let key = PetFeedingStore.dayKey(for: cursor)
            result.append(WalkActivityAnalyzer.dailyStat(
                dayKey: key,
                sessions: sessionsByDay[key] ?? [],
                hasMark: !(marksByDay[key] ?? []).isEmpty,
                now: clockNow,
                profile: profile
            ))
            guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    /// 当前周期和环比周期的日聚合
    private var currentDays: [WalkDailyStat] {
        dailyStats(for: currentRange, clampToToday: false)
    }

    private var previousDays: [WalkDailyStat] {
        guard let previousRange else { return [] }
        return dailyStats(for: previousRange, clampToToday: false)
    }

    /// 当前周期标题（用于汇总卡和排便卡）
    private var periodTitleText: String {
        switch period {
        case .day:
            return "今天"
        case .week:
            if weekOffset == 0 { return "本周" }
            if weekOffset == -1 { return "上周" }
            return formatRangeText(currentRange)
        case .month:
            if monthOffset == 0 { return "本月" }
            if monthOffset == -1 { return "上月" }
            return Self.monthYearFormatter.string(from: currentRange.start)
        case .custom:
            return formatRangeText(currentRange)
        }
    }

    /// 当前周期副标题（日期区间文本）
    private var periodSubtitleText: String {
        switch period {
        case .day:
            return Self.rangeDayFormatter.string(from: todayStart)
        case .week:
            return formatRangeText(currentRange)
        case .month:
            return Self.monthYearFormatter.string(from: currentRange.start)
        case .custom:
            return "\(formatRangeText(currentRange))（\(currentRange.dayCount) 天）"
        }
    }

    private func formatRangeText(_ range: DateRange) -> String {
        let cal = Calendar.current
        let currentYear = cal.component(.year, from: todayStart)
        let startYear = cal.component(.year, from: range.start)
        let endYear = cal.component(.year, from: range.end)
        let startFormatter = (startYear != currentYear || startYear != endYear)
            ? Self.rangeYearDayFormatter
            : Self.rangeDayFormatter
        let endFormatter = (endYear != currentYear || startYear != endYear)
            ? Self.rangeYearDayFormatter
            : Self.rangeDayFormatter
        if cal.isDate(range.start, inSameDayAs: range.end) {
            return startFormatter.string(from: range.start)
        }
        return "\(startFormatter.string(from: range.start)) – \(endFormatter.string(from: range.end))"
    }

    var body: some View {
        Group {
            if store.activePet != nil {
                content
            } else {
                Text("还没有添加宠物")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("遛狗统计")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                Picker("周期", selection: $period) {
                    ForEach(Period.allCases) { value in
                        Text(value.label).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                if period == .week || period == .month {
                    periodNavigatorCard
                } else if period == .custom {
                    customRangeCard
                }

                if let batch = store.deletedWalksPendingUndo {
                    WalkUndoDeleteBanner(
                        count: batch.drafts.count,
                        onUndo: {
                            store.undoWalkDelete()
                            loadRoutes()
                        },
                        onDismiss: { store.dismissWalkUndo() }
                    )
                }

                if period == .day {
                    daySummaryCard
                    dayRecordsCard
                } else {
                    summaryCard(current: currentDays, previous: previousDays)
                    poopStatsCard
                    distanceBarsCard
                    routeOverlayCard
                }
                insightsCard
                if period != .day {
                    periodRecordsCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
        .navigationDestination(item: $detailTarget) { target in
            WalkSessionDetailView(
                store: store,
                sessionID: target.id,
                weightKg: effectiveWeightKg,
                walkCoefficient: calorieFactors.coefficient,
                walkCoefficientStd: calorieFactors.coefficientStd
            )
        }
        .onReceive(WalkHomeClock.timer) { now in
            clockNow = now
        }
        .onAppear {
            loadRoutes()
        }
        .onChange(of: period) { _, _ in
            loadRoutes()
            highlightedRouteID = nil
        }
        .onChange(of: weekOffset) { _, _ in
            loadRoutes()
            highlightedRouteID = nil
        }
        .onChange(of: monthOffset) { _, _ in
            loadRoutes()
            highlightedRouteID = nil
        }
        .onChange(of: customStartDate) { _, newStart in
            let cal = Calendar.current
            if cal.startOfDay(for: newStart) > cal.startOfDay(for: customEndDate) {
                customEndDate = min(cal.startOfDay(for: newStart), todayStart)
            }
            loadRoutes()
            highlightedRouteID = nil
        }
        .onChange(of: customEndDate) { _, newEnd in
            let cal = Calendar.current
            if cal.startOfDay(for: newEnd) < cal.startOfDay(for: customStartDate) {
                customStartDate = cal.startOfDay(for: newEnd)
            }
            loadRoutes()
            highlightedRouteID = nil
        }
    }

    // MARK: 历史周期导航 / 自定义区间

    private var periodNavigatorCard: some View {
        let canGoNext = period == .week ? weekOffset < 0 : monthOffset < 0
        return HStack(spacing: 12) {
            Button {
                if period == .week {
                    weekOffset -= 1
                } else {
                    monthOffset -= 1
                }
            } label: {
                Image(systemName: "chevron.left")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 32)
                    .background(AppTheme.innerFill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(period == .week ? "上一周" : "上一个月")

            Spacer(minLength: 4)

            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Text(periodTitleText)
                        .appFont(.subheadline.weight(.bold))
                    if canGoNext {
                        Button(period == .week ? "回本周" : "回本月") {
                            if period == .week {
                                weekOffset = 0
                            } else {
                                monthOffset = 0
                            }
                        }
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.12), in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
                Text(periodSubtitleText)
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Button {
                if period == .week {
                    weekOffset = min(0, weekOffset + 1)
                } else {
                    monthOffset = min(0, monthOffset + 1)
                }
            } label: {
                Image(systemName: "chevron.right")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 32)
                    .background(AppTheme.innerFill, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
            .opacity(canGoNext ? 1 : 0.35)
            .accessibilityLabel(period == .week ? "下一周" : "下一个月")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .stroke(AppTheme.cardBorder, lineWidth: 1)
        )
    }

    private var customRangeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自定义区间")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Text("共 \(currentRange.dayCount) 天 · 对比前 \(currentRange.dayCount) 天")
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("开始日期")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    DatePicker(
                        "开始日期",
                        selection: $customStartDate,
                        in: ...todayStart,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("结束日期")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    DatePicker(
                        "结束日期",
                        selection: $customEndDate,
                        in: min(customStartDate, todayStart)...todayStart,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .appCard()
    }

    // MARK: 汇总

    /// 一个周期里的汇总。计入口径见 §11.6：recorded 和 restDay 的日子，unknown 不计
    private struct PeriodSummary {
        var knownDays = 0
        var sessionCount = 0
        var trackedSessionCount = 0
        var totalDistanceM = 0.0
        var totalDuration: TimeInterval = 0
        var trackedDuration: TimeInterval = 0
        var totalIntensity: TimeInterval = 0
        var stopSeconds: TimeInterval = 0
        var peakSpeedMps: Double = 0

        var averageDailyDistanceM: Double {
            knownDays > 0 ? totalDistanceM / Double(knownDays) : 0
        }

        var stopShare: Double? {
            trackedDuration > 0 ? stopSeconds / trackedDuration : nil
        }
    }

    private func summary(_ days: [WalkDailyStat]) -> PeriodSummary {
        var result = PeriodSummary()
        for day in days {
            guard day.isKnown else { continue }
            result.knownDays += 1
            result.sessionCount += day.sessionCount
            result.trackedSessionCount += day.trackedSessionCount
            result.totalDistanceM += day.distanceM
            result.totalDuration += day.durationSeconds
            if let intensity = day.moderatePlusSeconds {
                result.totalIntensity += intensity
            }
            if let stopShare = day.stopShare, day.trackedSessionCount > 0 {
                // 每天的停留占比按当天手表/手机的时长加权
                result.stopSeconds += stopShare * day.durationSeconds
                result.trackedDuration += day.durationSeconds
            }
            if let peak = day.peakSpeedMps {
                result.peakSpeedMps = max(result.peakSpeedMps, peak)
            }
        }
        return result
    }

    private var effectiveWeightKg: Double {
        guard let pet = store.activePet else { return 0 }
        return store.weightAnalysis(for: pet).effective.value
    }

    /// 粗估消耗用的遛狗系数区间（§7.1 v3.4）：狗且已校准用后验，其余用先验
    private var calorieFactors: (coefficient: Double, coefficientStd: Double) {
        guard let pet = store.activePet, pet.species == .dog else {
            return (WalkEnergyBalance.priorWalkCoefficient, WalkEnergyBalance.priorCStd)
        }
        let weightAnalysis = store.weightAnalysis(for: pet)
        let factors = Dictionary(
            weightAnalysis.readings.map { ($0.entry.id, $0.factor) },
            uniquingKeysWith: { current, _ in current }
        )
        let analysis = WalkEnergyBalanceAnalyzer.analyze(
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
            feedingLogs: store.logs.filter { $0.petID == pet.id },
            weightEntries: weightAnalysis.readings.map(\.entry),
            weightFactors: factors,
            pet: pet,
            now: clockNow
        )
        return WalkEnergyBalance.displayFactors(analysis)
    }

    /// 粗估文案里的主语：「狗 ≈ 6–8 kcal」
    private var subjectLabel: String {
        store.activePet?.species.shortLabel ?? "狗"
    }

    /// 环比文本：上期有数据才显示
    private func changeText(_ current: Double, _ previous: Double?) -> String? {
        guard let previous, previous > 0, current > 0 else { return nil }
        let percent = (current - previous) / previous * 100
        if abs(percent) < 1 { return "与上期持平" }
        return String(format: "%+.0f%%", percent)
    }

    // MARK: 卡片

    /// 周和月的汇总卡
    private func summaryCard(current: [WalkDailyStat], previous: [WalkDailyStat]) -> some View {
        let currentSummary = summary(current)
        let previousSummary = summary(previous)
        let columns = [
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
            GridItem(.flexible(), alignment: .leading),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(periodTitleText)
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                if let change = changeText(currentSummary.totalDistanceM, previousSummary.totalDistanceM) {
                    Text("距离比上期 \(change)")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(currentSummary.totalDistanceM >= previousSummary.totalDistanceM ? Self.mintGreen : Self.amberOrange)
                }
            }
            Text("合计 \(WalkActivityAnalyzer.distanceText(currentSummary.totalDistanceM)) · \(currentSummary.sessionCount) 次 · \(WalkFormat.duration(currentSummary.totalDuration))")
                .appFont(.title3.weight(.semibold))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                gridTile("次数", "\(currentSummary.sessionCount)")
                gridTile("总时长", WalkFormat.duration(currentSummary.totalDuration))
                gridTile("中高强度", WalkFormat.duration(currentSummary.totalIntensity))
                gridTile("日均距离", WalkActivityAnalyzer.distanceText(currentSummary.averageDailyDistanceM))
                gridTile("停留占比", currentSummary.stopShare.map { WalkActivityAnalyzer.percentText($0 * 100) } ?? "—")
                gridTile("峰值速度", currentSummary.peakSpeedMps > 0 ? String(format: "%.2f m/s", currentSummary.peakSpeedMps) : "—")
            }
            Text("只有手表和手机的记录计入中高强度和停留占比；补录的没有速度分区。没记录的日子不计次数和距离，标了「没遛」的按 0 计入日均。")
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            Text(intensityProfile.thresholdSummaryText)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
        .appCard()
    }

    private func gridTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .appFont(.body.weight(.semibold).monospacedDigit())
        }
    }

    /// 当前周期里的排便日统计（截断至今天，避免显示未来空柱）
    private var poopDailyStats: [WalkDailyStat] {
        dailyStats(for: currentRange, clampToToday: true)
    }

    /// 排便汇总行：总次数 + 硬/软/稀/未标 分布
    private func poopBreakdownSummary(total: Int, hard: Int, soft: Int, watery: Int, unmarked: Int) -> some View {
        HStack(spacing: 6) {
            Text("💩")
                .appFont(.caption)
            Text("排便 \(total) 次")
                .appFont(.caption.weight(.semibold).monospacedDigit())
            if total > 0 {
                poopCountChip("硬 \(hard)", color: Self.mintGreen, active: hard > 0)
                poopCountChip("软 \(soft)", color: Self.amberOrange, active: soft > 0)
                poopCountChip("稀 \(watery)", color: Self.coralRed, active: watery > 0)
                if unmarked > 0 {
                    poopCountChip("未标 \(unmarked)", color: AppTheme.neutralData, active: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func poopCountChip(_ text: String, color: Color, active: Bool) -> some View {
        Text(text)
            .appFont(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(active ? color : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(active ? AppTheme.soft(color, opacity: 0.14) : AppTheme.innerFill, in: Capsule())
    }

    /// 排便统计卡：堆叠柱状图 + 每日明细（硬/软/稀）
    private var poopStatsCard: some View {
        let days = poopDailyStats
        let total = days.reduce(0) { $0 + $1.poopCount }
        let hard = days.reduce(0) { $0 + $1.poopHardCount }
        let soft = days.reduce(0) { $0 + $1.poopSoftCount }
        let watery = days.reduce(0) { $0 + $1.poopWateryCount }
        let unmarked = days.reduce(0) { $0 + $1.poopUnmarkedCount }
        let maxCount = max(days.map(\.poopCount).max() ?? 0, 1)
        let maxBarHeight: CGFloat = 84
        let isCompact = days.count > 10
        let detailDays = (days.count <= 10 ? days : days.filter { $0.poopCount > 0 }).reversed()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("每日排便")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Text(periodSubtitleText)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            poopBreakdownSummary(total: total, hard: hard, soft: soft, watery: watery, unmarked: unmarked)

            if total == 0 {
                Text("这段时期还没有排便记录。遛狗时点「便」或在补录/编辑里勾选硬、软、稀即可统计。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                // 堆叠柱状图
                HStack(alignment: .bottom, spacing: isCompact ? 3 : 8) {
                    ForEach(days, id: \.dayKey) { day in
                        poopStackedBar(day, maxHeight: maxBarHeight, maxCount: maxCount, compact: isCompact)
                    }
                }
                .frame(height: maxBarHeight + 34)

                // 图例
                HStack(spacing: 12) {
                    poopLegendItem("硬", color: Self.mintGreen)
                    poopLegendItem("软", color: Self.amberOrange)
                    poopLegendItem("稀", color: Self.coralRed)
                    if unmarked > 0 {
                        poopLegendItem("未标", color: AppTheme.neutralData)
                    }
                    Spacer()
                }

                Divider()

                // 每日明细
                VStack(spacing: 6) {
                    ForEach(Array(detailDays), id: \.dayKey) { day in
                        HStack(spacing: 8) {
                            Text(poopDayLabel(day.dayKey))
                                .appFont(.caption.weight(.medium).monospacedDigit())
                                .frame(width: 56, alignment: .leading)
                            Text("\(day.poopCount) 次")
                                .appFont(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(day.poopCount > 0 ? Color.primary : Color.secondary)
                                .frame(width: 36, alignment: .trailing)
                            if day.poopCount > 0 {
                                HStack(spacing: 4) {
                                    poopCountChip("硬 \(day.poopHardCount)", color: Self.mintGreen, active: day.poopHardCount > 0)
                                    poopCountChip("软 \(day.poopSoftCount)", color: Self.amberOrange, active: day.poopSoftCount > 0)
                                    poopCountChip("稀 \(day.poopWateryCount)", color: Self.coralRed, active: day.poopWateryCount > 0)
                                    if day.poopUnmarkedCount > 0 {
                                        poopCountChip("未标 \(day.poopUnmarkedCount)", color: AppTheme.neutralData, active: true)
                                    }
                                }
                            } else {
                                Text("无记录")
                                    .appFont(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .appCard()
    }

    private func poopStackedBar(_ day: WalkDailyStat, maxHeight: CGFloat, maxCount: Int, compact: Bool) -> some View {
        let totalHeight = day.poopCount > 0 ? max(8, maxHeight * CGFloat(day.poopCount) / CGFloat(maxCount)) : 0
        func segmentHeight(_ count: Int) -> CGFloat {
            guard day.poopCount > 0, count > 0 else { return 0 }
            return max(2, totalHeight * CGFloat(count) / CGFloat(day.poopCount))
        }
        return VStack(spacing: 3) {
            Spacer(minLength: 0)
            if day.poopCount > 0 {
                if !compact {
                    Text("\(day.poopCount)")
                        .appFont(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    if day.poopUnmarkedCount > 0 {
                        Rectangle()
                            .fill(AppTheme.neutralData)
                            .frame(height: segmentHeight(day.poopUnmarkedCount))
                    }
                    if day.poopWateryCount > 0 {
                        Rectangle()
                            .fill(Self.coralRed)
                            .frame(height: segmentHeight(day.poopWateryCount))
                    }
                    if day.poopSoftCount > 0 {
                        Rectangle()
                            .fill(Self.amberOrange)
                            .frame(height: segmentHeight(day.poopSoftCount))
                    }
                    if day.poopHardCount > 0 {
                        Rectangle()
                            .fill(Self.mintGreen)
                            .frame(height: segmentHeight(day.poopHardCount))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: compact ? 2 : 4, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 2)
                    .fill(AppTheme.innerFill)
                    .frame(height: 3)
            }
            if !compact {
                Text(poopShortAxisLabel(day.dayKey))
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func poopLegendItem(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func poopShortAxisLabel(_ dayKey: String) -> String {
        guard let date = PetFeedingStore.date(fromDayKey: dayKey) else { return "" }
        if Calendar.current.isDateInToday(date) { return "今天" }
        return PetFeedingStore.shortDayLabel(for: date)
    }

    private func poopDayLabel(_ dayKey: String) -> String {
        guard let date = PetFeedingStore.date(fromDayKey: dayKey) else { return dayKey }
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d E"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: date)
    }

    /// 今天的汇总卡
    private var daySummaryCard: some View {
        let today = currentDays.last
        let sessions = store.walkSessions(for: store.activePet?.id ?? UUID(), on: Date())
        let distance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
        let duration = sessions.reduce(0) { $0 + $1.durationSeconds() }
        let intensity = sessions.reduce(0.0) { $0 + $1.moderatePlusSeconds(profile: intensityProfile) }
        let trackedDuration = sessions.filter(\.hasSpeedData).reduce(0.0) { $0 + $1.durationSeconds() }
        let stopSeconds = sessions.filter(\.hasSpeedData).reduce(0.0) { $0 + $1.stopSeconds }
        let peak = sessions.compactMap { session -> Double? in
            session.speedHistogram.isEmpty ? nil : peakSpeedMps(session.speedHistogram)
        }.max() ?? 0
        let poopTotal = sessions.reduce(0) { $0 + $1.poopCount }
        let poopHard = sessions.reduce(0) { $0 + $1.poopCount(of: .hard) }
        let poopSoft = sessions.reduce(0) { $0 + $1.poopCount(of: .soft) }
        let poopWatery = sessions.reduce(0) { $0 + $1.poopCount(of: .watery) }
        let poopUnmarked = sessions.reduce(0) { $0 + $1.poopUnmarkedCount }
        return VStack(alignment: .leading, spacing: 12) {
            Text("今天").appFont(.subheadline.weight(.bold))
            Text(sessions.isEmpty ? "还没有记录" : "合计 \(WalkActivityAnalyzer.distanceText(distance)) · \(sessions.count) 次 · \(WalkFormat.duration(duration))")
                .appFont(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                gridTile("总距离", WalkActivityAnalyzer.distanceText(distance))
                gridTile("总时长", WalkFormat.duration(duration))
                gridTile("停留时长", WalkFormat.duration(stopSeconds))
                gridTile("平均移动速度", trackedDuration > 0 ? String(format: "%.2f m/s", distance / trackedDuration) : "—")
                gridTile("中高强度", WalkFormat.duration(intensity))
                gridTile("峰值速度", peak > 0 ? String(format: "%.2f m/s", peak) : "—")
            }
            if poopTotal > 0 || !sessions.isEmpty {
                Divider()
                poopBreakdownSummary(total: poopTotal, hard: poopHard, soft: poopSoft, watery: poopWatery, unmarked: poopUnmarked)
            }
            // 粗估消耗带主语和区间（§7.1 v3.4），当日距离求和后套同一套系数
            let dayDistance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
            if dayDistance > 0 {
                if let range = WalkEnergyBalance.walkKcalRange(
                    distanceM: dayDistance,
                    weightKg: effectiveWeightKg,
                    coefficient: calorieFactors.coefficient,
                    coefficientStd: calorieFactors.coefficientStd
                ) {
                    Text("\(subjectLabel) ≈ \(WalkEnergyBalance.walkKcalText(range: range)) · 粗估，不计入热量环")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("补上体重后可估算消耗")
                        .appFont(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            if today?.status == .restDay {
                Text("已标记这天没遛")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .appCard()
    }

    /// 每日距离柱状图：没遛画空槽，没记录留空，基线中位数虚线
    private var distanceBarsCard: some View {
        let days = currentDays
        let known = days.filter(\.isKnown)
        let baselineMedian = WalkActivityAnalyzer.median(known.map(\.distanceM))
        let maxHeight: CGFloat = 96
        let maxDistance = max(days.map(\.distanceM).max() ?? 0, 1)
        let showDailyBars = period == .week || (period == .custom && days.count <= 14)
        return VStack(alignment: .leading, spacing: 10) {
            Text(showDailyBars ? "每日距离" : "每周距离")
                .appFont(.subheadline.weight(.bold))
            if showDailyBars {
                if days.count > 7 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(days, id: \.dayKey) { day in
                                dailyBar(day, maxHeight: maxHeight, maxDistance: maxDistance)
                                    .frame(width: 40)
                            }
                        }
                        .frame(height: maxHeight + 20)
                    }
                } else {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(days, id: \.dayKey) { day in
                            dailyBar(day, maxHeight: maxHeight, maxDistance: maxDistance)
                        }
                    }
                    .frame(height: maxHeight + 20)
                }
            } else {
                monthlyWeekBars(maxHeight: maxHeight)
            }
            if let baselineMedian, baselineMedian > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "line.diagonal")
                        .appFont(.caption2)
                    Text("周期内已知日中位数 \(WalkActivityAnalyzer.distanceText(baselineMedian))")
                        .appFont(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .appCard()
    }

    private func dailyBar(_ day: WalkDailyStat, maxHeight: CGFloat, maxDistance: Double) -> some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            if day.status == .restDay {
                RoundedRectangle(cornerRadius: 4)
                    .fill(AppTheme.innerFill)
                    .frame(height: 16)
                    .overlay {
                        Text("没遛")
                            .appFont(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
            } else if day.distanceM > 0 {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Self.cobaltBlue.opacity(0.75))
                    .frame(height: max(6, maxHeight * day.distanceM / maxDistance))
            }
            Text(PetFeedingStore.shortDayLabel(for: PetFeedingStore.date(fromDayKey: day.dayKey) ?? Date()))
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// 月视图/长自定义区间：按自然周（周一到周日）聚合每周距离柱
    private func monthlyWeekBars(maxHeight: CGFloat) -> some View {
        let days = currentDays
        var weeks: [(label: String, distance: Double, complete: Bool, inProgress: Bool)] = []
        var bucket: [WalkDailyStat] = []
        for day in days {
            bucket.append(day)
            let date = PetFeedingStore.date(fromDayKey: day.dayKey) ?? Date()
            // 周一=0 … 周日=6
            let weekdayIndex = (Calendar.current.component(.weekday, from: date) + 5) % 7
            if weekdayIndex == 6 {
                weeks.append(weekBucket(bucket))
                bucket = []
            }
        }
        if !bucket.isEmpty {
            weeks.append(weekBucket(bucket))
        }
        let complete = weeks.filter(\.complete)
        let weeklyAverage = complete.isEmpty ? nil : complete.map(\.distance).reduce(0, +) / Double(complete.count)
        let maxDistance = max(weeks.map(\.distance).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        if week.inProgress && week.distance <= 0 {
                            Text("进行中")
                                .appFont(.system(size: 9))
                                .foregroundStyle(.secondary)
                        } else if week.distance > 0 {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Self.cobaltBlue.opacity(week.complete ? 0.75 : 0.45))
                                .frame(height: max(6, maxHeight * week.distance / maxDistance))
                        } else {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(AppTheme.innerFill)
                                .frame(height: 3)
                        }
                        Text(week.label)
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: maxHeight + 20)
            if let weeklyAverage {
                Text("完整周平均 \(WalkActivityAnalyzer.distanceText(weeklyAverage))")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func weekBucket(_ days: [WalkDailyStat]) -> (label: String, distance: Double, complete: Bool, inProgress: Bool) {
        guard let first = days.first, let last = days.last else { return ("", 0, false, false) }
        let firstDate = PetFeedingStore.date(fromDayKey: first.dayKey) ?? Date()
        let lastDate = PetFeedingStore.date(fromDayKey: last.dayKey) ?? firstDate
        let distance = days.filter(\.isKnown).reduce(0) { $0 + $1.distanceM }
        let inProgress = lastDate >= todayStart && days.count < 7
        // 只有从周一排到周日的完整周才计入周均
        return (Self.shortDateFormatter.string(from: firstDate), distance, days.count == 7, inProgress)
    }

    // MARK: 轨迹重叠

    /// 周期内所有路线按同一包围盒叠在一张图上，按时间从浅到深（§11.6）
    private var routeOverlayCard: some View {
        let sessions = periodSessions
        let projections = sessions.compactMap { session -> (session: WalkSession, projection: WalkRouteProjection)? in
            guard let route = routeCache[session.id], route.pointCount >= 2,
                  let projection = WalkRouteProjection(route: route) else { return nil }
            return (session, projection)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("轨迹重叠")
                .appFont(.subheadline.weight(.bold))
            if projections.isEmpty {
                Text("这段时期没有可画的路线。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                let bounds = WalkRouteProjection.unionBounds(projections.map(\.projection))!
                let sorted = projections.sorted { $0.session.startedAt < $1.session.startedAt }
                GeometryReader { proxy in
                    ZStack {
                        ForEach(Array(sorted.enumerated()), id: \.element.session.id) { index, item in
                            let isHighlighted = highlightedRouteID == item.session.id
                            let shade = Double(index) / Double(max(sorted.count - 1, 1))
                            WalkRouteShape(projection: item.projection, in: CGRect(origin: .zero, size: proxy.size), inset: 8)
                                .stroke(
                                    isHighlighted ? Self.cobaltBlue : Self.cobaltBlue.opacity(0.25 + 0.55 * shade),
                                    style: StrokeStyle(lineWidth: isHighlighted ? 3 : 1.6, lineCap: .round, lineJoin: .round)
                                )
                                .onTapGesture {
                                    highlightedRouteID = isHighlighted ? nil : item.session.id
                                }
                        }
                        if let highlighted = sorted.first(where: { $0.session.id == highlightedRouteID }) {
                            WalkRouteEndpoints(projection: highlighted.projection, inset: 8, diameter: 7)
                        }
                    }
                }
                .frame(height: 240)
                if let highlighted = sorted.first(where: { $0.session.id == highlightedRouteID }) {
                    Text("\(Self.noticeTime(highlighted.session.startedAt)) · \(WalkActivityAnalyzer.distanceText(highlighted.session.effectiveDistanceM)) · 点空白处取消")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Button("查看这条记录") {
                        detailTarget = WalkHomeView.DetailTarget(id: highlighted.session.id)
                    }
                    .appFont(.caption.weight(.semibold))
                } else {
                    Text("深浅按时间排，越近越深；点一条高亮，再点空白取消。只标最近一次的起点（绿）和终点（红）。")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .appCard()
    }

    // MARK: 提示与用药

    private var insightsCard: some View {
        let insights = WalkActivityAnalyzer.insights(
            walk: WalkActivityAnalyzer.analyze(
                sessions: store.walkSessions(for: store.activePet?.id ?? UUID()),
                restDayMarks: store.restDayMarks.filter { $0.petID == store.activePet?.id ?? UUID() },
                profile: intensityProfile,
                now: clockNow
            ),
            intake: WalkActivityAnalyzer.intakeComparison(
                feedingLogs: store.logs.filter { $0.petID == store.activePet?.id ?? UUID() },
                now: clockNow
            ),
            weightTrend: store.activePet.map { store.weightAnalysis(for: $0).trend },
            medications: store.activePet.map { medicalStore.walkMedicationPeriods(petID: $0.id, now: clockNow) } ?? [],
            now: clockNow
        )
        let colors: [WalkInsight.Level: Color] = [.blue: Self.cobaltBlue, .orange: Self.amberOrange, .red: Self.coralRed]
        return VStack(alignment: .leading, spacing: 10) {
            Text("提示")
                .appFont(.subheadline.weight(.bold))
            if insights.isEmpty {
                Text("没有要提示的。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(insights) { insight in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(insight.title)
                            .appFont(.caption.weight(.bold))
                        Text(insight.body)
                            .appFont(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colors[insight.level]!.opacity(0.10), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                }
            }
        }
        .appCard()
    }

    // MARK: 记录

    private var periodSessions: [WalkSession] {
        guard let pet = store.activePet else { return [] }
        let range = currentRange
        let startKey = PetFeedingStore.dayKey(for: range.start)
        let endKey = PetFeedingStore.dayKey(for: range.end)
        return store.walkSessions(for: pet.id).filter {
            $0.dayKey >= startKey && $0.dayKey <= endKey
        }
    }

    private var dayRecordsCard: some View {
        let sessions = periodSessions.sorted { $0.startedAt > $1.startedAt }
        return VStack(alignment: .leading, spacing: 10) {
            Text("当日记录")
                .appFont(.subheadline.weight(.bold))
            if sessions.isEmpty {
                Text("今天没有记录。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sessions) { session in
                    WalkSwipeableRow(
                        rowID: session.id,
                        openRowID: $swipedRowID,
                        hasGroupPeers: hasGroupPeers(session),
                        onTap: { detailTarget = WalkHomeView.DetailTarget(id: session.id) },
                        onDelete: { applyToGroup in deleteSession(session, applyToGroup: applyToGroup) }
                    ) {
                        recordRow(session)
                    }
                    if session.id != sessions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .appCard()
    }

    private var periodRecordsCard: some View {
        let sessions = periodSessions.sorted { $0.startedAt > $1.startedAt }
        return VStack(alignment: .leading, spacing: 10) {
            Text("记录（\(sessions.count)）")
                .appFont(.subheadline.weight(.bold))
            if sessions.isEmpty {
                Text("这段时期没有记录。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sessions) { session in
                    WalkSwipeableRow(
                        rowID: session.id,
                        openRowID: $swipedRowID,
                        hasGroupPeers: hasGroupPeers(session),
                        onTap: { detailTarget = WalkHomeView.DetailTarget(id: session.id) },
                        onDelete: { applyToGroup in deleteSession(session, applyToGroup: applyToGroup) }
                    ) {
                        recordRow(session)
                    }
                    if session.id != sessions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .appCard()
    }

    private func recordRow(_ session: WalkSession) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(WalkFormat.time(session.startedAt))
                        .appFont(.subheadline.weight(.semibold))
                    AppBadge(text: session.source.label, color: AppTheme.deviceBadge)
                }
                Text("\(WalkFormat.duration(session.durationSeconds())) · \(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            WalkIntensityPips(
                moderatePlusSeconds: session.moderatePlusSeconds(profile: intensityProfile),
                durationSeconds: session.durationSeconds()
            )
            Image(systemName: "chevron.right")
                .appFont(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: 列表行左滑删除

    /// 这条记录有没有同组的其他记录：有就先问删全部还是只删这一条
    private func hasGroupPeers(_ session: WalkSession) -> Bool {
        guard let groupID = session.groupID else { return false }
        return store.walkSessions.contains { $0.groupID == groupID && $0.id != session.id }
    }

    private func deleteSession(_ session: WalkSession, applyToGroup: Bool) {
        let targets: [WalkSession] = (applyToGroup && session.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session.groupID }
            : [session]
        store.deleteWalkSessionsPendingUndo(ids: targets.map(\.id))
        swipedRowID = nil
        loadRoutes()
    }

    // MARK: 工具

    private func loadRoutes() {
        let sessions = periodSessions
        var cache = routeCache.filter { key, _ in sessions.contains { $0.id == key } }
        for session in sessions where cache[session.id] == nil {
            if session.endedAt != nil, let route = store.route(for: session.id) {
                cache[session.id] = route
            }
        }
        routeCache = cache
    }

    private static func noticeTime(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return WalkFormat.time(date)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: date)
    }
}

/// 统计页和页签共用的每分钟时钟
enum WalkHomeClock {
    static let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
}
