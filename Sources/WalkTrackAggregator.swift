import Foundation

// MARK: - 输入与输出

/// 一个定位样本：手表路线里的点，或手机定位
struct WalkTrackSample {
    var time: Date
    var latitude: Double
    var longitude: Double
    /// 水平精度（米）
    var accuracy: Double
}

/// 一次遛狗的聚合结果：只有汇总值，路线最多 60 个点
struct WalkTrackSummary {
    var startedAt: Date?
    /// 算进去的最后一个样本的时间
    var lastSampleAt: Date?
    /// 最后一次确认位移的时间，自动结束靠它
    var lastMovementAt: Date?
    var distanceM: Double
    /// 乘车路段的长度，只记录、不计入距离
    var excludedDistanceM: Double
    var movingSeconds: TimeInterval
    /// 低速（0.3–1.5 m/s）的秒数
    var lowSeconds: TimeInterval
    /// 中高强度（中速加高速）的秒数
    var moderatePlusSeconds: TimeInterval
    var stopSeconds: TimeInterval
    var stopCount: Int
    var speedHistogram: [Int]
    var speedByMinute: [Double]
    var vehicleMinutes: [Int]
    /// 没有合格定位的时段占比
    var lowQualityShare: Double
    var hasVehicle: Bool
    var hasPoorAccuracy: Bool
    var route: WalkRoute

    static let empty = WalkTrackSummary(
        startedAt: nil, lastSampleAt: nil, lastMovementAt: nil, distanceM: 0, excludedDistanceM: 0,
        movingSeconds: 0, lowSeconds: 0, moderatePlusSeconds: 0, stopSeconds: 0, stopCount: 0,
        speedHistogram: [], speedByMinute: [], vehicleMinutes: [], lowQualityShare: 0,
        hasVehicle: false, hasPoorAccuracy: false, route: WalkRoute(latitude: [], longitude: [], secondOffsets: [])
    )
}

/// 聚合算法的常数。和 tools/walk-harness/aggregator.js 的 WALK_CONSTANTS 一一对应
enum WalkTrackConstants {
    static let maxAccuracyM = 40.0                    // 超过这个精度的定位不参与计算
    static let smoothingAlpha = 0.4                   // 平滑系数
    static let anchorRadiusMinM = 15.0                // 出圈半径下限
    static let anchorRadiusMaxM = 40.0                // 出圈半径上限
    static let anchorRadiusAccuracyFactor = 1.2
    static let confirmSeconds: TimeInterval = 5       // 出圈后要持续这么久才确认
    static let vehicleSpeedMps = 6.0                  // 超过这个速度视为乘车
    static let vehicleWindowSeconds: TimeInterval = 5 // 判乘车用的短窗口（6 m/s 远高于定位噪声，窗口可以短）
    static let vehicleMinSeconds: TimeInterval = 3    // 短窗口速度要连续超过 3 秒才算乘车，单次跳点不算
    static let speedWindowSeconds: TimeInterval = 30  // 速度的取样窗口
    static let sparseGapSeconds: TimeInterval = 60    // 相邻合格定位超过它算「没有合格定位」
    static let poorAccuracyShare = 0.30               // 没有合格定位的时段占比达到它就标 poorAccuracy
    static let tailMinMeters = 5.0                    // 收尾时不足这个长度的尾段不补
    static let stationarySpeedMps = 0.3               // 移动中窗口速度掉到它以下算停下
    static let enterMovingSpeedMps = 0.4              // 停下后要回到它以上才算重新移动（两边不一样，噪声不会让状态来回跳）
    static let minMovingSeconds: TimeInterval = 10    // 不足 10 秒的「移动」是噪声，算静止
    static let backdateRadiusM = 5.0                  // 判定停下之后往前找：离停留点不超过这个距离的移动段并进停留
    static let minStopSeconds: TimeInterval = 30      // 不足 30 秒的停留不算停留
    static let histogramBinMps = 0.25
    /// 中速区的第一格（下标 = 速度 ÷ histogramBinMps），低速区是下标 1 到它的前一格
    static let moderateZoneFirstBin = 6
    /// 展示层的嗅闻/散步分界（§0.6 D，只动展示不动数据）：0.75 m/s，嗅闻取下标 1–2，散步取下标 3–5
    static let sniffZoneLastBin = 2
    /// 展示层的小跑/冲刺分界（§0.6 D）：3.5 m/s。原高速界 3.0 上调：狗的正常小跑就能过 3.0，按狗的体型定
    static let sprintZoneFirstBin = 14
    static let maxRoutePoints = 60
    static let routeToleranceM = 8.0
}

private let earthRadiusM = 6_371_008.8

/// 球面上的直线距离
func distanceMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
    let rad = Double.pi / 180
    let dLat = (lat2 - lat1) * rad
    let dLon = (lon2 - lon1) * rad
    let a = pow(sin(dLat / 2), 2) + cos(lat1 * rad) * cos(lat2 * rad) * pow(sin(dLon / 2), 2)
    return 2 * earthRadiusM * asin(min(1, sqrt(a)))
}

/// 速度直方图第 95 百分位所在格的中心速度：峰值速度
func peakSpeedMps(_ speedHistogram: [Int], binMps: Double = WalkTrackConstants.histogramBinMps) -> Double {
    let total = speedHistogram.reduce(0, +)
    if total <= 0 { return 0 }
    var cumulative = 0
    for bin in 0..<speedHistogram.count {
        cumulative += speedHistogram[bin]
        if cumulative * 100 > total * 95 { return (Double(bin) + 0.5) * binMps }
    }
    return 0
}

/// 后半程变慢：去掉乘车路段的分钟后，后三分之一分钟的均速 ÷ 前三分之一 ≤ ratio。
/// 分钟太少（不足 3 个）不判
func slowedLater(speedByMinute: [Double], vehicleMinutes: [Int], ratio: Double = 0.7) -> Bool {
    let vehicle = Set(vehicleMinutes)
    let minutes = speedByMinute.enumerated().filter { !vehicle.contains($0.offset) }.map(\.element)
    if minutes.count < 3 { return false }
    let third = max(1, minutes.count / 3)
    let head = minutes.prefix(third)
    let tail = minutes.suffix(third)
    let mean = { (values: ArraySlice<Double>) in values.reduce(0, +) / Double(values.count) }
    return mean(tail) <= mean(head) * ratio
}

// MARK: - 聚合器

/// 把一串定位样本算成一次遛狗的汇总：距离、停留、速度分区、逐分钟速度、抽稀路线。
/// 锚点法：位置出圈并持续 5 秒才确认位移，太快的段按乘车处理。
/// 和 tools/walk-harness/aggregator.js 逐行对应，改一处要同步另一处。
/// 内部加锁，定位回调和界面可以同时调用
final class WalkTrackAggregator {
    private enum SegmentState {
        case gap          // 没有合格定位
        case vehicle      // 乘车路段
        case stationary   // 静止
        case moving       // 移动
    }

    fileprivate struct SmoothedPoint {
        var t: TimeInterval
        var lat: Double
        var lon: Double
        var acc: Double
        var speed: Double
        var short: Double
        var vehicle = false
        var gap = false
    }

    struct Live {
        var startedAt: Date?
        var distanceM: Double
        var speedMps: Double
        /// 最近一次确认位移的时间，自动结束靠它
        var lastMovementAt: Date?
        var lastSampleAt: Date?
    }

    private let lock = NSLock()
    /// 第一个样本的时间。内部的时间都从 0 秒算起，数值小、比较不受浮点误差影响
    private var origin: Date?
    private var points: [SmoothedPoint] = []
    private var anchorIndex = -1
    private var pendingSince: TimeInterval?
    private var fastSince: TimeInterval?
    private var distanceM = 0.0
    private var excludedDistanceM = 0.0
    private var lastMovementAt: TimeInterval?
    private var sawVehicle = false
    /// 最近一个断点（没有合格定位或乘车）的下标
    private var lastBreakIndex = -1

    /// 喂一个样本。精度不合格、数值不是有限值、时间没有前进的样本丢弃，返回 false
    @discardableResult
    func add(_ sample: WalkTrackSample) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !(sample.accuracy >= 0) || sample.accuracy > WalkTrackConstants.maxAccuracyM { return false }
        if !sample.time.timeIntervalSince1970.isFinite || !sample.latitude.isFinite || !sample.longitude.isFinite { return false }
        if origin == nil { origin = sample.time }
        let t = sample.time.timeIntervalSince(origin!)
        if let last = points.last, t <= last.t { return false }

        let previous = points.last
        let gap = previous != nil && (t - previous!.t) > WalkTrackConstants.sparseGapSeconds
        // 换一段的开始不继承平滑位置：刚乘完车、中间断过，旧位置会把车速或断开的位移带进这一段
        var p: SmoothedPoint
        if previous == nil || gap || previous!.vehicle {
            p = SmoothedPoint(
                t: t, lat: sample.latitude, lon: sample.longitude, acc: max(0, sample.accuracy),
                speed: 0, short: 0
            )
        } else {
            let prev = previous!
            let alpha = WalkTrackConstants.smoothingAlpha
            p = SmoothedPoint(
                t: t,
                lat: prev.lat + alpha * (sample.latitude - prev.lat),
                lon: prev.lon + alpha * (sample.longitude - prev.lon),
                acc: prev.acc + alpha * (sample.accuracy - prev.acc),
                speed: 0, short: 0
            )
        }
        p.gap = gap
        if let prev = previous {
            p.speed = windowSpeed(p, windowSeconds: WalkTrackConstants.speedWindowSeconds)
            p.short = windowSpeed(p, windowSeconds: WalkTrackConstants.vehicleWindowSeconds)
        }
        points.append(p)
        if gap { lastBreakIndex = points.count - 1 }
        guard let prev = previous else {
            anchorIndex = 0
            return true
        }
        accumulate(p, previousTime: prev.t)
        return true
    }

    /// 过去 windowSeconds 秒的位移 ÷ 窗口长度。窗口起点落在两个样本之间时按时间线性插值，
    /// 否则稀疏采样（停留时 30 秒一个点）会粘在一个很旧的点上。开头不足一个窗口按实际时长。
    /// 窗口不跨过断点：乘车、断开之前的位置不参与
    private func windowSpeed(_ p: SmoothedPoint, windowSeconds: TimeInterval) -> Double {
        guard let prev = points.last else { return 0 }
        let dt = p.t - prev.t
        if dt > WalkTrackConstants.sparseGapSeconds { return 0 }
        if dt > windowSeconds { return distanceMeters(prev.lat, prev.lon, p.lat, p.lon) / dt }
        let target = p.t - windowSeconds
        let j = lastIndexAtOrBefore(points, target)
        let s = max(j, lastBreakIndex)
        var startLat = 0.0
        var startLon = 0.0
        var window: TimeInterval = 0
        if s < 0 {
            startLat = points[0].lat
            startLon = points[0].lon
            window = p.t - points[0].t
        } else if s < points.count - 1 {
            if s == j {
                let a = points[j]
                let b = points[j + 1]
                let f = (target - a.t) / (b.t - a.t)
                startLat = a.lat + f * (b.lat - a.lat)
                startLon = a.lon + f * (b.lon - a.lon)
                window = windowSeconds
            } else {
                startLat = points[s].lat
                startLon = points[s].lon
                window = p.t - points[s].t
            }
        } else {
            startLat = prev.lat
            startLon = prev.lon
            window = dt
        }
        return distanceMeters(startLat, startLon, p.lat, p.lon) / max(window, dt)
    }

    /// 锚点法：出圈、持续 5 秒才确认位移；太快的那段不加距离。
    /// 判乘车看两头：这一段的平均速度，或段里连续 3 秒以上的短窗口速度。
    /// 只看平均速度的话，步行换开车的那一段会被前面的步行拉低，汽车刚起步的二十多秒会记成高速步行
    private func accumulate(_ p: SmoothedPoint, previousTime: TimeInterval) {
        let anchor = points[anchorIndex]
        let d = distanceMeters(anchor.lat, anchor.lon, p.lat, p.lon)
        let radius = min(
            max(WalkTrackConstants.anchorRadiusMinM, WalkTrackConstants.anchorRadiusAccuracyFactor * p.acc),
            WalkTrackConstants.anchorRadiusMaxM
        )

        if p.gap {
            // 中间没有合格定位：这一段的位移照常算，但之后要重新出圈
            let elapsed = max(p.t - anchor.t, 1e-6)
            confirm(meters: d, speed: d / elapsed, sustainedFast: false)
            return
        }

        if p.short > WalkTrackConstants.vehicleSpeedMps {
            if fastSince == nil { fastSince = p.t }
        } else {
            fastSince = nil
        }
        let sustainedFast = fastSince != nil
            && (p.t - fastSince! + (p.t - previousTime) >= WalkTrackConstants.vehicleMinSeconds)

        if d < radius {
            pendingSince = nil          // 抖出去又回来，不算
            return
        }
        if pendingSince == nil {
            pendingSince = p.t           // 刚出圈，先记下
            return
        }
        if p.t - pendingSince! < WalkTrackConstants.confirmSeconds { return }

        let elapsed = max(p.t - anchor.t, 1e-6)
        confirm(meters: d, speed: d / elapsed, sustainedFast: sustainedFast)
    }

    private func confirm(meters: Double, speed: Double, sustainedFast: Bool) {
        let index = points.count - 1
        if speed > WalkTrackConstants.vehicleSpeedMps || sustainedFast {
            excludedDistanceM += meters
            sawVehicle = true
            if anchorIndex < index {
                for k in (anchorIndex + 1)...index { points[k].vehicle = true }
            }
            lastBreakIndex = index
        } else {
            distanceM += meters
        }
        lastMovementAt = points[index].t
        anchorIndex = index
        pendingSince = nil
    }

    /// 归类用的速度。每段开头不足一个窗口的部分借用这一段第一个满窗口的点的速度：
    /// 窗口太短时起点那一个点的噪声会被放大，原地不动会被判成移动
    private func speedAt(_ i: Int) -> Double {
        var s = i
        while s > 0 && !points[s].gap && !points[s].vehicle { s -= 1 }
        if points[i].t - points[s].t >= WalkTrackConstants.speedWindowSeconds { return points[i].speed }
        var k = i + 1
        while k < points.count && !points[k].gap && !points[k].vehicle
            && points[k].t - points[s].t < WalkTrackConstants.speedWindowSeconds {
            k += 1
        }
        if k >= points.count || points[k].gap || points[k].vehicle { k -= 1 }   // 这一段比窗口短，用段里最后一个点
        if k <= s { return points[i].speed }
        return points[k].speed
    }

    /// 不收尾的当前值，进行中的面板用
    func live() -> Live {
        lock.lock()
        defer { lock.unlock() }
        guard let first = points.first, let last = points.last else {
            return Live(startedAt: nil, distanceM: 0, speedMps: 0, lastMovementAt: nil, lastSampleAt: nil)
        }
        let tailSegment = tail(lastIndex: points.count - 1)
        return Live(
            startedAt: origin?.addingTimeInterval(first.t),
            distanceM: finite(distanceM + (tailSegment.counted ? tailSegment.meters : 0)),
            speedMps: last.gap || last.vehicle ? 0 : finite(speedAt(points.count - 1)),
            lastMovementAt: lastMovementAt.map { origin?.addingTimeInterval($0) } ?? nil,
            lastSampleAt: origin?.addingTimeInterval(last.t)
        )
    }

    /// 不收尾的当前路线，进行中的面板实时画图用
    func route() -> WalkRoute {
        lock.lock()
        defer { lock.unlock() }
        guard !points.isEmpty else { return WalkRoute(latitude: [], longitude: [], secondOffsets: []) }
        return makeRoute(lastIndex: points.count - 1)
    }

    /// 锚点到下标 lastIndex 那个平滑点的直线距离，不足 5 米不补；太快的也不补，记成乘车
    private func tail(lastIndex: Int) -> (counted: Bool, meters: Double, vehicle: Bool) {
        let anchor = points[anchorIndex]
        let last = points[lastIndex]
        let meters = distanceMeters(anchor.lat, anchor.lon, last.lat, last.lon)
        if meters < WalkTrackConstants.tailMinMeters || last.t <= anchor.t { return (false, 0, false) }
        let speed = max(meters / (last.t - anchor.t), last.short)
        if speed > WalkTrackConstants.vehicleSpeedMps { return (false, meters, true) }
        return (true, meters, false)
    }

    /// 每一段间隔的归类和归类时用的速度。下标 i 是「以 i 结尾的那一段」；下标 0 不用
    private func analyze() -> (state: [SegmentState], speed: [Double]) {
        let n = points.count
        var state = Array(repeating: SegmentState.gap, count: n)
        var speed = Array(repeating: 0.0, count: n)
        guard n > 1 else { return (state, speed) }
        var moving = false
        for i in 1..<n {
            if points[i].gap {
                state[i] = .gap
                moving = false
                continue
            }
            if points[i].vehicle {
                state[i] = .vehicle
                moving = false
                continue
            }
            let v = speedAt(i)
            speed[i] = v
            if moving {
                if v < WalkTrackConstants.stationarySpeedMps { moving = false }
            } else if v >= WalkTrackConstants.enterMovingSpeedMps {
                moving = true
            }
            state[i] = moving ? .moving : .stationary
        }
        // 不足 10 秒的「移动」是噪声，并进静止；前后两段静止因此接上，算同一次停留
        var i = 1
        while i < n {
            guard state[i] == .moving else {
                i += 1
                continue
            }
            var j = i
            while j < n && state[j] == .moving { j += 1 }
            if points[j - 1].t - points[i - 1].t < WalkTrackConstants.minMovingSeconds {
                for k in i..<j { state[k] = .stationary }
            }
            i = j
        }
        // 30 秒窗口有记忆：速度要等窗口里的步行都走完才降下来，停下后的二十多秒会被算成移动。
        // 从判定停下的那一刻往前找，离停留点 5 米以内的移动段并进停留
        for s in 1..<n {
            guard state[s] == .stationary, state[s - 1] != .stationary else { continue }
            var exceeded = false
            var k = s - 1
            while k >= 1 && state[k] == .moving {
                let far = distanceMeters(points[k].lat, points[k].lon, points[s].lat, points[s].lon)
                    > WalkTrackConstants.backdateRadiusM
                if far && exceeded { break }
                state[k] = .stationary
                exceeded = far
                k -= 1
            }
        }
        return (state, speed)
    }

    /// 收尾并输出最终值。endTime 早于最后一个样本时只算到 endTime（裁掉结尾的静止时用）
    func finish(endTime: Date? = nil) -> WalkTrackSummary {
        lock.lock()
        defer { lock.unlock() }
        guard let first = points.first, let origin else { return .empty }

        var distance = distanceM
        var excluded = excludedDistanceM
        var sawRide = sawVehicle
        var end = points[points.count - 1].t
        if let requested = endTime?.timeIntervalSince(origin), requested.isFinite {
            end = max(requested, first.t)
        }
        let lastIndex = lastIndexAtOrBefore(points, end)
        let tailSegment = tail(lastIndex: lastIndex)
        if tailSegment.counted { distance += tailSegment.meters }
        if tailSegment.vehicle {
            excluded += tailSegment.meters
            sawRide = true
        }

        let start = first.t
        let duration = max(end - start, 0)
        let minuteCount = max(1, Int((duration / 60).rounded(.up)))
        var minuteDistance = Array(repeating: 0.0, count: minuteCount)
        var minuteVehicle = Array(repeating: false, count: minuteCount)
        var bins: [Int: Double] = [:]
        let (state, speed) = analyze()
        var lowQuality: TimeInterval = 0
        var stopSeconds: TimeInterval = 0
        var stopCount = 0
        var stationaryRun: TimeInterval = 0

        func closeRun() {
            if stationaryRun >= WalkTrackConstants.minStopSeconds {
                stopSeconds += stationaryRun
                stopCount += 1
            }
            stationaryRun = 0
        }

        if lastIndex >= 1 {
            for i in 1...lastIndex {
                let a = points[i - 1]
                let b = points[i]
                let dt = b.t - a.t
                if state[i] == .gap {
                    lowQuality += dt
                    closeRun()
                    continue
                }
                if state[i] == .vehicle {
                    let firstMinute = Int(((a.t - start) / 60).rounded(.down))
                    let lastMinute = Int(((b.t - start) / 60).rounded(.down))
                    if firstMinute <= lastMinute {
                        for k in firstMinute...lastMinute where k >= 0 && k < minuteCount { minuteVehicle[k] = true }
                    }
                    closeRun()
                    continue
                }
                if state[i] == .moving { spreadDistance(&minuteDistance, a, b, start) }
                if state[i] == .stationary {
                    stationaryRun += dt
                    continue
                }
                closeRun()
                let bin = Int((speed[i] / WalkTrackConstants.histogramBinMps).rounded(.down))
                bins[bin, default: 0] += dt
            }
        }
        closeRun()

        let binCount = bins.isEmpty ? 0 : (bins.keys.max() ?? 0) + 1
        var speedHistogram = Array(repeating: 0, count: binCount)
        for (bin, seconds) in bins { speedHistogram[bin] = Int(seconds.rounded()) }
        var moving: TimeInterval = 0
        var low: TimeInterval = 0
        var moderatePlus: TimeInterval = 0
        for (bin, seconds) in speedHistogram.enumerated() {
            moving += Double(seconds)
            if bin >= WalkTrackConstants.moderateZoneFirstBin {
                moderatePlus += Double(seconds)
            } else if bin >= 1 {
                low += Double(seconds)
            }
        }

        var speedByMinute: [Double] = []
        var vehicleMinutes: [Int] = []
        speedByMinute.reserveCapacity(minuteCount)
        for k in 0..<minuteCount {
            if minuteVehicle[k] {
                speedByMinute.append(0)
                vehicleMinutes.append(k)
                continue
            }
            let covered = min(60, end - (start + Double(k) * 60))
            speedByMinute.append(covered > 0 ? (finite(minuteDistance[k] / covered) * 10).rounded() / 10 : 0)
        }

        return WalkTrackSummary(
            startedAt: origin.addingTimeInterval(start),
            lastSampleAt: origin.addingTimeInterval(points[lastIndex].t),
            lastMovementAt: lastMovementAt.map { origin.addingTimeInterval($0) },
            distanceM: finite(distance),
            excludedDistanceM: finite(excluded),
            movingSeconds: moving,
            lowSeconds: low,
            moderatePlusSeconds: moderatePlus,
            stopSeconds: finite(stopSeconds),
            stopCount: stopCount,
            speedHistogram: speedHistogram,
            speedByMinute: speedByMinute,
            vehicleMinutes: vehicleMinutes,
            lowQualityShare: duration > 0 ? finite(lowQuality / duration) : 0,
            hasVehicle: sawRide,
            hasPoorAccuracy: duration > 0 && lowQuality / duration >= WalkTrackConstants.poorAccuracyShare,
            route: makeRoute(lastIndex: lastIndex)
        )
    }

    /// 一段时间内的位移按时间比例分到它经过的每一分钟
    private func spreadDistance(_ minuteDistance: inout [Double], _ a: SmoothedPoint, _ b: SmoothedPoint, _ startTime: TimeInterval) {
        let dt = b.t - a.t
        if dt <= 0 { return }
        let meters = distanceMeters(a.lat, a.lon, b.lat, b.lon)
        var cursor = a.t
        while cursor < b.t - 1e-9 {
            let k = Int(((cursor - startTime) / 60).rounded(.down))
            let next = min(b.t, startTime + Double(k + 1) * 60)
            if k >= 0 && k < minuteDistance.count { minuteDistance[k] += meters * (next - cursor) / dt }
            cursor = next
        }
    }

    /// 抽稀路线：在没有合格定位或乘车的地方断开，每一段做 Douglas–Peucker，点数仍超上限就把容差翻倍。
    /// 只用下标 lastIndex 以前的点
    private func makeRoute(lastIndex: Int) -> WalkRoute {
        guard let first = points.first else { return WalkRoute(latitude: [], longitude: [], secondOffsets: []) }
        var pieces: [[Int]] = []
        var current: [Int] = []
        for index in 0...lastIndex {
            let p = points[index]
            if p.vehicle || p.gap {
                if !current.isEmpty {
                    pieces.append(current)
                    current = []
                }
                continue
            }
            current.append(index)
        }
        if !current.isEmpty { pieces.append(current) }

        var tolerance = WalkTrackConstants.routeToleranceM
        var kept: [(point: SmoothedPoint, breakBefore: Bool)] = []
        while true {
            kept = []
            for (pieceIndex, piece) in pieces.enumerated() {
                for index in douglasPeucker(piece.map { points[$0] }, tolerance: tolerance) {
                    kept.append((points[piece[index]], pieceIndex > 0 && index == 0))
                }
            }
            if kept.count <= WalkTrackConstants.maxRoutePoints || tolerance > 1e6 { break }
            tolerance *= 2
        }
        // 保留 5 位小数，约 1 米
        func rounded(_ value: Double) -> Double { (value * 100_000).rounded() / 100_000 }
        return WalkRoute(
            latitude: kept.map { rounded($0.point.lat) },
            longitude: kept.map { rounded($0.point.lon) },
            secondOffsets: kept.map { Int($0.point.t - first.t) },
            breaks: kept.enumerated().compactMap { $0.element.breakBefore ? $0.offset : nil }
        )
    }
}

/// 最后一个满足 points[i].t <= target 的下标，没有返回 -1
private func lastIndexAtOrBefore(_ points: [WalkTrackAggregator.SmoothedPoint], _ target: TimeInterval) -> Int {
    var low = 0
    var high = points.count - 1
    var answer = -1
    while low <= high {
        let mid = (low + high) >> 1
        if points[mid].t <= target {
            answer = mid
            low = mid + 1
        } else {
            high = mid - 1
        }
    }
    return answer
}

private func finite(_ value: Double) -> Double {
    value.isFinite ? value : 0
}

/// 返回保留下来的下标（含首尾）。用显式栈，避免长路线递归过深。
/// 首尾重合（绕了一圈回到起点）时基线长度接近 0，改用点到起点的直线距离。
/// 经纬度的差统一按一度约 111 公里换成米，忽略纬度方向上的差别（对容差够用）
private func douglasPeucker(_ points: [WalkTrackAggregator.SmoothedPoint], tolerance: Double) -> [Int] {
    let n = points.count
    if n <= 2 { return Array(0..<n) }
    var keep = Array(repeating: false, count: n)
    keep[0] = true
    keep[n - 1] = true
    let metersPerDegree = earthRadiusM * Double.pi / 180
    let toleranceSquaredM = tolerance * tolerance
    // 约 1 厘米的平方（经纬度单位），比它还短的基线当作一个点
    let degenerateSquared = 1e-10
    var stack: [(Int, Int)] = [(0, n - 1)]
    while let (start, end) = stack.popLast() {
        let ax = points[start].lat
        let ay = points[start].lon
        let dx = points[end].lat - ax
        let dy = points[end].lon - ay
        let lengthSquared = dx * dx + dy * dy
        var farIndex = -1
        var farthestM = toleranceSquaredM
        if start + 1 < end {
            for i in (start + 1)..<end {
                let px = points[i].lat - ax
                let py = points[i].lon - ay
                let offsetSquared = lengthSquared < degenerateSquared
                    ? px * px + py * py
                    : pow(px * dy - py * dx, 2) / lengthSquared
                let metersSquared = offsetSquared * metersPerDegree * metersPerDegree
                if metersSquared > farthestM {
                    farthestM = metersSquared
                    farIndex = i
                }
            }
        }
        if farIndex >= 0 {
            keep[farIndex] = true
            stack.append((start, farIndex))
            stack.append((farIndex, end))
        }
    }
    return (0..<n).filter { keep[$0] }
}
