import Foundation

/// 演示数据：没有真机时让图表与告警链路可完整走通。
/// 以 petID 为种子，同一只宠物的演示曲线稳定不跳变。
enum PetHealthDemoData {

    struct SeededRandom {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let value = (state >> 11) & 0x1F_FFFF_FFFF_FFFF
            return Double(value) / Double(0x20_0000_0000_0000)
        }
        mutating func int(in range: ClosedRange<Int>) -> Int {
            let span = range.upperBound - range.lowerBound + 1
            return range.lowerBound + Int(next() * Double(span)) % span
        }
    }

    static func seed(for petID: UUID) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for byte in petID.uuidString.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return hash
    }

    static func device(petID: UUID) -> CollarDevice {
        CollarDevice(
            id: "DEMO-\(petID.uuidString.prefix(4))",
            petID: petID,
            displayName: "演示项圈",
            firmwareVersion: "0.9.2-demo",
            batteryMilliVolt: 3960,
            lastSeen: Date().addingTimeInterval(-18 * 60),
            powerState: .on,
            lastScratchSeconds: 214
        )
    }

    static func summary(for petID: UUID, now: Date = Date()) -> HealthSummary {
        var random = SeededRandom(seed: seed(for: petID))
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: now)
        let segments = makeSegments(dayStart: dayStart, now: now, random: &random)
        let daily = makeDaily(now: now, random: &random)

        let scratchToday = segments
            .filter { $0.kind == .scratch }
            .reduce(0.0) { $0 + $1.minutes } * 60

        return HealthSummary(
            petID: petID,
            generatedAt: now,
            segments: segments,
            daily: daily,
            baseline: PetHealthStore.makeBaseline(from: daily),
            batteryMilliVolt: 3960,
            scratchSecondsToday: Int(scratchToday.rounded()),
            shakeCountToday: random.int(in: 6...22),
            nightWakeCountLastNight: random.int(in: 1...5)
        )
    }

    private static func makeSegments(dayStart: Date, now: Date, random: inout SeededRandom) -> [BehaviorSegment] {
        var segments: [BehaviorSegment] = []
        let totalHours = min(24, max(1, Int(now.timeIntervalSince(dayStart) / 3600)))
        var cursor = dayStart

        for hour in 0..<totalHours {
            let blockStart = dayStart.addingTimeInterval(TimeInterval(hour) * 3600)
            let blockEnd = min(blockStart.addingTimeInterval(3600), now)
            guard blockEnd > blockStart else { continue }

            let kind: BehaviorKind
            switch hour {
            case 0..<6, 22..<24:
                kind = pick(random.next(), sleep: 0.82, rest: 0.18)
            case 6..<8:
                kind = pick(random.next(), sleep: 0.05, rest: 0.45)
            case 8..<10:
                // 早饭后回笼觉：白天也会睡，统计必须覆盖
                kind = pick(random.next(), sleep: 0.28, rest: 0.32)
            case 10..<12:
                kind = pick(random.next(), sleep: 0.12, rest: 0.33)
            case 12..<15:
                kind = pick(random.next(), sleep: 0.55, rest: 0.32)
            case 15..<19:
                kind = pick(random.next(), sleep: 0.14, rest: 0.36)
            default:
                kind = pick(random.next(), sleep: 0.18, rest: 0.42)
            }

            // 每小时后段切出一次抓挠，形成更接近真实的碎片化时间轴
            let splitRatio = 0.55 + random.next() * 0.25
            let splitPoint = blockStart.addingTimeInterval(blockEnd.timeIntervalSince(blockStart) * splitRatio)

            if kind != .deepSleep && random.next() < 0.45 && splitPoint < blockEnd {
                segments.append(BehaviorSegment(kind: kind, start: blockStart, end: splitPoint))
                segments.append(
                    BehaviorSegment(
                        kind: .scratch,
                        start: splitPoint,
                        end: min(blockEnd, splitPoint.addingTimeInterval(TimeInterval(random.int(in: 60...420))))
                    )
                )
                if let last = segments.last, last.end < blockEnd {
                    segments.append(BehaviorSegment(kind: kind, start: last.end, end: blockEnd))
                }
            } else {
                segments.append(BehaviorSegment(kind: kind, start: blockStart, end: blockEnd))
            }
            cursor = blockEnd
        }

        _ = cursor
        return segments.sorted { $0.start < $1.start }
    }

    /// 按「深睡 / 静息 / 其余归活动」的累计概率取状态
    private static func pick(_ roll: Double, sleep: Double, rest: Double) -> BehaviorKind {
        if roll < sleep { return .deepSleep }
        if roll < sleep + rest { return .rest }
        return .active
    }

    private static func makeDaily(now: Date, random: inout SeededRandom) -> [DailyBehaviorPoint] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var points: [DailyBehaviorPoint] = []

        for offset in stride(from: 13, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            // 第 10 天安排一次抓挠飙升，用于验证告警与基线上限的视觉效果
            let isSpikeDay = offset == 3
            let base = isSpikeDay ? 640 : 190
            let jitter = random.int(in: -70...90)
            points.append(
                DailyBehaviorPoint(
                    day: day,
                    scratchSeconds: max(20, base + jitter),
                    shakeCount: isSpikeDay ? 34 : random.int(in: 4...18),
                    activityMinutes: random.int(in: 120...260),
                    nightWakeCount: random.int(in: 0...4),
                    // 犬猫全天睡眠 9–13 小时，含日间小睡；抓挠飙升日睡得更碎
                    sleepMinutes: isSpikeDay ? random.int(in: 470...560) : random.int(in: 540...780)
                )
            )
        }
        return points
    }
}
