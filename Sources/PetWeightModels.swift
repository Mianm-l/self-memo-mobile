import Foundation
import SwiftUI

// MARK: - 称重条件

/// 称重条件：未手动指定时由进食记录推断（餐后窗口内有进食 → 餐后，否则空腹）
enum WeightCondition: String, Codable, CaseIterable, Identifiable {
    case fasted
    case postMeal
    case unknown

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fasted: return "空腹"
        case .postMeal: return "餐后"
        case .unknown: return "不确定"
        }
    }

    var colorHex: String {
        switch self {
        case .fasted: return "#2563A6"
        case .postMeal: return "#B88230"
        case .unknown: return "#6B7B90"
        }
    }

    var color: Color {
        switch self {
        case .fasted: return AppTheme.brand
        case .postMeal: return AppTheme.warning
        case .unknown: return AppTheme.deviceBadge
        }
    }
}

// MARK: - 单次判定

/// 单次读数相对「称重时的有效体重」的判定
enum WeightReadingVerdict: String, Codable, Equatable, CaseIterable, Identifiable {
    /// 第一条记录，没有可比对象
    case baseline
    /// 在正常波动带内
    case normal
    /// 餐后偏高，且偏高量能被进食量解释
    case postMealSpike
    /// 晚间空腹偏低，且当日摄入明显不足
    case fastedLow
    /// 偏高，暂无解释，待复测
    case pendingHigh
    /// 偏低，暂无解释，待复测
    case pendingLow

    var id: String { rawValue }

    var label: String {
        switch self {
        case .baseline: return "起点"
        case .normal: return "正常"
        case .postMealSpike: return "吃撑了"
        case .fastedLow: return "空腹偏低"
        case .pendingHigh: return "偏高"
        case .pendingLow: return "偏低"
        }
    }

    var colorHex: String {
        switch self {
        case .baseline: return "#6B7B90"
        case .normal: return "#258A74"
        case .postMealSpike: return "#B88230"
        case .fastedLow: return "#248299"
        case .pendingHigh, .pendingLow: return "#C94D59"
        }
    }

    var color: Color {
        switch self {
        case .baseline: return AppTheme.deviceBadge
        case .normal: return AppTheme.success
        case .postMealSpike: return AppTheme.warning
        case .fastedLow: return AppTheme.terracotta
        case .pendingHigh, .pendingLow: return AppTheme.danger
        }
    }
}

// MARK: - 体重记录

/// 单次称重记录。condition 为保存时的最终取值；isManualCondition 为 false 时分析阶段会按进食记录重新推断
struct PetWeightEntry: Identifiable, Codable, Equatable {
    var id: UUID
    var petID: UUID
    var measuredAt: Date
    var weightKg: Double
    var condition: WeightCondition
    var isManualCondition: Bool
    var note: String

    init(
        id: UUID = UUID(),
        petID: UUID,
        measuredAt: Date,
        weightKg: Double,
        condition: WeightCondition,
        isManualCondition: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.petID = petID
        self.measuredAt = measuredAt
        self.weightKg = weightKg
        self.condition = condition
        self.isManualCondition = isManualCondition
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        petID = try container.decode(UUID.self, forKey: .petID)
        measuredAt = try container.decode(Date.self, forKey: .measuredAt)
        weightKg = try container.decode(Double.self, forKey: .weightKg)
        condition = try container.decodeIfPresent(WeightCondition.self, forKey: .condition) ?? .unknown
        isManualCondition = try container.decodeIfPresent(Bool.self, forKey: .isManualCondition) ?? false
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

// MARK: - 分析结果

/// 称重时刻的进食上下文
struct WeightFeedingContext: Equatable {
    /// 最终采用的称重条件
    let condition: WeightCondition
    /// 是否由用户手动指定
    let isManual: Bool
    /// 距上次进食的小时数（上限 24）；近 24 小时没有进食记录时为 nil
    let hoursSinceLastMeal: Double?
    /// 餐后窗口内的进食克重
    let eatenGramsInWindow: Double
    /// 当日摄入热量
    let dayIntakeKcal: Double
}

/// 有效体重的计算结果
struct EffectiveWeightResult: Equatable {
    let value: Double
    /// 参与计算的读数个数
    let sampleCount: Int
    /// 没有任何称重记录时为 true，此时数值来自档案体重
    let usesProfileFallback: Bool
}

enum WeightTrendDirection: String, Equatable {
    case losing
    case gaining
    case stable
    case insufficientData

    var label: String {
        switch self {
        case .losing: return "真的瘦了"
        case .gaining: return "真的胖了"
        case .stable: return "稳定"
        case .insufficientData: return "数据不足"
        }
    }
}

/// 周对周的趋势：本周有效体重 vs 上周有效体重
struct WeightTrend: Equatable {
    let direction: WeightTrendDirection
    let currentKg: Double?
    let previousKg: Double?
    /// 本周相对上周的变化百分比
    let changePct: Double?
}

/// 单条读数连同它的判定
struct WeightReadingAnalysis: Identifiable, Equatable {
    let entry: PetWeightEntry
    let context: WeightFeedingContext
    let verdict: WeightReadingVerdict
    /// 称重时（不含本条）的有效体重
    let baselineKg: Double?
    /// 计入有效体重的权重
    let factor: Double

    var id: UUID { entry.id }

    var deltaKg: Double? {
        guard let baselineKg = baselineKg else { return nil }
        return entry.weightKg - baselineKg
    }

    var deltaPct: Double? {
        guard let baselineKg = baselineKg, baselineKg > 0 else { return nil }
        return (entry.weightKg - baselineKg) / baselineKg * 100.0
    }

    /// 条件说明，如「空腹」「餐后 2.1h · 已吃约 85g」
    var conditionDetailText: String {
        switch context.condition {
        case .fasted:
            return "空腹"
        case .unknown:
            return "条件不确定"
        case .postMeal:
            let eaten = Int(context.eatenGramsInWindow.rounded())
            if let hours = context.hoursSinceLastMeal {
                return String(format: "餐后 %.1fh · 已吃约 %dg", hours, eaten)
            }
            return "餐后 · 已吃约 \(eaten)g"
        }
    }

    /// 与称重时有效体重的差，如「+0.10 kg」；首次记录为「起点」
    var deltaText: String {
        guard let deltaKg = deltaKg else { return "起点" }
        return "\(WeightFormat.signedKg(deltaKg)) kg"
    }

    var weightText: String {
        "权重 \(Int((factor * 100).rounded()))%"
    }
}

/// 一只宠物的整体体重分析
struct PetWeightAnalysis {
    /// 按时间升序
    let readings: [WeightReadingAnalysis]
    let effective: EffectiveWeightResult
    let trend: WeightTrend
    /// 近 7 天有进食记录的那些天的日均摄入
    let averageDailyKcal7d: Double?

    var hasReadings: Bool {
        !readings.isEmpty
    }

    var latest: WeightReadingAnalysis? {
        readings.last
    }

    /// 近 N 天内的读数
    func recentReadings(days: Int, now: Date = Date()) -> [WeightReadingAnalysis] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        return readings.filter { $0.entry.measuredAt >= cutoff }
    }

    /// 最近若干次空腹读数（按时间升序）
    func recentFastedReadings(limit: Int) -> [WeightReadingAnalysis] {
        Array(readings.filter { $0.context.condition == .fasted }.suffix(limit))
    }
}

/// 每次读数之后的有效体重，用于画阶梯线与波动带
struct WeightTimelinePoint: Identifiable, Equatable {
    /// 对应读数的 id
    let id: UUID
    let date: Date
    let kg: Double
}

// MARK: - 分析器

/// 体重判定：称重条件 → 有效体重 → 单次判定 / 周趋势。全部是纯函数，便于单独验证
enum PetWeightAnalyzer {

    // 判定阈值：初始经验值，猫狗可分别调整
    /// 单次波动带：有效体重的 ±2%
    static let fluctuationRatio = 0.02
    /// 秤精度较低时波动带至少 ±50g
    static let fluctuationFloorKg = 0.05
    /// 偏高量不超过「餐后进食克重 × 1.3」视为吃撑了
    static let postMealSpikeRatio = 1.3
    /// 当日摄入低于目标的 70% 视为吃得少
    static let lowIntakeRatio = 0.70
    /// 只在晚间（≥ 该小时）比较当日摄入，白天还没喂完属正常
    static let lowIntakeCheckHour = 20
    /// 周对周变化达到该百分比才算真的瘦了 / 胖了
    static let trendThresholdPct = 1.5
    /// 有效体重的统计窗口（天）
    static let baselineWindowDays = 7
    /// 窗口内至少有这么多条读数才视为有效样本
    static let minimumBaselineSamples = 3

    private static let secondsPerDay: TimeInterval = 86_400

    /// 餐后窗口：这段时间内有进食记录就按「餐后」处理（狗胃排空更慢，窗口略长）
    static func postMealWindowHours(for species: PetSpecies) -> Double {
        species == .cat ? 5.0 : 6.0
    }

    // MARK: 进食上下文

    /// 称重时刻的进食上下文。未手动指定条件时：餐后窗口内有进食 → 餐后，否则空腹。
    /// feedingLogs 可为任意顺序，也可含其他宠物的记录
    static func feedingContext(
        for entry: PetWeightEntry,
        feedingLogs: [FeedingLogEntry],
        pet: PetProfile
    ) -> WeightFeedingContext {
        let petLogs = feedingLogs
            .filter { $0.petID == entry.petID }
            .sorted { $0.createdAt < $1.createdAt }
        return feedingContext(for: entry, petLogs: petLogs, dayKcalByDay: dayKcalTotals(petLogs), pet: pet)
    }

    /// 某只宠物的进食记录按天汇总的热量
    private static func dayKcalTotals(_ petLogs: [FeedingLogEntry]) -> [String: Double] {
        var totals: [String: Double] = [:]
        for log in petLogs {
            totals[log.dayKey, default: 0] += log.kcal
        }
        return totals
    }

    /// petLogs 须为该宠物的全部记录并按 createdAt 升序（倒序扫描依赖这个顺序）
    private static func feedingContext(
        for entry: PetWeightEntry,
        petLogs: [FeedingLogEntry],
        dayKcalByDay: [String: Double],
        pet: PetProfile
    ) -> WeightFeedingContext {
        let windowHours = postMealWindowHours(for: pet.species)
        let windowStart = entry.measuredAt.addingTimeInterval(-windowHours * 3_600)

        var eatenGrams = 0.0
        var lastMealDate: Date?
        // 倒序扫描：跳过称重之后的记录，第一条命中的就是上一餐，扫出餐后窗口即可停
        for log in petLogs.reversed() {
            guard log.createdAt <= entry.measuredAt else { continue }
            if lastMealDate == nil {
                lastMealDate = log.createdAt
            }
            guard log.createdAt >= windowStart else { break }
            eatenGrams += log.grams
        }

        let hoursSinceLastMeal: Double?
        if let last = lastMealDate {
            hoursSinceLastMeal = Swift.min(24.0, entry.measuredAt.timeIntervalSince(last) / 3_600)
        } else {
            hoursSinceLastMeal = nil
        }

        let condition: WeightCondition
        if entry.isManualCondition {
            condition = entry.condition
        } else if eatenGrams > 0 {
            condition = .postMeal
        } else {
            condition = .fasted
        }

        return WeightFeedingContext(
            condition: condition,
            isManual: entry.isManualCondition,
            hoursSinceLastMeal: hoursSinceLastMeal,
            eatenGramsInWindow: eatenGrams,
            dayIntakeKcal: dayKcalByDay[PetFeedingStore.dayKey(for: entry.measuredAt)] ?? 0
        )
    }

    // MARK: 权重与单次判定

    /// 计入有效体重的权重：空腹读数全算，餐后与「空腹偏低」的读数降权
    static func weightFactor(condition: WeightCondition, verdict: WeightReadingVerdict) -> Double {
        if verdict == .fastedLow {
            return 0.5
        }
        switch condition {
        case .fasted: return 1.0
        case .postMeal: return 0.25
        case .unknown: return 0.5
        }
    }

    /// 正常波动带的半宽
    static func fluctuationBand(forBaselineKg baselineKg: Double) -> Double {
        Swift.max(baselineKg * fluctuationRatio, fluctuationFloorKg)
    }

    /// 单次读数判定。baselineKg 为 nil 表示这是第一条记录，没有可比对象
    static func verdict(
        weightKg: Double,
        measuredAt: Date,
        context: WeightFeedingContext,
        baselineKg: Double?,
        dailyTargetKcal: Double
    ) -> WeightReadingVerdict {
        guard let baselineKg = baselineKg, baselineKg > 0 else { return .baseline }

        let delta = weightKg - baselineKg
        let band = fluctuationBand(forBaselineKg: baselineKg)
        if abs(delta) <= band {
            return .normal
        }

        if delta > 0 {
            if context.condition == .postMeal {
                let explainedKg = context.eatenGramsInWindow / 1_000 * postMealSpikeRatio
                if delta <= explainedKg + band {
                    return .postMealSpike
                }
            }
            return .pendingHigh
        }

        // 只有晚间才比较当日摄入：白天没喂完导致的偏低不是「吃得少」
        let isLateDay = Calendar.current.component(.hour, from: measuredAt) >= lowIntakeCheckHour
        let ateLittle = context.dayIntakeKcal < Swift.max(1.0, dailyTargetKcal) * lowIntakeRatio
        if context.condition == .fasted, isLateDay, ateLittle {
            return .fastedLow
        }
        return .pendingLow
    }

    // MARK: 有效体重

    /// 有效体重：asOf 之前 7 天内读数的加权中位数；不足 3 次时放宽到 14 天，再不足则取最近 3 次
    static func effectiveWeight(
        entries: [PetWeightEntry],
        factors: [UUID: Double],
        asOf: Date
    ) -> EffectiveWeightResult? {
        let ordered = entries
            .filter { $0.measuredAt <= asOf }
            .sorted { $0.measuredAt < $1.measuredAt }
        guard !ordered.isEmpty else { return nil }

        func within(days: Int) -> [PetWeightEntry] {
            let start = asOf.addingTimeInterval(-Double(days) * secondsPerDay)
            return ordered.filter { $0.measuredAt >= start }
        }

        var sample = within(days: baselineWindowDays)
        if sample.count < minimumBaselineSamples {
            sample = within(days: baselineWindowDays * 2)
        }
        if sample.isEmpty {
            sample = Array(ordered.suffix(minimumBaselineSamples))
        }

        let weighted = sample
            .map { (kg: Swift.max(0.1, $0.weightKg), weight: Swift.max(0.05, factors[$0.id] ?? 1.0)) }
            .sorted { $0.kg < $1.kg }
        return EffectiveWeightResult(
            value: weightedMedian(weighted),
            sampleCount: sample.count,
            usesProfileFallback: false
        )
    }

    /// 升序排列的 (数值, 权重) 的加权中位数
    private static func weightedMedian(_ items: [(kg: Double, weight: Double)]) -> Double {
        guard let first = items.first, let last = items.last else { return 0 }
        let total = items.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return first.kg }

        let half = total / 2
        var lower = last.kg
        var cumulative = 0.0
        for item in items {
            cumulative += item.weight
            if cumulative >= half {
                lower = item.kg
                break
            }
        }

        var upper = last.kg
        cumulative = 0.0
        for item in items {
            cumulative += item.weight
            if cumulative > half {
                upper = item.kg
                break
            }
        }
        return (lower + upper) / 2
    }

    /// 严格窗口内（asOf 前 daysAgo+7 天到 daysAgo 天）的加权中位数；读数不足 3 次返回 nil
    private static func windowedWeight(
        entries: [PetWeightEntry],
        factors: [UUID: Double],
        asOf: Date,
        daysAgo: Int
    ) -> Double? {
        let end = asOf.addingTimeInterval(-Double(daysAgo) * secondsPerDay)
        let start = end.addingTimeInterval(-Double(baselineWindowDays) * secondsPerDay)
        let sample = entries.filter { $0.measuredAt >= start && $0.measuredAt <= end }
        guard sample.count >= minimumBaselineSamples else { return nil }
        let weighted = sample
            .map { (kg: Swift.max(0.1, $0.weightKg), weight: Swift.max(0.05, factors[$0.id] ?? 1.0)) }
            .sorted { $0.kg < $1.kg }
        return weightedMedian(weighted)
    }

    /// 周趋势：本周有效体重 vs 上周有效体重。任一周内读数不足 3 次则不下结论
    static func trend(entries: [PetWeightEntry], factors: [UUID: Double], asOf now: Date) -> WeightTrend {
        let current = windowedWeight(entries: entries, factors: factors, asOf: now, daysAgo: 0)
        let previous = windowedWeight(entries: entries, factors: factors, asOf: now, daysAgo: baselineWindowDays)

        guard let current = current, let previous = previous, previous > 0 else {
            return WeightTrend(direction: .insufficientData, currentKg: current, previousKg: previous, changePct: nil)
        }

        let changePct = (current - previous) / previous * 100.0
        let direction: WeightTrendDirection
        if changePct <= -trendThresholdPct {
            direction = .losing
        } else if changePct >= trendThresholdPct {
            direction = .gaining
        } else {
            direction = .stable
        }
        return WeightTrend(direction: direction, currentKg: current, previousKg: previous, changePct: changePct)
    }

    // MARK: 汇总

    /// 整体分析：逐条给出判定与权重，再算当前有效体重、周趋势与近 7 天日均摄入
    static func analyze(
        entries: [PetWeightEntry],
        feedingLogs: [FeedingLogEntry],
        pet: PetProfile,
        now: Date = Date()
    ) -> PetWeightAnalysis {
        let petEntries = entries
            .filter { $0.petID == pet.id && $0.measuredAt <= now }
            .sorted { $0.measuredAt < $1.measuredAt }
        // 该宠物的进食记录只筛一次、排一次，逐条读数复用
        let petLogs = feedingLogs
            .filter { $0.petID == pet.id }
            .sorted { $0.createdAt < $1.createdAt }
        let dayKcalByDay = dayKcalTotals(petLogs)

        var factors: [UUID: Double] = [:]
        var readings: [WeightReadingAnalysis] = []

        for (index, entry) in petEntries.enumerated() {
            let context = feedingContext(for: entry, petLogs: petLogs, dayKcalByDay: dayKcalByDay, pet: pet)
            // 基线只看这条之前的读数，避免本条拉偏自己的判定
            let baseline = effectiveWeight(
                entries: Array(petEntries[0..<index]),
                factors: factors,
                asOf: entry.measuredAt
            )
            let readingVerdict = verdict(
                weightKg: entry.weightKg,
                measuredAt: entry.measuredAt,
                context: context,
                baselineKg: baseline?.value,
                dailyTargetKcal: pet.dailyTargetKcal
            )
            let factor = weightFactor(condition: context.condition, verdict: readingVerdict)
            factors[entry.id] = factor
            readings.append(
                WeightReadingAnalysis(
                    entry: entry,
                    context: context,
                    verdict: readingVerdict,
                    baselineKg: baseline?.value,
                    factor: factor
                )
            )
        }

        let effectiveResult: EffectiveWeightResult
        if let computed = effectiveWeight(entries: petEntries, factors: factors, asOf: now) {
            effectiveResult = computed
        } else {
            effectiveResult = EffectiveWeightResult(value: pet.weightKg, sampleCount: 0, usesProfileFallback: true)
        }

        return PetWeightAnalysis(
            readings: readings,
            effective: effectiveResult,
            trend: trend(entries: petEntries, factors: factors, asOf: now),
            averageDailyKcal7d: averageDailyKcal(feedingLogs: petLogs, now: now)
        )
    }

    static func factors(from readings: [WeightReadingAnalysis]) -> [UUID: Double] {
        var result: [UUID: Double] = [:]
        for reading in readings {
            result[reading.id] = reading.factor
        }
        return result
    }

    /// 每次读数之后的有效体重序列
    static func effectiveWeightTimeline(readings: [WeightReadingAnalysis]) -> [WeightTimelinePoint] {
        var entries: [PetWeightEntry] = []
        var factors: [UUID: Double] = [:]
        var points: [WeightTimelinePoint] = []

        for reading in readings {
            entries.append(reading.entry)
            factors[reading.id] = reading.factor
            let kg = effectiveWeight(entries: entries, factors: factors, asOf: reading.entry.measuredAt)?.value
            points.append(WeightTimelinePoint(id: reading.id, date: reading.entry.measuredAt, kg: kg ?? reading.entry.weightKg))
        }
        return points
    }

    /// 近 7 天有进食记录的那些天的日均摄入
    private static func averageDailyKcal(feedingLogs: [FeedingLogEntry], now: Date) -> Double? {
        let start = now.addingTimeInterval(-Double(baselineWindowDays) * secondsPerDay)
        var total = 0.0
        var days = Set<String>()

        for log in feedingLogs where log.createdAt >= start {
            total += log.kcal
            days.insert(log.dayKey)
        }

        guard !days.isEmpty else { return nil }
        return total / Double(days.count)
    }
}

// MARK: - 格式化

enum WeightFormat {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    static func kg(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// 带符号的体重差，例如 "+0.10"
    static func signedKg(_ value: Double) -> String {
        String(format: "%+.2f", value)
    }

    /// 带符号的百分比，例如 "-1.8%"
    static func signedPct(_ value: Double) -> String {
        String(format: "%+.1f%%", value)
    }

    static func pct(_ value: Double) -> String {
        String(format: "%.1f%%", value)
    }

    /// 今天 14:05 / 昨天 08:05 / 12月9日 20:10
    static func dateTime(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = timeFormatter.string(from: date)
        if calendar.isDateInToday(date) {
            return "今天 \(time)"
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(time)"
        }
        return "\(dayFormatter.string(from: date)) \(time)"
    }

    /// 距上次进食的时长说明；近 24 小时没有进食记录时给出对应提示
    static func hoursSinceMeal(_ hours: Double?) -> String {
        guard let hours = hours else {
            return "近 24 小时没有进食记录"
        }
        if hours >= 24.0 {
            return "距上次进食 24 小时以上"
        }
        return String(format: "距上次进食 %.1f 小时", hours)
    }
}
