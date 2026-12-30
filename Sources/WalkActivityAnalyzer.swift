import Foundation

/// 某天的状态和五项指标（方案 §8.1）。没记录不等于没遛：只有主人标了「没遛」的日子才按 0 算
struct WalkDailyStat: Equatable {
    enum Status: Equatable {
        case recorded     // 至少有一条会话
        case restDay      // 没有会话，但有「没遛」标记
        case unknown      // 既没有会话也没有标记，不参与统计
    }

    var dayKey: String
    var status: Status
    var sessionCount: Int
    /// 当天有手表或手机记录时才有值；只有补录的日子是 nil，不是 0
    var trackedSessionCount: Int
    var distanceM: Double
    var durationSeconds: TimeInterval
    /// 中高强度时长，只累加手表和手机记录
    var moderatePlusSeconds: TimeInterval?
    /// 停留时长 ÷ 时长，只看手表和手机记录
    var stopShare: Double?
    /// 当天各条记录峰值速度的最大值
    var peakSpeedMps: Double?
    /// 当天排便总次数
    var poopCount: Int
    /// 当天硬便次数
    var poopHardCount: Int
    /// 当天软便次数
    var poopSoftCount: Int
    /// 当天稀便次数
    var poopWateryCount: Int

    /// 未标记性状的排便次数
    var poopUnmarkedCount: Int {
        max(0, poopCount - poopHardCount - poopSoftCount - poopWateryCount)
    }

    init(
        dayKey: String,
        status: Status,
        sessionCount: Int = 0,
        trackedSessionCount: Int = 0,
        distanceM: Double = 0,
        durationSeconds: TimeInterval = 0,
        moderatePlusSeconds: TimeInterval? = nil,
        stopShare: Double? = nil,
        peakSpeedMps: Double? = nil,
        poopCount: Int = 0,
        poopHardCount: Int = 0,
        poopSoftCount: Int = 0,
        poopWateryCount: Int = 0
    ) {
        self.dayKey = dayKey
        self.status = status
        self.sessionCount = sessionCount
        self.trackedSessionCount = trackedSessionCount
        self.distanceM = distanceM
        self.durationSeconds = durationSeconds
        self.moderatePlusSeconds = moderatePlusSeconds
        self.stopShare = stopShare
        self.peakSpeedMps = peakSpeedMps
        self.poopCount = poopCount
        self.poopHardCount = poopHardCount
        self.poopSoftCount = poopSoftCount
        self.poopWateryCount = poopWateryCount
    }

    var isKnown: Bool {
        status != .unknown
    }
}

/// 近期窗口和基线窗口的比较（方案 §8.2）
struct WalkTrend: Equatable {
    enum Status: Equatable {
        case insufficientData
        case stable
        case distanceDecline
        case intensityDecline
    }

    var status: Status
    var baselineKnownDays: Int
    var recentKnownDays: Int
    var baselineMedianDistanceM: Double?
    var recentMedianDistanceM: Double?
    /// 近期 ÷ 基线
    var distanceRatio: Double?
    var baselineMedianIntensitySeconds: Double?
    var recentMedianIntensitySeconds: Double?
    var intensityRatio: Double?

    /// 距离比（近期中位数 ÷ 基线中位数）；数据不足时为 nil
    var distanceDeclinePercent: Double? {
        distanceRatio.map { (1 - $0) * 100 }
    }
}

/// 日聚合与趋势
struct WalkAnalysis: Equatable {
    /// 今天之前 63 天到昨天，按日期升序
    var daily: [WalkDailyStat]
    var trend: WalkTrend
    /// 从昨天往前连续没有记录的天数；不够格提示时为 nil（§8.3）
    var noRecordGapDays: Int?
}

/// 遛狗页签上的一条提示。全部是固定模板，只填数字和药名
struct WalkInsight: Identifiable, Equatable {
    enum Kind: Equatable {
        case noRecordGap
        case activityDecline
        case intensityDecline
        case bothDecline
        case intakeSteady
        case weightLoss
    }

    enum Level: Int, Equatable {
        case blue
        case orange
        case red
    }

    var kind: Kind
    var title: String
    var body: String
    var level: Level

    var id: Kind { kind }
}

/// 进食摄入的近期和基线比较（方案 §10.1）。和这只狗自己比，不和目标比
struct WalkIntakeComparison: Equatable {
    var recentAverageKcal: Double
    var baselineAverageKcal: Double
    /// 近期 ÷ 基线
    var ratio: Double
}

/// 用药时间线上的一条：什么时候开始、什么时候停。由 PetMedicalStore 提供
struct WalkMedicationPeriod: Equatable {
    var name: String
    var startedAt: Date
    /// 停药日期；仍在用的为 nil
    var endedAt: Date?
}

/// 一次开始或停用
struct WalkMedicationChange: Hashable {
    var name: String
    var date: Date
}

/// 用药上下文（方案 §10.2）：只并列陈述，不做因果推断
struct WalkMedicationContext: Equatable {
    /// 近 14 天内开始的药，按日期倒序
    var started: [WalkMedicationChange]
    /// 近 14 天内停用的药，按日期倒序
    var stopped: [WalkMedicationChange]
    /// 目前用药中的药名
    var ongoing: [String]
}

/// 和这只狗自己的历史比：两个窗口的中位数（方案 §8、§10）
enum WalkActivityAnalyzer {
    // 判定阈值：初始经验值，积累真实数据后再调
    static let baselineWindowDays = 28
    static let recentWindowDays = 7
    static let minimumBaselineKnownDays = 5
    static let minimumRecentKnownDays = 4
    static let minimumBaselineDistanceM = 500.0
    static let declineRatio = 0.70
    static let minimumBaselineIntensitySeconds = 60.0
    static let intensityDistanceFloorRatio = 0.85
    static let lateSlowdownRatio = 0.70
    static let regularTrackingKnownDays = 12
    static let noRecordGapDays = 3
    // 强度下降的前提：当天有手表或手机记录（只有补录的日子中高强度未知）
    static let intensityRecentKnownDays = 4
    static let intensityBaselineKnownDays = 5
    // 摄入判定用的窗口和阈值，理由见 §10.1
    static let intakeWindowDays = 7
    static let intakeBaselineWindowDays = 28
    static let intakeMinimumRecordedDays = 4
    static let intakeBaselineMinimumRecordedDays = 5
    static let intakeSteadyRatio = 0.90
    static let intakeDeclineRatio = 0.75
    /// 用药上下文看最近几天
    static let medicationContextDays = 14
    /// 日聚合往回看多少天：基线窗口加上无记录间隔要的 28 天
    static let analysisDays = 63

    private static let secondsPerDay: TimeInterval = 24 * 3600

    // MARK: 日聚合与趋势

    /// 入口，和 weightAnalysis(for:now:) 的写法对应。sessions 和 marks 只传这只狗的；
    /// profile 不传按成年中型犬标准口径（1.5 m/s），页面里都按宠物档案算
    static func analyze(
        sessions: [WalkSession],
        restDayMarks: [RestDayMark],
        profile: WalkIntensityProfile = .standard,
        now: Date = Date()
    ) -> WalkAnalysis {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let sessionsByDay = Dictionary(grouping: sessions, by: \.dayKey)
        let marksByDay = Dictionary(grouping: restDayMarks, by: \.dayKey)

        var daily: [WalkDailyStat] = []
        for offset in stride(from: analysisDays, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = PetFeedingStore.dayKey(for: day)
            daily.append(dailyStat(
                dayKey: key,
                sessions: sessionsByDay[key] ?? [],
                hasMark: !(marksByDay[key] ?? []).isEmpty,
                now: now,
                profile: profile
            ))
        }

        // 下标 0 是 63 天前；昨天在最后
        let recent = Array(daily.suffix(recentWindowDays))
        let baseline = Array(daily.suffix(recentWindowDays + baselineWindowDays).prefix(baselineWindowDays))
        let trend = compare(recent: recent, baseline: baseline)
        return WalkAnalysis(daily: daily, trend: trend, noRecordGapDays: noRecordGap(daily: daily))
    }

    /// 一天的指标。同一天既有会话又有「没遛」标记时以会话为准
    static func dailyStat(
        dayKey: String,
        sessions: [WalkSession],
        hasMark: Bool,
        now: Date,
        profile: WalkIntensityProfile = .standard
    ) -> WalkDailyStat {
        guard !sessions.isEmpty else {
            return WalkDailyStat(dayKey: dayKey, status: hasMark ? .restDay : .unknown)
        }
        let tracked = sessions.filter(\.hasSpeedData)
        let trackedDuration = tracked.reduce(0) { $0 + $1.durationSeconds(now: now) }
        let peak = tracked.compactMap { session in
            session.speedHistogram.isEmpty ? nil : peakSpeedMps(session.speedHistogram)
        }.max()
        return WalkDailyStat(
            dayKey: dayKey,
            status: .recorded,
            sessionCount: sessions.count,
            trackedSessionCount: tracked.count,
            distanceM: sessions.reduce(0) { $0 + $1.effectiveDistanceM },
            durationSeconds: sessions.reduce(0) { $0 + $1.durationSeconds(now: now) },
            moderatePlusSeconds: tracked.isEmpty ? nil : tracked.reduce(0) { $0 + $1.moderatePlusSeconds(profile: profile) },
            stopShare: trackedDuration > 0 ? tracked.reduce(0) { $0 + $1.stopSeconds } / trackedDuration : nil,
            peakSpeedMps: peak,
            poopCount: sessions.reduce(0) { $0 + $1.poopCount },
            poopHardCount: sessions.reduce(0) { $0 + $1.poopCount(of: .hard) },
            poopSoftCount: sessions.reduce(0) { $0 + $1.poopCount(of: .soft) },
            poopWateryCount: sessions.reduce(0) { $0 + $1.poopCount(of: .watery) }
        )
    }

    static func compare(recent: [WalkDailyStat], baseline: [WalkDailyStat]) -> WalkTrend {
        let baselineKnown = baseline.filter(\.isKnown)
        let recentKnown = recent.filter(\.isKnown)
        let baselineMedian = median(baselineKnown.map(\.distanceM))
        let recentMedian = median(recentKnown.map(\.distanceM))
        var trend = WalkTrend(
            status: .insufficientData,
            baselineKnownDays: baselineKnown.count,
            recentKnownDays: recentKnown.count,
            baselineMedianDistanceM: baselineMedian,
            recentMedianDistanceM: recentMedian,
            distanceRatio: nil,
            baselineMedianIntensitySeconds: nil,
            recentMedianIntensitySeconds: nil,
            intensityRatio: nil
        )
        guard baselineKnown.count >= minimumBaselineKnownDays, recentKnown.count >= minimumRecentKnownDays,
              let baselineMedian, let recentMedian, baselineMedian > 0 else {
            return trend
        }
        trend.distanceRatio = recentMedian / baselineMedian

        // 强度只看有值的日子：只有补录的日子中高强度是未知的
        let baselineTracked = baselineKnown.compactMap(\.moderatePlusSeconds)
        let recentTracked = recentKnown.compactMap(\.moderatePlusSeconds)
        if baselineTracked.count >= intensityBaselineKnownDays, recentTracked.count >= intensityRecentKnownDays,
           let baselineIntensity = median(baselineTracked), let recentIntensity = median(recentTracked) {
            trend.baselineMedianIntensitySeconds = baselineIntensity
            trend.recentMedianIntensitySeconds = recentIntensity
            trend.intensityRatio = baselineIntensity > 0 ? recentIntensity / baselineIntensity : nil
        }

        let distanceDecline = recentMedian <= baselineMedian * declineRatio && baselineMedian >= minimumBaselineDistanceM
        if distanceDecline {
            trend.status = .distanceDecline
            return trend
        }
        if let intensityRatio = trend.intensityRatio, let ratio = trend.distanceRatio,
           intensityRatio <= declineRatio, ratio >= intensityDistanceFloorRatio,
           let baselineIntensity = trend.baselineMedianIntensitySeconds, baselineIntensity >= minimumBaselineIntensitySeconds {
            trend.status = .intensityDecline
            return trend
        }
        trend.status = .stable
        return trend
    }

    /// 从昨天往前数，连续 unknown 的天数达到 3 天，且再往前的 28 天里已知日不少于 12 天才提示。
    /// 平时就记得零零散散的不提示
    static func noRecordGap(daily: [WalkDailyStat]) -> Int? {
        var gap = 0
        for day in daily.reversed() {
            if day.status != .unknown { break }
            gap += 1
        }
        guard gap >= noRecordGapDays else { return nil }
        let beforeGap = daily.dropLast(gap).suffix(baselineWindowDays)
        return beforeGap.filter(\.isKnown).count >= regularTrackingKnownDays ? gap : nil
    }

    // MARK: 进食摄入

    /// 近期窗口是今天之前 7 个自然日，基线窗口是再往前的 28 个自然日，各取有进食记录的那些天的日均。
    /// 近期至少 4 天、基线至少 5 天有记录，否则返回 nil
    static func intakeComparison(feedingLogs: [FeedingLogEntry], now: Date = Date()) -> WalkIntakeComparison? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let kcalByDay = Dictionary(grouping: feedingLogs, by: \.dayKey)
            .mapValues { $0.reduce(0) { $0 + $1.kcal } }

        func average(daysBackFrom start: Int, _ count: Int) -> (sum: Double, days: Int)? {
            var total: Double = 0
            var days = 0
            for offset in start..<(start + count) {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                if let kcal = kcalByDay[PetFeedingStore.dayKey(for: day)], kcal > 0 {
                    total += kcal
                    days += 1
                }
            }
            return (total, days)
        }

        guard let recent = average(daysBackFrom: 1, intakeWindowDays),
              let baseline = average(daysBackFrom: 1 + intakeWindowDays, intakeBaselineWindowDays),
              recent.days >= intakeMinimumRecordedDays, baseline.days >= intakeBaselineMinimumRecordedDays,
              baseline.sum > 0 else {
            return nil
        }
        let recentAverage = recent.sum / Double(recent.days)
        let baselineAverage = baseline.sum / Double(baseline.days)
        return WalkIntakeComparison(recentAverageKcal: recentAverage, baselineAverageKcal: baselineAverage, ratio: recentAverage / baselineAverage)
    }

    // MARK: 用药上下文

    /// 近 14 天内开始和停用的药，以及目前用药中的药名
    static func medicationContext(_ periods: [WalkMedicationPeriod], now: Date = Date()) -> WalkMedicationContext {
        let cutoff = now.addingTimeInterval(-Double(medicationContextDays) * secondsPerDay)
        var started: [WalkMedicationChange] = []
        var stopped: [WalkMedicationChange] = []
        var ongoing: [String] = []
        for period in periods {
            if period.startedAt >= cutoff {
                started.append(WalkMedicationChange(name: period.name, date: period.startedAt))
            }
            if let endedAt = period.endedAt {
                if endedAt >= cutoff {
                    stopped.append(WalkMedicationChange(name: period.name, date: endedAt))
                }
            } else {
                ongoing.append(period.name)
            }
        }
        started.sort { $0.date > $1.date }
        stopped.sort { $0.date > $1.date }
        return WalkMedicationContext(started: started, stopped: stopped, ongoing: ongoing)
    }

    // MARK: 提示

    /// 趋势加上体重分析和用药时间线，生成提示列表。按优先级排好，页面上只显示第一条
    static func insights(
        walk: WalkAnalysis,
        intake: WalkIntakeComparison?,
        weightTrend: WeightTrend?,
        medications: [WalkMedicationPeriod],
        now: Date = Date()
    ) -> [WalkInsight] {
        var result: [WalkInsight] = []
        let trend = walk.trend
        let newMedications = medicationContext(medications, now: now).started.map(\.name)
        let medicationSuffix = newMedications.isEmpty ? "" : "同期新增用药：\(newMedications.joined(separator: "、"))。"

        if trend.status == .distanceDecline, let intake {
            if intake.ratio < intakeDeclineRatio {
                result.append(WalkInsight(
                    kind: .bothDecline,
                    title: "活动和进食都比平时少",
                    body: "近 7 天遛狗距离少\(percentText(trend.distanceDeclinePercent))，日均摄入比平时少\(percentText((1 - intake.ratio) * 100))。建议尽快联系兽医。本提示不构成诊断。",
                    level: .red
                ))
            } else if intake.ratio >= intakeSteadyRatio {
                result.append(WalkInsight(
                    kind: .intakeSteady,
                    title: "最近动得少，吃得没少",
                    body: "近 7 天遛狗距离比平时少\(percentText(trend.distanceDeclinePercent))，摄入和平时差不多。可以留意体重变化。",
                    level: .blue
                ))
            }
        }
        if trend.status == .stable, weightTrend?.direction == .losing {
            result.append(WalkInsight(
                kind: .weightLoss,
                title: "活动量没变，体重在下降",
                body: "近 4 周遛狗距离基本稳定，但体重趋势为「真的瘦了」。建议带上进食、体重和遛狗记录与兽医讨论。",
                level: .orange
            ))
        }
        if trend.status == .distanceDecline, let recent = trend.recentMedianDistanceM, let baseline = trend.baselineMedianDistanceM {
            result.append(WalkInsight(
                kind: .activityDecline,
                title: "近 7 天遛狗比平时少",
                body: "近 7 天日均\(distanceText(recent))，之前 4 周日均\(distanceText(baseline))（少\(percentText(trend.distanceDeclinePercent))）。这是非诊断性观察，建议结合精神和食欲判断，必要时与兽医讨论。\(medicationSuffix)",
                level: .orange
            ))
        }
        if trend.status == .intensityDecline, let intensityRatio = trend.intensityRatio {
            result.append(WalkInsight(
                kind: .intensityDecline,
                title: "路没少走，走得慢了",
                body: "近 7 天快走和小跑的时间比平时少\(percentText((1 - intensityRatio) * 100))。这是非诊断性观察，建议结合精神和食欲判断。",
                level: .orange
            ))
        }
        if let gap = walk.noRecordGapDays {
            result.append(WalkInsight(
                kind: .noRecordGap,
                title: "已经 \(gap) 天没有遛狗记录",
                body: "这几天确实没遛，点「标记没遛」；遛了但没记，点「补录」，或检查手表有没有同步。",
                level: .blue
            ))
        }
        return result
    }

    // MARK: 文本

    /// 距离：1 公里以上保留一位小数，不足的按米
    static func distanceText(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000)
        }
        return "\(Int(meters.rounded())) 米"
    }

    /// 百分比：四舍五入到整数，前面不带负号
    static func percentText(_ percent: Double?) -> String {
        guard let percent else { return "—" }
        return "\(Int(max(0, percent).rounded()))%"
    }

    /// 升序排列后的中位数；偶数个取中间两个的平均
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[middle]
        }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
}
