import Foundation

/// 项圈一条分钟记录，已换算到本地绝对时间。
///
/// 这是 App 侧的**唯一数据源**：分段、日聚合、基线、当日 KPI 全部从它推导，
/// 不再依赖服务端下发的聚合结果，也就不存在「服务端与本地算法不一致」的漂移。
struct CollarMinuteRecord: Codable, Equatable {
    /// 该分钟的起点
    var minute: Date
    var scratchSeconds: Int
    var shakeCount: Int
    var activityPct: Int
    var isSleep: Bool

    /// 一分钟里抓挠超过 15 秒才算「抓挠分钟」，否则只当作普通活动里的抖动
    static let scratchMinuteThreshold = 15
    /// 活动占比过半点算「活动分钟」
    static let activeMinuteThreshold = 50

    var kind: BehaviorKind {
        if isSleep { return .deepSleep }
        if scratchSeconds >= Self.scratchMinuteThreshold { return .scratch }
        if activityPct >= Self.activeMinuteThreshold { return .active }
        return .rest
    }
}

/// 把 BLE 拉到的原始记录加工成界面需要的 HealthSummary
enum PetHealthSummaryBuilder {

    /// 本地保留天数，与 14 天基线窗口一致
    static let retentionDays = 14

    // MARK: - 原始记录 → 分钟记录

    /// 用「同步时刻 − 设备 uptime 差」定位绝对时间。
    /// 不依赖项圈时钟：它没有 32.768kHz 晶振，深睡漂移可达 ±5%，
    /// 拿它当绝对时间会让记录整体偏移几十分钟。
    static func minutes(
        from result: CollarSyncResult,
        calendar: Calendar = .current
    ) -> [CollarMinuteRecord] {
        guard !result.records.isEmpty else { return [] }

        let now = result.syncedAt
        let anchorUptime = result.info?.uptimeSec ?? (result.records.map { $0.uptimeSec }.max() ?? 0)

        var output: [CollarMinuteRecord] = []
        output.reserveCapacity(result.records.count)

        for record in result.records {
            let age: UInt32 = anchorUptime >= record.uptimeSec ? anchorUptime - record.uptimeSec : 0
            let absolute = now.addingTimeInterval(-Double(age))
            let minute = calendar.date(
                from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: absolute)
            ) ?? absolute

            output.append(
                CollarMinuteRecord(
                    minute: minute,
                    scratchSeconds: Int(record.scratchSec),
                    shakeCount: Int(record.shakeCount),
                    activityPct: Int(record.activityPct),
                    isSleep: record.isSleep
                )
            )
        }
        return output
    }

    // MARK: - 合并与裁剪

    /// 同一分钟以新数据为准，避免重复同步把统计翻倍
    static func merge(
        existing: [CollarMinuteRecord],
        incoming: [CollarMinuteRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [CollarMinuteRecord] {
        var table: [Date: CollarMinuteRecord] = [:]
        for item in existing { table[item.minute] = item }
        for item in incoming { table[item.minute] = item }

        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 24 * 3600)
        return table.values
            .filter { $0.minute >= cutoff }
            .sorted { $0.minute < $1.minute }
    }

    // MARK: - 分段

    /// 连续同类型的分钟合并成一段，图表里不会变成一堆 1 分钟的碎片
    static func segments(
        from minutes: [CollarMinuteRecord],
        day: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [BehaviorSegment] {
        let dayStart = calendar.startOfDay(for: day)
        let dayEnd = dayStart.addingTimeInterval(24 * 3600)
        let today = minutes.filter { $0.minute >= dayStart && $0.minute < dayEnd }
        guard !today.isEmpty else { return [] }

        var output: [BehaviorSegment] = []
        var runKind: BehaviorKind?
        var runStart: Date?
        var runEnd: Date?

        func flush() {
            guard let kind = runKind, let start = runStart, let end = runEnd else { return }
            output.append(BehaviorSegment(kind: kind, start: start, end: min(end, now)))
        }

        for item in today {
            let kind = item.kind
            let end = item.minute.addingTimeInterval(60)

            if kind == runKind, let lastEnd = runEnd, item.minute.timeIntervalSince(lastEnd) <= 60 {
                runEnd = end
            } else {
                flush()
                runKind = kind
                runStart = item.minute
                runEnd = end
            }
        }
        flush()
        return output
    }

    // MARK: - 日聚合

    static func daily(
        from minutes: [CollarMinuteRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DailyBehaviorPoint] {
        guard !minutes.isEmpty else { return [] }

        var buckets: [Date: [CollarMinuteRecord]] = [:]
        for item in minutes {
            let day = calendar.startOfDay(for: item.minute)
            buckets[day, default: []].append(item)
        }

        let days = buckets.keys.sorted()
        return days.map { day in
            let items = buckets[day] ?? []
            return DailyBehaviorPoint(
                day: day,
                scratchSeconds: items.reduce(0) { $0 + $1.scratchSeconds },
                shakeCount: items.reduce(0) { $0 + $1.shakeCount },
                activityMinutes: items.filter { $0.kind == .active }.count,
                nightWakeCount: nightWakeCount(in: items, day: day, calendar: calendar),
                sleepMinutes: items.filter { $0.kind == .deepSleep }.count
            )
        }
    }

    /// 夜间窗口定为前一天 20:00 到当天 08:00。
    /// 只统计「连续醒着 ≥2 分钟」的片段，翻个身就记一次夜醒会把数字放大到没有意义
    static func nightWakeCount(
        in items: [CollarMinuteRecord],
        day: Date,
        calendar: Calendar = .current
    ) -> Int {
        let windowStart = day.addingTimeInterval(-4 * 3600)
        let windowEnd = day.addingTimeInterval(8 * 3600)
        let ordered = items
            .filter { $0.minute >= windowStart && $0.minute < windowEnd }
            .sorted { $0.minute < $1.minute }
        guard !ordered.isEmpty else { return 0 }

        var wakes = 0
        var awakeRun = 0
        for item in ordered {
            if item.kind == .deepSleep {
                if awakeRun >= 2 { wakes += 1 }
                awakeRun = 0
            } else {
                awakeRun += 1
            }
        }
        return wakes
    }

    // MARK: - 汇总

    static func summary(
        petID: UUID,
        minutes: [CollarMinuteRecord],
        batteryMilliVolt: Int?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HealthSummary {
        let dayStart = calendar.startOfDay(for: now)
        let today = minutes.filter { $0.minute >= dayStart }

        let dailyPoints = daily(from: minutes, now: now, calendar: calendar)

        // 昨夜夜醒要跨零点，单独按昨天那一桶算
        let yesterday = calendar.date(byAdding: .day, value: -1, to: dayStart) ?? dayStart
        let lastNight = minutes.filter {
            $0.minute >= yesterday.addingTimeInterval(20 * 3600) && $0.minute < dayStart.addingTimeInterval(8 * 3600)
        }
        let wakes = nightWakeCount(in: lastNight, day: dayStart, calendar: calendar)

        return HealthSummary(
            petID: petID,
            generatedAt: now,
            segments: segments(from: minutes, day: now, now: now, calendar: calendar),
            daily: dailyPoints,
            baseline: PetHealthStore.makeBaseline(from: dailyPoints),
            batteryMilliVolt: batteryMilliVolt,
            scratchSecondsToday: today.reduce(0) { $0 + $1.scratchSeconds },
            shakeCountToday: today.reduce(0) { $0 + $1.shakeCount },
            nightWakeCountLastNight: wakes
        )
    }
}
