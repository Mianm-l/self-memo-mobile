import SwiftUI

/// 遛狗统计页（方案 §11.6）：日/周/月分段、汇总卡、柱状图、轨迹重叠单图、全部提示、记录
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

        var id: Int { rawValue }
        var label: String {
            switch self {
            case .day: return "日"
            case .week: return "周"
            case .month: return "月"
            }
        }
    }

    @State private var period: Period = .week
    @State private var routeCache: [UUID: WalkRoute] = [:]
    @State private var highlightedRouteID: UUID?
    @State private var detailTarget: WalkHomeView.DetailTarget?
    @State private var clockNow = Date()
    // 列表行左滑删除：和主页同一套组件与语义；确认框由 WalkSwipeableRow 挂在删除按钮上
    @State private var swipedRowID: UUID?

    /// 当前宠物的强度口径：中高强度和速度分区按它的品种/年龄/体重算
    private var intensityProfile: WalkIntensityProfile {
        WalkIntensityProfile(pet: store.activePet, now: clockNow)
    }

    /// 日聚合：63 天（够月视图的前 30 天），升序，最后一天是昨天
    private var walkDaily: [WalkDailyStat] {
        guard let pet = store.activePet else { return [] }
        return WalkActivityAnalyzer.analyze(
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
            profile: WalkIntensityProfile(pet: pet, now: clockNow),
            now: clockNow
        ).daily
    }

    /// 当前周期和环比周期的日聚合
    private var currentDays: [WalkDailyStat] {
        let daily = walkDaily
        switch period {
        case .day: return Array(daily.suffix(1))
        case .week: return Array(daily.suffix(7))
        case .month: return Array(daily.suffix(30))
        }
    }

    private var previousDays: [WalkDailyStat] {
        let daily = walkDaily
        switch period {
        case .day: return []
        case .week: return Array(daily.suffix(14).prefix(7))
        case .month: return Array(daily.suffix(60).prefix(30))
        }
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
                Text(period == .week ? "近 7 天" : "近 30 天")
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

    /// 一个周期里的排便日统计（包含今天，确保刚记录的排便立刻可见）
    private var poopDailyStats: [WalkDailyStat] {
        guard let pet = store.activePet else { return [] }
        let span = period == .week ? 7 : 30
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: clockNow)
        let sessionsByDay = Dictionary(grouping: store.walkSessions(for: pet.id), by: \.dayKey)
        var result: [WalkDailyStat] = []
        for offset in stride(from: span - 1, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = PetFeedingStore.dayKey(for: day)
            result.append(WalkActivityAnalyzer.dailyStat(
                dayKey: key,
                sessions: sessionsByDay[key] ?? [],
                hasMark: false,
                now: clockNow,
                profile: intensityProfile
            ))
        }
        return result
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
        let detailDays = (period == .week ? days : days.filter { $0.poopCount > 0 }).reversed()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("每日排便")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Text(period == .week ? "近 7 天（含今天）" : "近 30 天（含今天）")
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
                HStack(alignment: .bottom, spacing: period == .week ? 8 : 3) {
                    ForEach(days, id: \.dayKey) { day in
                        poopStackedBar(day, maxHeight: maxBarHeight, maxCount: maxCount, compact: period == .month)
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
        let weekColumns = period == .month ? monthlyWeekBars(maxHeight: maxHeight) : nil
        return VStack(alignment: .leading, spacing: 10) {
            Text(period == .week ? "每日距离" : "每周距离")
                .appFont(.subheadline.weight(.bold))
            if period == .week {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(days, id: \.dayKey) { day in
                        dailyBar(day, maxHeight: maxHeight, maxDistance: maxDistance)
                    }
                }
                .frame(height: maxHeight + 4)
            } else if let weekColumns {
                weekColumns
            }
            if let baselineMedian, baselineMedian > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "line.diagonal")
                        .appFont(.caption2)
                    Text("基线中位数 \(WalkActivityAnalyzer.distanceText(baselineMedian))（此前 4 周）")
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

    /// 月视图：完整自然周（周一到周日）的每周距离柱；本周未满不计入
    private func monthlyWeekBars(maxHeight: CGFloat) -> some View {
        let days = currentDays
        var weeks: [(label: String, distance: Double, complete: Bool)] = []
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
        let maxDistance = max(complete.map(\.distance).max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    VStack(spacing: 4) {
                        Spacer(minLength: 0)
                        if week.complete {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Self.cobaltBlue.opacity(0.75))
                                .frame(height: max(6, maxHeight * week.distance / maxDistance))
                        } else {
                            Text("进行中")
                                .appFont(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        Text(week.label)
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: maxHeight + 4)
            if let weeklyAverage {
                Text("完整周平均 \(WalkActivityAnalyzer.distanceText(weeklyAverage))")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func weekBucket(_ days: [WalkDailyStat]) -> (label: String, distance: Double, complete: Bool) {
        guard let first = days.first else { return ("", 0, false) }
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        formatter.locale = Locale(identifier: "zh_CN")
        let distance = days.filter(\.isKnown).reduce(0) { $0 + $1.distanceM }
        // 只有从周一排到周日的完整周才计入周均
        return (formatter.string(from: PetFeedingStore.date(fromDayKey: first.dayKey) ?? Date()), distance, days.count == 7)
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
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let span = period == .week ? 7 : 30
        let start = calendar.date(byAdding: .day, value: -(span - 1), to: today)!
        return store.walkSessions(for: pet.id).filter {
            period == .day ? calendar.isDateInToday($0.startedAt) : $0.startedAt >= start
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
