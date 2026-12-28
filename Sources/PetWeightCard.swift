import Charts
import SwiftUI

/// 记体重 / 编辑体重记录弹窗的打开目标
enum WeightLogTarget: Identifiable {
    case create(petID: UUID)
    case edit(PetWeightEntry)

    var id: String {
        switch self {
        case .create(let petID): return "create-\(petID.uuidString)"
        case .edit(let entry): return "edit-\(entry.id.uuidString)"
        }
    }

    var petID: UUID {
        switch self {
        case .create(let petID): return petID
        case .edit(let entry): return entry.petID
        }
    }
}

/// 图表上的单个读数点
struct WeightChartPoint: Identifiable {
    let id: UUID
    let date: Date
    let kg: Double
    let isPostMeal: Bool

    init(reading: WeightReadingAnalysis) {
        id = reading.id
        date = reading.entry.measuredAt
        kg = reading.entry.weightKg
        isPostMeal = reading.context.condition == .postMeal
    }
}

/// 图表坐标域
enum WeightChartScale {
    /// 纵轴：按读数与有效体重序列计算，并留出上下边距；extra 为需要一并纳入的数值（如波动带上下限）
    static func yDomain(
        points: [WeightChartPoint],
        timeline: [WeightTimelinePoint],
        extra: [Double] = []
    ) -> ClosedRange<Double> {
        var values = points.map(\.kg) + timeline.map(\.kg) + extra
        if values.isEmpty {
            values = [3.0, 5.0]
        }
        let minValue = values.min() ?? 0
        let maxValue = values.max() ?? (minValue + 0.1)
        let padding = Swift.max(0.06, (maxValue - minValue) * 0.18)
        return (minValue - padding)...(maxValue + padding)
    }

    /// 横轴：从 start（缺省取 end 前 7 天）到 end，两端各留 6 小时
    static func xDomain(from start: Date?, to end: Date) -> ClosedRange<Date> {
        let lower = Swift.min(start ?? end.addingTimeInterval(-7 * 86_400), end)
        let upper = Swift.max(end, lower)
        return lower.addingTimeInterval(-6 * 3_600)...upper.addingTimeInterval(6 * 3_600)
    }
}

/// 图表图例项：实心点 / 空心点 / 阶梯线 / 色带
struct WeightLegendItem: View {
    enum Style {
        case dot
        case ring
        case dash
        case band
    }

    let style: Style
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            mark
            Text(label)
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch style {
        case .dot:
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
        case .ring:
            Circle()
                .strokeBorder(color, lineWidth: 1.6)
                .frame(width: 9, height: 9)
        case .dash:
            Rectangle()
                .fill(color)
                .frame(width: 14, height: 1.6)
        case .band:
            Rectangle()
                .fill(color.opacity(0.22))
                .frame(width: 16, height: 9)
        }
    }
}

/// 进食主页的体重卡片：有效体重、趋势判定、迷你折线与最近一次读数的判定
struct PetWeightCard: View {
    @ObservedObject var store: PetFeedingStore
    let pet: PetProfile

    @State private var logTarget: WeightLogTarget?

    /// 每日目标是否需要跟着体重更新的判定线（建议值与当前目标相差 ≥ 2%）
    private static let targetSyncThreshold = 0.02

    var body: some View {
        let analysis = store.weightAnalysis(for: pet)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("体重", systemImage: "scalemass")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brand)
                Spacer()
                NavigationLink {
                    PetWeightTrendView(store: store, initialPetID: pet.id)
                } label: {
                    Text("趋势详情 →")
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brand)
                }
            }

            if analysis.hasReadings {
                summaryRow(analysis: analysis)
                captionRow(analysis: analysis)
                sparkline(analysis: analysis)
                legendRow(recentCount: analysis.recentReadings(days: 14).count)
                if let latest = analysis.latest {
                    latestReadingNote(latest, trend: analysis.trend)
                }
                targetSyncRow(analysis: analysis)
            } else {
                emptyState
            }
        }
        .appCard()
        .sheet(item: $logTarget) { target in
            PetWeightEntrySheet(store: store, pet: pet, target: target)
        }
    }

    // MARK: - Summary

    private func summaryRow(analysis: PetWeightAnalysis) -> some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(WeightFormat.kg(analysis.effective.value))
                    .appFont(.title2.weight(.bold).design(.serif).monospacedDigit())
                Text("kg")
                    .appFont(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            trendPill(analysis.trend)

            Spacer(minLength: 4)

            Button {
                logTarget = .create(petID: pet.id)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .appFont(.system(size: 10, weight: .bold))
                    Text("记体重")
                }
                .lineLimit(1)
                .fixedSize()
            }
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
        }
    }

    private func trendPill(_ trend: WeightTrend) -> some View {
        let color = trendColor(trend.direction)
        return Text(trendPillText(trend))
            .appFont(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func trendPillText(_ trend: WeightTrend) -> String {
        switch trend.direction {
        case .insufficientData:
            return "数据不足"
        case .stable:
            return "稳定"
        case .losing:
            return "↓ 真的瘦了\(trendRateSuffix(trend))"
        case .gaining:
            return "↑ 真的胖了\(trendRateSuffix(trend))"
        }
    }

    private func trendRateSuffix(_ trend: WeightTrend) -> String {
        guard let changePct = trend.changePct else { return "" }
        return " \(WeightFormat.pct(abs(changePct)))/周"
    }

    private func trendColor(_ direction: WeightTrendDirection) -> Color {
        switch direction {
        case .losing: return AppTheme.danger
        case .gaining: return AppTheme.warning
        case .stable: return AppTheme.success
        case .insufficientData: return Color(uiColor: .secondaryLabel)
        }
    }

    private func captionRow(analysis: PetWeightAnalysis) -> some View {
        var parts = ["有效体重"]
        switch analysis.trend.direction {
        case .insufficientData:
            parts.append("再连续记几天可判断趋势")
        case .stable, .losing, .gaining:
            if let current = analysis.trend.currentKg,
               let previous = analysis.trend.previousKg,
               let changePct = analysis.trend.changePct {
                parts.append("较上周 \(WeightFormat.signedKg(current - previous)) kg（\(WeightFormat.signedPct(changePct))）")
            }
        }
        parts.append("每日目标 \(Int(pet.dailyTargetKcal.rounded())) kcal")

        return Text(parts.joined(separator: " · "))
            .appFont(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Sparkline

    /// 近 14 天：读数点（空腹实心 / 餐后空心）+ 有效体重阶梯线
    private func sparkline(analysis: PetWeightAnalysis) -> some View {
        let now = Date()
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        let points = analysis.recentReadings(days: 14, now: now).map { WeightChartPoint(reading: $0) }
        let postMealPoints = points.filter(\.isPostMeal)
        let timeline = PetWeightAnalyzer.effectiveWeightTimeline(readings: analysis.readings)
            .filter { $0.date >= cutoff }

        return Chart {
            if timeline.count >= 2 {
                ForEach(timeline) { point in
                    LineMark(x: .value("日期", point.date), y: .value("有效体重", point.kg))
                        .interpolationMethod(.stepStart)
                        .foregroundStyle(AppTheme.success)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                }
            }

            ForEach(points) { point in
                PointMark(x: .value("日期", point.date), y: .value("体重", point.kg))
                    .symbolSize(point.isPostMeal ? 90 : 50)
                    .foregroundStyle(point.isPostMeal ? AppTheme.warning : AppTheme.brand)
            }

            // 餐后读数画成空心：在底色圆点上再盖一个卡片底色的小圆
            ForEach(postMealPoints) { point in
                PointMark(x: .value("日期", point.date), y: .value("体重", point.kg))
                    .symbolSize(42)
                    .foregroundStyle(AppTheme.cardBackground)
            }
        }
        .chartXScale(domain: WeightChartScale.xDomain(from: cutoff, to: now))
        .chartYScale(domain: WeightChartScale.yDomain(points: points, timeline: timeline))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: 56)
    }

    private func legendRow(recentCount: Int) -> some View {
        HStack(spacing: 10) {
            WeightLegendItem(style: .dot, color: AppTheme.brand, label: "空腹称重")
                .appFont(.caption2)
            WeightLegendItem(style: .ring, color: AppTheme.warning, label: "餐后称重")
                .appFont(.caption2)
            WeightLegendItem(style: .dash, color: AppTheme.success, label: "有效体重")
                .appFont(.caption2)
            Spacer(minLength: 4)
            Text("近 14 天 · \(recentCount) 次")
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Latest Reading

    private func latestReadingNote(_ reading: WeightReadingAnalysis, trend: WeightTrend) -> some View {
        let color = reading.verdict.color
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(WeightFormat.dateTime(reading.entry.measuredAt)) · \(reading.context.condition.label)")
                    .appFont(.caption.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(WeightFormat.kg(reading.entry.weightKg)) kg")
                    .appFont(.subheadline.weight(.bold).monospacedDigit())
                Text(reading.verdict.label)
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(color.opacity(0.18), in: Capsule())
            }

            Text(latestNoteText(reading, trend: trend))
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(AppTheme.soft(color, opacity: 0.10), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    private func latestNoteText(_ reading: WeightReadingAnalysis, trend: WeightTrend) -> String {
        guard let baselineKg = reading.baselineKg, let deltaKg = reading.deltaKg else {
            return "首次记录，已作为有效体重的起点"
        }

        var parts = [
            "比有效体重 \(WeightFormat.kg(baselineKg)) kg \(deltaKg >= 0 ? "高" : "低") \(WeightFormat.kg(abs(deltaKg))) kg"
        ]

        switch reading.verdict {
        case .baseline:
            break
        case .normal:
            parts.append("在正常波动带内")
        case .postMealSpike:
            let eaten = Int(reading.context.eatenGramsInWindow.rounded())
            parts.append("与餐后进食量（约 \(eaten)g）相符")
        case .fastedLow:
            parts.append("今天吃得少、肠胃排空，不算真的瘦")
        case .pendingHigh, .pendingLow:
            parts.append(isConfirmed(reading, trend: trend) ? "已被周趋势确认" : "建议连续 3 天空腹复测")
        }

        parts.append("按 \(Int((reading.factor * 100).rounded()))% 权重计入")
        return parts.joined(separator: " · ")
    }

    /// 偏高 / 偏低的读数是否已被周趋势印证
    private func isConfirmed(_ reading: WeightReadingAnalysis, trend: WeightTrend) -> Bool {
        switch (reading.verdict, trend.direction) {
        case (.pendingLow, .losing), (.pendingHigh, .gaining):
            return true
        default:
            return false
        }
    }

    // MARK: - Daily Target

    /// 建议的每日目标与当前目标相差达到阈值时提示更新
    @ViewBuilder
    private func targetSyncRow(analysis: PetWeightAnalysis) -> some View {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        let suggested = PetSpecies.calculateMER(weightKg: analysis.effective.value, factor: pet.merFactor).rounded()
        let diffRatio = abs(suggested - target) / target

        if diffRatio >= Self.targetSyncThreshold {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("体重已变化，按 \(WeightFormat.kg(analysis.effective.value)) kg 建议每日 \(Int(suggested)) kcal")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                    Text("当前目标 \(Int(target.rounded())) kcal · 相差 \(WeightFormat.pct(diffRatio * 100))")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("更新目标") {
                    store.updateDailyTarget(petID: pet.id, kcal: suggested)
                }
                .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(AppTheme.soft(AppTheme.brand, opacity: 0.10), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(PetFeedingStore.formatDecimal(pet.weightKg))
                    .appFont(.title2.weight(.bold).design(.serif).monospacedDigit())
                Text("kg")
                    .appFont(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("档案体重")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.innerFill, in: Capsule())
                Spacer(minLength: 4)
                Button {
                    logTarget = .create(petID: pet.id)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .appFont(.system(size: 10, weight: .bold))
                        Text("记体重")
                    }
                    .lineLimit(1)
                    .fixedSize()
                }
                .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
            }

            Text("记一次体重后，开始按空腹 / 餐后判断真假变化，并用最新体重配每日所需。")
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
