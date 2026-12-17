import Charts
import SwiftUI

/// 波动带的一格：某次读数到下一次读数之间，有效体重 ± 正常波动带
private struct WeightBandSegment: Identifiable {
    let id: UUID
    let start: Date
    let end: Date
    let lower: Double
    let upper: Double
}

/// 体重趋势详情页：有效体重的周对周结论、图表、判定依据与历次记录
struct PetWeightTrendView: View {
    @ObservedObject var store: PetFeedingStore
    let initialPetID: UUID

    private enum ChartRange: String, CaseIterable, Identifiable {
        case week
        case month
        case all

        var id: String { rawValue }

        var label: String {
            switch self {
            case .week: return "7 天"
            case .month: return "30 天"
            case .all: return "全部"
            }
        }

        var days: Int? {
            switch self {
            case .week: return 7
            case .month: return 30
            case .all: return nil
            }
        }
    }

    @State private var selectedPetID: UUID?
    @State private var range: ChartRange = .month
    @State private var selectedDate: Date?
    @State private var showAllHistory = false
    @State private var logTarget: WeightLogTarget?

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    /// 建议的每日目标与当前目标相差达到该比例时提示更新
    private static let targetSyncThreshold = 0.02
    /// 历次称重默认只展示最近这么多条，避免长历史一次性铺开
    private static let historyPreviewCount = 20

    private var pet: PetProfile? {
        let wantedID = selectedPetID ?? initialPetID
        return store.pets.first(where: { $0.id == wantedID }) ?? store.activePet
    }

    /// 当前范围的起始时刻；「全部」为 nil
    private var rangeStartDate: Date? {
        guard let days = range.days else { return nil }
        return Calendar.current.startOfDay(for: Date()).addingTimeInterval(-Double(days - 1) * 86_400)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let currentPet = pet {
                    content(pet: currentPet)
                } else {
                    Text("暂无宠物档案")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("体重趋势")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let currentPet = pet {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            logTarget = .create(petID: currentPet.id)
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
            .sheet(item: $logTarget) { target in
                if let targetPet = store.pets.first(where: { $0.id == target.petID }) {
                    PetWeightEntrySheet(store: store, pet: targetPet, target: target)
                }
            }
        }
    }

    private func content(pet: PetProfile) -> some View {
        let analysis = store.weightAnalysis(for: pet)

        return ScrollView {
            LazyVStack(spacing: 12) {
                petSwitcherStrip
                headerCard(pet: pet, analysis: analysis)
                if analysis.hasReadings {
                    chartCard(analysis: analysis)
                    reasonsCard(pet: pet, analysis: analysis)
                    historyCard(analysis: analysis)
                } else {
                    emptyCard(pet: pet)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
    }

    // MARK: - Pet Switcher

    private var petSwitcherStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { item in
                    let isSelected = item.id == pet?.id
                    Button {
                        selectedPetID = item.id
                    } label: {
                        Text(item.name)
                            .appFont(.subheadline.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Self.cobaltBlue : AppTheme.cardBackground,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Header

    private func headerCard(pet: PetProfile, analysis: PetWeightAnalysis) -> some View {
        let trend = analysis.trend
        let color = trendColor(trend.direction)
        let effectiveKg = analysis.effective.value
        let suggestedKcal = PetSpecies.calculateMER(weightKg: effectiveKg, factor: pet.merFactor).rounded()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(analysis.effective.usesProfileFallback ? "档案体重（尚无称重记录）" : "有效体重")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(WeightFormat.kg(effectiveKg))
                            .appFont(.system(size: 34, weight: .bold).monospacedDigit())
                        Text("kg")
                            .appFont(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if analysis.hasReadings {
                    trendBadge(trend, color: color)
                }
            }

            if analysis.hasReadings {
                trendChangeRow(trend, color: color, analysis: analysis)
            }

            statRow(pet: pet, analysis: analysis, suggestedKcal: suggestedKcal)

            targetSyncRow(pet: pet, analysis: analysis, suggestedKcal: suggestedKcal)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func trendBadge(_ trend: WeightTrend, color: Color) -> some View {
        Text(trendBadgeText(trend))
            .appFont(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func trendBadgeText(_ trend: WeightTrend) -> String {
        switch trend.direction {
        case .insufficientData: return "数据不足"
        case .stable: return "稳定"
        case .losing: return "↓ 真的瘦了"
        case .gaining: return "↑ 真的胖了"
        }
    }

    @ViewBuilder
    private func trendChangeRow(_ trend: WeightTrend, color: Color, analysis: PetWeightAnalysis) -> some View {
        if let currentKg = trend.currentKg, let previousKg = trend.previousKg, let changePct = trend.changePct {
            let changeKg = currentKg - previousKg
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(changeKg <= 0 ? "↓" : "↑") \(WeightFormat.kg(abs(changeKg))) kg")
                    .appFont(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
                Text("较上周 \(WeightFormat.signedPct(changePct))")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("本周与上周各记满 3 次后给出趋势结论")
                .appFont(.caption)
                .foregroundStyle(.secondary)
        }

        let fasted = analysis.recentFastedReadings(limit: 6)
        if let first = fasted.first, let last = fasted.last, fasted.count >= 2 {
            Text("最近 \(fasted.count) 次空腹读数 \(WeightFormat.kg(first.entry.weightKg)) → \(WeightFormat.kg(last.entry.weightKg)) kg")
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func statRow(pet: PetProfile, analysis: PetWeightAnalysis, suggestedKcal: Double) -> some View {
        let target = pet.dailyTargetKcal
        let previousKg = analysis.trend.previousKg

        return HStack(spacing: 0) {
            statCell(
                label: "上周有效体重",
                value: previousKg.map { "\(WeightFormat.kg($0)) kg" } ?? "—",
                detail: previousKg == nil ? "数据不足" : ""
            )
            statCell(
                label: "7 天日均摄入",
                value: analysis.averageDailyKcal7d.map { "\(Int($0.rounded())) kcal" } ?? "—",
                detail: intakeDetail(average: analysis.averageDailyKcal7d, target: target)
            )
            statCell(
                label: "每日目标",
                value: "\(Int(target.rounded())) kcal",
                detail: targetDetail(target: target, suggestedKcal: suggestedKcal)
            )
        }
        .padding(.vertical, 10)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private func statCell(label: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .appFont(.subheadline.weight(.semibold).monospacedDigit())
            if !detail.isEmpty {
                Text(detail)
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
    }

    private func intakeDetail(average: Double?, target: Double) -> String {
        guard let average = average, target > 0 else { return "近 7 天无进食记录" }
        let ratioPct = (average / target * 100).rounded()
        if ratioPct < 90 {
            return "目标的 \(Int(ratioPct))%，偏少"
        }
        if ratioPct > 110 {
            return "目标的 \(Int(ratioPct))%，偏多"
        }
        return "目标的 \(Int(ratioPct))%"
    }

    /// 当前每日目标是否还跟体重匹配
    private func targetDetail(target: Double, suggestedKcal: Double) -> String {
        guard target > 0 else { return "" }
        let diffRatio = abs(suggestedKcal - target) / target
        if diffRatio >= Self.targetSyncThreshold {
            return "按体重建议 \(Int(suggestedKcal))"
        }
        return "与体重匹配"
    }

    /// 建议的每日目标与当前目标相差达到阈值时提示更新
    @ViewBuilder
    private func targetSyncRow(pet: PetProfile, analysis: PetWeightAnalysis, suggestedKcal: Double) -> some View {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        let diffRatio = abs(suggestedKcal - target) / target

        if diffRatio >= Self.targetSyncThreshold {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("按 \(WeightFormat.kg(analysis.effective.value)) kg 体重，每日所需约 \(Int(suggestedKcal)) kcal")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                    Text("当前目标 \(Int(target.rounded())) kcal · 相差 \(WeightFormat.pct(diffRatio * 100))")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("更新目标") {
                    store.updateDailyTarget(petID: pet.id, kcal: suggestedKcal)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Self.cobaltBlue.opacity(0.10), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        }
    }

    // MARK: - Chart

    private func chartCard(analysis: PetWeightAnalysis) -> some View {
        let visible = visibleReadings(analysis)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("体重记录")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Picker("范围", selection: $range) {
                    ForEach(ChartRange.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 172)
            }
            .onChange(of: range) { _, _ in
                selectedDate = nil
            }

            if visible.isEmpty {
                Text("这个范围内还没有称重记录")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
            } else {
                trendChart(analysis: analysis, visible: visible)
                legendRow
                if let selected = selectedReading(visible) {
                    selectedRow(selected)
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    /// 当前范围内的读数（升序）
    private func visibleReadings(_ analysis: PetWeightAnalysis) -> [WeightReadingAnalysis] {
        guard let start = rangeStartDate else { return analysis.readings }
        return analysis.readings.filter { $0.entry.measuredAt >= start }
    }

    /// 选中日期附近最近的一条读数
    private func selectedReading(_ visible: [WeightReadingAnalysis]) -> WeightReadingAnalysis? {
        guard let selectedDate = selectedDate else { return nil }
        return visible.min { lhs, rhs in
            abs(lhs.entry.measuredAt.timeIntervalSince(selectedDate)) < abs(rhs.entry.measuredAt.timeIntervalSince(selectedDate))
        }
    }

    private func trendChart(analysis: PetWeightAnalysis, visible: [WeightReadingAnalysis]) -> some View {
        let now = Date()
        let timeline = PetWeightAnalyzer.effectiveWeightTimeline(readings: analysis.readings)
        let points = visible.map { WeightChartPoint(reading: $0) }
        let postMealPoints = points.filter(\.isPostMeal)
        let bandStart = rangeStartDate ?? timeline.first?.date ?? now
        let xDomain = WeightChartScale.xDomain(from: bandStart, to: now)
        let timelineVisible = timelineInDomain(timeline, from: xDomain.lowerBound)
        let segments = bandSegments(timeline: timeline, since: bandStart, until: now)
        let bandValues = segments.flatMap { [$0.lower, $0.upper] }
        let flagged = flaggedReading(visible)
        let yDomain = WeightChartScale.yDomain(points: points, timeline: timelineVisible, extra: bandValues)

        return Chart {
            // 正常波动带：有效体重 ± 2%（或 50g）
            ForEach(segments) { segment in
                RectangleMark(
                    xStart: .value("起", segment.start),
                    xEnd: .value("止", segment.end),
                    yStart: .value("下限", segment.lower),
                    yEnd: .value("上限", segment.upper)
                )
                .foregroundStyle(Self.mintGreen.opacity(0.11))
            }

            if timelineVisible.count >= 2 {
                ForEach(timelineVisible) { point in
                    LineMark(x: .value("日期", point.date), y: .value("有效体重", point.kg))
                        .interpolationMethod(.stepStart)
                        .foregroundStyle(Self.mintGreen)
                        .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                }
            }

            ForEach(points) { point in
                PointMark(x: .value("日期", point.date), y: .value("体重", point.kg))
                    .symbolSize(point.isPostMeal ? 90 : 50)
                    .foregroundStyle(point.isPostMeal ? Self.amberOrange : Self.cobaltBlue)
                    .annotation(position: annotationPosition(for: point, flagged: flagged), spacing: 6) {
                        if let flagged = flagged, flagged.id == point.id {
                            annotationLabel(flagged)
                        }
                    }
            }

            // 餐后读数画成空心：在底色圆点上再盖一个卡片底色的小圆
            ForEach(postMealPoints) { point in
                PointMark(x: .value("日期", point.date), y: .value("体重", point.kg))
                    .symbolSize(42)
                    .foregroundStyle(AppTheme.cardBackground)
            }

            if let selectedDate = selectedDate {
                RuleMark(x: .value("选中", selectedDate))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: yDomain)
        .chartXSelection(value: $selectedDate)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month().day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .frame(height: 220)
    }

    /// 窗口内的有效体重阶梯线；窗口开始前的最后一个点也带上，让阶梯线从窗口左缘开始
    private func timelineInDomain(_ timeline: [WeightTimelinePoint], from start: Date) -> [WeightTimelinePoint] {
        let inside = timeline.filter { $0.date >= start }
        if let lastBefore = timeline.last(where: { $0.date < start }) {
            return [lastBefore] + inside
        }
        return inside
    }

    /// 波动带：每段从一次读数延伸到下一次读数，最后一段延伸到当前
    private func bandSegments(timeline: [WeightTimelinePoint], since: Date, until: Date) -> [WeightBandSegment] {
        var segments: [WeightBandSegment] = []
        for (index, point) in timeline.enumerated() {
            let end = index + 1 < timeline.count ? timeline[index + 1].date : until
            guard end >= since, point.date <= until else { continue }
            let band = PetWeightAnalyzer.fluctuationBand(forBaselineKg: point.kg)
            segments.append(
                WeightBandSegment(
                    id: point.id,
                    start: point.date,
                    end: end,
                    lower: point.kg - band,
                    upper: point.kg + band
                )
            )
        }
        return segments
    }

    /// 范围内最新一条读数带有「吃撑了 / 空腹偏低 / 偏高 / 偏低」判定时，在图上标出来
    private func flaggedReading(_ visible: [WeightReadingAnalysis]) -> WeightReadingAnalysis? {
        guard let latest = visible.last else { return nil }
        if latest.verdict == .normal || latest.verdict == .baseline {
            return nil
        }
        return latest
    }

    private func annotationPosition(for point: WeightChartPoint, flagged: WeightReadingAnalysis?) -> AnnotationPosition {
        guard let flagged = flagged, flagged.id == point.id else { return .top }
        switch flagged.verdict {
        case .postMealSpike, .pendingHigh:
            return .top
        default:
            return .bottom
        }
    }

    private func annotationLabel(_ reading: WeightReadingAnalysis) -> some View {
        let color = reading.verdict.color
        return Text(reading.verdict.label)
            .appFont(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(AppTheme.cardBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.5), lineWidth: 1))
    }

    private var legendRow: some View {
        HStack(spacing: 12) {
            WeightLegendItem(style: .dot, color: Self.cobaltBlue, label: "空腹")
                .appFont(.caption2)
            WeightLegendItem(style: .ring, color: Self.amberOrange, label: "餐后")
                .appFont(.caption2)
            WeightLegendItem(style: .dash, color: Self.mintGreen, label: "有效体重")
                .appFont(.caption2)
            WeightLegendItem(style: .band, color: Self.mintGreen, label: "波动带")
                .appFont(.caption2)
            Spacer(minLength: 0)
        }
    }

    /// 长按 / 点选图表后的读数说明
    private func selectedRow(_ reading: WeightReadingAnalysis) -> some View {
        let color = reading.verdict.color
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(WeightFormat.dateTime(reading.entry.measuredAt)) · \(reading.context.condition.label)")
                    .appFont(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                Text("\(reading.conditionDetailText) · \(selectedDeltaText(reading))")
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text("\(WeightFormat.kg(reading.entry.weightKg)) kg")
                .appFont(.subheadline.weight(.bold).monospacedDigit())
            Text(reading.verdict.label)
                .appFont(.caption2.weight(.semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(color.opacity(0.18), in: Capsule())
            Button {
                selectedDate = nil
            } label: {
                Image(systemName: "xmark")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }

    /// 选中读数较有效体重的差；首次记录没有可比对象
    private func selectedDeltaText(_ reading: WeightReadingAnalysis) -> String {
        guard reading.baselineKg != nil else { return "首次记录，作为有效体重起点" }
        return "较有效体重 \(reading.deltaText)"
    }

    // MARK: - Reasons

    private func reasonsCard(pet: PetProfile, analysis: PetWeightAnalysis) -> some View {
        let title = analysis.trend.direction == .insufficientData
            ? "怎样区分真假变化"
            : "为什么是「\(analysis.trend.direction.label)」"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                Text(title)
                    .appFont(.subheadline.weight(.semibold))
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(reasonLines(pet: pet, analysis: analysis), id: \.self) { line in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Self.mintGreen)
                            .frame(width: 5, height: 5)
                            .padding(.top, 6)
                        Text(line)
                            .appFont(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func reasonLines(pet: PetProfile, analysis: PetWeightAnalysis) -> [String] {
        var lines: [String] = []
        let trend = analysis.trend

        switch trend.direction {
        case .insufficientData:
            lines.append("趋势看的是「本周 vs 上周」的有效体重，各需至少 3 次读数；目前有效体重基于 \(analysis.effective.sampleCount) 次读数。")
            lines.append("单次读数只和当时的有效体重比较：偏离在 ±\(Int(PetWeightAnalyzer.fluctuationRatio * 100))%（或 \(Int(PetWeightAnalyzer.fluctuationFloorKg * 1_000))g）以内算正常波动。")
        case .stable, .losing, .gaining:
            if let currentKg = trend.currentKg, let previousKg = trend.previousKg, let changePct = trend.changePct {
                let thresholdWord = trend.direction == .stable ? "未超过" : "超过"
                lines.append("周对周：有效体重从上周 \(WeightFormat.kg(previousKg)) kg 到本周 \(WeightFormat.kg(currentKg)) kg（\(WeightFormat.signedPct(changePct))），\(thresholdWord) \(PetWeightAnalyzer.trendThresholdPct)% 的趋势判定线。")
            }
            let fasted = analysis.recentFastedReadings(limit: 6)
            if let first = fasted.first, let last = fasted.last, fasted.count >= 2 {
                lines.append("不是单日波动：最近 \(fasted.count) 次空腹读数从 \(WeightFormat.kg(first.entry.weightKg)) kg 到 \(WeightFormat.kg(last.entry.weightKg)) kg。")
            }
            let postMealCount = analysis.recentReadings(days: 7).filter { $0.context.condition == .postMeal }.count
            if postMealCount > 0 {
                let factor = Int((PetWeightAnalyzer.weightFactor(condition: .postMeal, verdict: .normal) * 100).rounded())
                lines.append("餐后读数已降权：近 7 天 \(postMealCount) 次餐后读数只按 \(factor)% 计入，不会抬高有效体重。")
            }
        }

        if let average = analysis.averageDailyKcal7d, pet.dailyTargetKcal > 0 {
            let ratioPct = (average / pet.dailyTargetKcal * 100).rounded()
            var line = "与进食对照：近 7 天日均摄入 \(Int(average.rounded())) kcal，是目标的 \(Int(ratioPct))%"
            if ratioPct < 90 {
                line += "，吃得偏少"
            } else if ratioPct > 110 {
                line += "，吃得偏多"
            } else {
                line += "，摄入合适"
            }
            let consistent = (trend.direction == .losing && ratioPct < 100) || (trend.direction == .gaining && ratioPct > 100)
            if consistent {
                line += "，和体重变化方向一致"
            }
            lines.append(line)
        }

        return lines
    }

    // MARK: - History

    private func historyCard(analysis: PetWeightAnalysis) -> some View {
        let all = Array(analysis.readings.reversed())
        let shown = showAllHistory ? all : Array(all.prefix(Self.historyPreviewCount))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("历次称重")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Text("共 \(all.count) 次")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, reading in
                    if index > 0 {
                        Divider()
                    }
                    historyRow(reading, trend: analysis.trend)
                }
            }

            if all.count > shown.count {
                Button {
                    showAllHistory = true
                } label: {
                    Text("显示全部 \(all.count) 次")
                        .appFont(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func historyRow(_ reading: WeightReadingAnalysis, trend: WeightTrend) -> some View {
        let color = reading.verdict.color
        return Button {
            logTarget = .edit(reading.entry)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(WeightFormat.dateTime(reading.entry.measuredAt))
                        .appFont(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("\(reading.conditionDetailText) · \(reading.verdict.label) · \(reading.weightText)")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(WeightFormat.kg(reading.entry.weightKg)) kg")
                        .appFont(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(historyDetailText(reading, trend: trend))
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(color)
                }

                Image(systemName: "chevron.right")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                logTarget = .edit(reading.entry)
            } label: {
                Label("编辑", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.deleteWeightLog(id: reading.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    /// 偏高 / 偏低的读数若已被周趋势印证，改用确认文案
    private func historyDetailText(_ reading: WeightReadingAnalysis, trend: WeightTrend) -> String {
        switch (reading.verdict, trend.direction) {
        case (.pendingLow, .losing), (.pendingHigh, .gaining):
            return "已被趋势确认"
        default:
            return reading.weightText
        }
    }

    // MARK: - Empty

    private func emptyCard(pet: PetProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("还没有称重记录")
                .appFont(.subheadline.weight(.semibold))
            Text("连续记录后，这里会给出「真的瘦了 / 真的胖了 / 只是吃撑了」的判断，并按最新体重更新每日所需。")
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                logTarget = .create(petID: pet.id)
            } label: {
                Text("记第一次体重")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Shared

    private func trendColor(_ direction: WeightTrendDirection) -> Color {
        switch direction {
        case .losing: return Self.coralRed
        case .gaining: return Self.amberOrange
        case .stable: return Self.mintGreen
        case .insufficientData: return Color(uiColor: .secondaryLabel)
        }
    }
}
