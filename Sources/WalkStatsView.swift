import SwiftUI

/// 遛狗统计页（方案 §11.6）：日/周/月分段、汇总卡、柱状图、轨迹重叠单图、全部提示、用药变化、记录
struct WalkStatsView: View {
    @ObservedObject var store: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")
    private static let coralRed = Color(hex: "#EF4444")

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
    // 列表行左滑删除：和主页同一套组件与语义
    @State private var swipedRowID: UUID?
    @State private var pendingSwipeDeleteID: UUID?
    @State private var showingSwipeDeleteConfirm = false
    @State private var showingSwipeGroupDelete = false

    /// 日聚合：63 天（够月视图的前 30 天），升序，最后一天是昨天
    private var walkDaily: [WalkDailyStat] {
        guard let pet = store.activePet else { return [] }
        return WalkActivityAnalyzer.analyze(
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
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
            LazyVStack(alignment: .leading, spacing: 12) {
                Picker("周期", selection: $period) {
                    ForEach(Period.allCases) { value in
                        Text(value.label).tag(value)
                    }
                }
                .pickerStyle(.segmented)

                if period == .day {
                    daySummaryCard
                    dayRecordsCard
                } else {
                    summaryCard(current: currentDays, previous: previousDays)
                    distanceBarsCard
                    routeOverlayCard
                }
                insightsCard
                medicationCard
                if period != .day {
                    periodRecordsCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationDestination(item: $detailTarget) { target in
            WalkSessionDetailView(
                store: store,
                sessionID: target.id,
                weightKg: effectiveWeightKg,
                walkCoefficient: WalkEnergyBalance.priorWalkCoefficient
            )
        }
        // 左滑删除的确认框，语义和详情页一致：同一次遛狗的多条记录先问删全部还是删这一条
        .confirmationDialog("删除这条记录？", isPresented: $showingSwipeDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                deleteSwipeTargets(group: false)
            }
        }
        .confirmationDialog("删除同一次遛狗的全部记录？", isPresented: $showingSwipeGroupDelete, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) {
                deleteSwipeTargets(group: true)
            }
            Button("只删这一条", role: .destructive) {
                deleteSwipeTargets(group: false)
            }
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
                    .font(.subheadline.weight(.bold))
                Spacer()
                if let change = changeText(currentSummary.totalDistanceM, previousSummary.totalDistanceM) {
                    Text("距离比上期 \(change)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(currentSummary.totalDistanceM >= previousSummary.totalDistanceM ? Self.mintGreen : Self.amberOrange)
                }
            }
            Text("合计 \(WalkActivityAnalyzer.distanceText(currentSummary.totalDistanceM)) · \(currentSummary.sessionCount) 次 · \(WalkFormat.duration(currentSummary.totalDuration))")
                .font(.title3.weight(.semibold))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                gridTile("次数", "\(currentSummary.sessionCount)")
                gridTile("总时长", WalkFormat.duration(currentSummary.totalDuration))
                gridTile("中高强度", WalkFormat.duration(currentSummary.totalIntensity))
                gridTile("日均距离", WalkActivityAnalyzer.distanceText(currentSummary.averageDailyDistanceM))
                gridTile("停留占比", currentSummary.stopShare.map { WalkActivityAnalyzer.percentText($0 * 100) } ?? "—")
                gridTile("峰值速度", currentSummary.peakSpeedMps > 0 ? String(format: "%.2f m/s", currentSummary.peakSpeedMps) : "—")
            }
            Text("只有手表和手机的记录计入中高强度和停留占比；补录的没有速度分区。没记录的日子不计次数和距离，标了「没遛」的按 0 计入日均。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func gridTile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.semibold))
                .monospacedDigit()
        }
    }

    /// 今天的汇总卡
    private var daySummaryCard: some View {
        let today = currentDays.last
        let sessions = store.walkSessions(for: store.activePet?.id ?? UUID(), on: Date())
        let distance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
        let duration = sessions.reduce(0) { $0 + $1.durationSeconds() }
        let intensity = sessions.reduce(0.0) { $0 + $1.moderatePlusSeconds }
        let trackedDuration = sessions.filter(\.hasSpeedZones).reduce(0.0) { $0 + $1.durationSeconds() }
        let stopSeconds = sessions.filter(\.hasSpeedZones).reduce(0.0) { $0 + $1.stopSeconds }
        let peak = sessions.compactMap { session -> Double? in
            session.speedHistogram.isEmpty ? nil : peakSpeedMps(session.speedHistogram)
        }.max() ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            Text("今天").font(.subheadline.weight(.bold))
            Text(sessions.isEmpty ? "还没有记录" : "合计 \(WalkActivityAnalyzer.distanceText(distance)) · \(sessions.count) 次 · \(WalkFormat.duration(duration))")
                .font(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 12) {
                gridTile("总距离", WalkActivityAnalyzer.distanceText(distance))
                gridTile("总时长", WalkFormat.duration(duration))
                gridTile("停留时长", WalkFormat.duration(stopSeconds))
                gridTile("平均移动速度", trackedDuration > 0 ? String(format: "%.2f m/s", distance / trackedDuration) : "—")
                gridTile("中高强度", WalkFormat.duration(intensity))
                gridTile("峰值速度", peak > 0 ? String(format: "%.2f m/s", peak) : "—")
            }
            let kcal = sessions.reduce(0) { $0 + $1.effectiveDistanceM / 1000 * WalkEnergyBalance.priorWalkCoefficient * effectiveWeightKg }
            if kcal > 0 {
                Text("粗估消耗 ≈ \(Int(kcal.rounded())) kcal（距离 × 遛狗系数 × 体重，误差可能在 10% 以上）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if today?.status == .restDay {
                Text("已标记这天没遛")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
                .font(.subheadline.weight(.bold))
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
                        .font(.caption2)
                    Text("基线中位数 \(WalkActivityAnalyzer.distanceText(baselineMedian))（此前 4 周）")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func dailyBar(_ day: WalkDailyStat, maxHeight: CGFloat, maxDistance: Double) -> some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            if day.status == .restDay {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: 16)
                    .overlay {
                        Text("没遛")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
            } else if day.distanceM > 0 {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Self.cobaltBlue.opacity(0.75))
                    .frame(height: max(6, maxHeight * day.distanceM / maxDistance))
            }
            Text(PetFeedingStore.shortDayLabel(for: PetFeedingStore.date(fromDayKey: day.dayKey) ?? Date()))
                .font(.caption2.monospacedDigit())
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
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        Text(week.label)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: maxHeight + 4)
            if let weeklyAverage {
                Text("完整周平均 \(WalkActivityAnalyzer.distanceText(weeklyAverage))")
                    .font(.caption2)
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
                .font(.subheadline.weight(.bold))
            if projections.isEmpty {
                Text("这段时期没有可画的路线。")
                    .font(.caption)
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("查看这条记录") {
                        detailTarget = WalkHomeView.DetailTarget(id: highlighted.session.id)
                    }
                    .font(.caption.weight(.semibold))
                } else {
                    Text("深浅按时间排，越近越深；点一条高亮，再点空白取消。只标最近一次的起点（绿）和终点（红）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: 提示与用药

    private var insightsCard: some View {
        let insights = WalkActivityAnalyzer.insights(
            walk: WalkActivityAnalyzer.analyze(
                sessions: store.walkSessions(for: store.activePet?.id ?? UUID()),
                restDayMarks: store.restDayMarks.filter { $0.petID == store.activePet?.id ?? UUID() },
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
                .font(.subheadline.weight(.bold))
            if insights.isEmpty {
                Text("没有要提示的。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(insights) { insight in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(insight.title)
                            .font(.caption.weight(.bold))
                        Text(insight.body)
                            .font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colors[insight.level]!.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var medicationCard: some View {
        let context = store.activePet.map {
            WalkActivityAnalyzer.medicationContext(medicalStore.walkMedicationPeriods(petID: $0.id, now: clockNow), now: clockNow)
        } ?? WalkMedicationContext(started: [], stopped: [], ongoing: [])
        return Group {
            if !context.started.isEmpty || !context.stopped.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("这段时间的用药变化（近 14 天）")
                        .font(.subheadline.weight(.bold))
                    ForEach(context.started, id: \.self) { change in
                        Text("\(Self.dayText(change.date))起 · \(change.name)")
                            .font(.caption)
                    }
                    ForEach(context.stopped, id: \.self) { change in
                        Text("\(Self.dayText(change.date))停 · \(change.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            }
        }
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
                .font(.subheadline.weight(.bold))
            if sessions.isEmpty {
                Text("今天没有记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sessions) { session in
                    WalkSwipeableRow(rowID: session.id, openRowID: $swipedRowID, onDelete: { handleSwipeDelete(session) }) {
                        recordRow(session)
                    }
                    if session.id != sessions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var periodRecordsCard: some View {
        let sessions = periodSessions.sorted { $0.startedAt > $1.startedAt }
        return VStack(alignment: .leading, spacing: 10) {
            Text("记录（\(sessions.count)）")
                .font(.subheadline.weight(.bold))
            ForEach(sessions) { session in
                recordRow(session)
                if session.id != sessions.last?.id {
                    Divider()
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func recordRow(_ session: WalkSession) -> some View {
        Button {
            detailTarget = WalkHomeView.DetailTarget(id: session.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(WalkFormat.time(session.startedAt))
                            .font(.subheadline.weight(.semibold))
                        Text(session.source.label)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Self.amberOrange.opacity(0.16), in: Capsule())
                    }
                    Text("\(WalkFormat.duration(session.durationSeconds())) · \(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                WalkIntensityPips(
                    moderatePlusSeconds: session.moderatePlusSeconds,
                    durationSeconds: session.durationSeconds()
                )
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: 列表行左滑删除

    /// 有同组记录先问「全部删除/只删这一条」，否则直接出确认框，和详情页的删除同一套语义
    private func handleSwipeDelete(_ session: WalkSession) {
        pendingSwipeDeleteID = session.id
        if session.groupID != nil,
           store.walkSessions.contains(where: { $0.groupID == session.groupID && $0.id != session.id }) {
            showingSwipeGroupDelete = true
        } else {
            showingSwipeDeleteConfirm = true
        }
    }

    private func deleteSwipeTargets(group: Bool) {
        guard let id = pendingSwipeDeleteID, let session = store.walkSession(id: id) else { return }
        let targets: [WalkSession] = (group && session.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session.groupID }
            : [session]
        for target in targets {
            store.deleteWalkSession(id: target.id)
        }
        pendingSwipeDeleteID = nil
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

    private static func dayText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: date)
    }
}

/// 统计页和页签共用的每分钟时钟
enum WalkHomeClock {
    static let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
}
