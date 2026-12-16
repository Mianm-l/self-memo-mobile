import XCTest
@testable import MouseMemo

/// 聚合器的验收用例（方案 §15「聚合算法」「路线抽稀」），和 tools/walk-harness/run-tests.js 一一对应。
/// 样例全部是合成的，伪随机数和测试台同一串
final class WalkTrackAggregatorTests: XCTestCase {
    private let metersPerDegreeLat = 111_320.0
    private let epoch = Date(timeIntervalSince1970: 0)

    // MARK: 合成路线

    /// 合成一条路线：各段依次拼接。默认每秒一个点，带 ±3 米的抖动、10 米的精度。
    /// 伪随机数是 mulberry32，和测试台同一串
    private final class SyntheticPath {
        var samples: [WalkTrackSample] = []
        private var lat = 31.2
        private var lon = 121.4
        private var t: TimeInterval = 0
        private let random: () -> Double

        init(seed: UInt32) {
            random = Self.makeRandom(seed)
        }

        private static func makeRandom(_ seed: UInt32) -> () -> Double {
            var state = seed
            return {
                state = state &+ 0x6D2B79F5
                var t = state
                t = (t ^ (t >> 15)) &* (t | 1)
                t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
                return Double(t ^ (t >> 14)) / 4_294_967_296
            }
        }

        @discardableResult
        func walk(seconds: Double = 60, speed: Double = 1.3, heading: Double = 0, step: Double = 1, jitter: Double = 3, accuracy: Double = 10) -> SyntheticPath {
            move(seconds: seconds, speed: speed, heading: heading, step: step, jitter: jitter, accuracy: accuracy)
            return self
        }

        @discardableResult
        func stop(seconds: Double = 300, step: Double = 1, jitter: Double = 4) -> SyntheticPath {
            move(seconds: seconds, speed: 0, heading: 0, step: step, jitter: jitter, accuracy: 10)
            return self
        }

        @discardableResult
        func ride(seconds: Double = 60, speed: Double = 15) -> SyntheticPath {
            move(seconds: seconds, speed: speed, heading: 0, step: 1, jitter: 3, accuracy: 10)
            return self
        }

        @discardableResult
        func gap(_ seconds: Double) -> SyntheticPath {
            t += seconds
            return self
        }

        private func move(seconds: Double, speed: Double, heading: Double, step: Double, jitter: Double, accuracy: Double) {
            let metersPerDegree = 111_320.0
            let count = Int((seconds / step).rounded())
            for _ in 0..<count {
                let noiseLat = (random() * 2 - 1) * jitter
                let noiseLon = (random() * 2 - 1) * jitter
                samples.append(WalkTrackSample(
                    time: Date(timeIntervalSince1970: t),
                    latitude: lat + noiseLat / metersPerDegree,
                    longitude: lon + noiseLon / (metersPerDegree * cos(lat * .pi / 180)),
                    accuracy: accuracy
                ))
                let meters = speed * step
                lat += meters * cos(heading * .pi / 180) / metersPerDegree
                lon += meters * sin(heading * .pi / 180) / (metersPerDegree * cos(lat * .pi / 180))
                t += step
            }
        }
    }

    private func run(_ path: SyntheticPath) -> WalkTrackSummary {
        let aggregator = WalkTrackAggregator()
        path.samples.forEach { aggregator.add($0) }
        return aggregator.finish()
    }

    private func near(_ actual: Double, _ expected: Double, _ tolerance: Double) -> Bool {
        abs(actual - expected) <= tolerance
    }

    private func highSeconds(_ summary: WalkTrackSummary) -> Int {
        summary.speedHistogram.dropFirst(12).reduce(0) { $0 + $1 }
    }

    // MARK: 聚合算法

    /// 开阔地带已知距离不少于 1 km 的路线，偏差不超过 10%
    func testStraightKilometer() {
        let summary = run(SyntheticPath(seed: 20261215).walk(seconds: 900, speed: 1.2))
        XCTAssertTrue(near(summary.distanceM, 1080, 108), "\(summary.distanceM)")
        XCTAssertTrue(summary.stopCount == 0 && summary.movingSeconds > 840, "\(summary.stopCount) 次，移动 \(summary.movingSeconds) 秒")
    }

    /// 原地静止 10 分钟（±6 米抖动），新增距离不超过 30 米，全部落在静止区
    func testStationaryTenMinutes() {
        let summary = run(SyntheticPath(seed: 20261215).stop(seconds: 600, jitter: 6))
        XCTAssertLessThanOrEqual(summary.distanceM, 30, "\(summary.distanceM)")
        XCTAssertEqual(summary.movingSeconds, 0, "\(summary.movingSeconds)")
        XCTAssertTrue(summary.stopCount == 1 && near(summary.stopSeconds, 600, 30), "\(summary.stopCount) 次，\(summary.stopSeconds) 秒")
        XCTAssertFalse(summary.hasVehicle)
    }

    /// 30 分钟遛狗含两次各 5 分钟的停留
    func testTwoStops() {
        let path = SyntheticPath(seed: 20261215)
            .walk(seconds: 600).stop()
            .walk(seconds: 600).stop()
            .walk(seconds: 300)
        let summary = run(path)
        XCTAssertTrue(near(summary.distanceM, 1950, 195), "\(summary.distanceM)")
        XCTAssertEqual(summary.stopCount, 2)
        XCTAssertTrue(near(summary.stopSeconds, 600, 60), "\(summary.stopSeconds)")
    }

    /// 10 分钟 1.2 m/s、5 分钟 2.0 m/s、5 分钟静止
    func testSpeedChanges() {
        let summary = run(SyntheticPath(seed: 20261215).walk(seconds: 600, speed: 1.2).walk(seconds: 300, speed: 2.0).stop())
        XCTAssertTrue(near(summary.lowSeconds, 600, 60), "\(summary.lowSeconds)")
        XCTAssertTrue(near(summary.moderatePlusSeconds, 300, 60), "\(summary.moderatePlusSeconds)")
        XCTAssertEqual(highSeconds(summary), 0, "\(summary.speedHistogram)")
        XCTAssertEqual(summary.movingSeconds, summary.lowSeconds + summary.moderatePlusSeconds, accuracy: 0.001)
        let peak = peakSpeedMps(summary.speedHistogram)
        XCTAssertTrue(peak > 1.5 && peak < 3, "\(peak)")
    }

    /// 含 5 km 乘车段：车在中间
    func testVehicleInTheMiddle() {
        let path = SyntheticPath(seed: 20261215)
            .walk(seconds: 300)
            .ride(seconds: 1000.0 / 3, speed: 15)
            .walk(seconds: 300)
        let summary = run(path)
        XCTAssertTrue(near(summary.excludedDistanceM, 5000, 250), "\(summary.excludedDistanceM)")
        XCTAssertTrue(near(summary.distanceM, 780, 78), "\(summary.distanceM)")
        XCTAssertTrue(summary.hasVehicle)
        XCTAssertTrue(summary.vehicleMinutes.count >= 5 && summary.vehicleMinutes.allSatisfy { summary.speedByMinute[$0] == 0 },
            "\(summary.vehicleMinutes.count) 分钟")
        XCTAssertEqual(highSeconds(summary), 0, "\(summary.speedHistogram)")
        XCTAssertGreaterThanOrEqual(summary.route.breaks.count, 1, "\(summary.route.breaks)")
        XCTAssertFalse(slowedLater(speedByMinute: summary.speedByMinute, vehicleMinutes: summary.vehicleMinutes))
    }

    /// 含乘车段：车在末尾，不能被判成后半程变慢
    func testVehicleAtTheEnd() {
        let summary = run(SyntheticPath(seed: 20261215).walk(seconds: 300).ride(seconds: 1000.0 / 3, speed: 15))
        XCTAssertFalse(slowedLater(speedByMinute: summary.speedByMinute, vehicleMinutes: summary.vehicleMinutes))
    }

    /// 一半时段没有合格定位要标信号差，两成不标
    func testPoorAccuracy() {
        let path = SyntheticPath(seed: 20261215)
        for _ in 0..<10 {
            path.walk(seconds: 90)
            path.walk(seconds: 90, accuracy: 100)   // 精度太差，等于没有合格定位
        }
        let summary = run(path)
        XCTAssertTrue(summary.hasPoorAccuracy, "\(summary.lowQualityShare)")
        XCTAssertTrue(near(summary.lowQualityShare, 0.5, 0.05), "\(summary.lowQualityShare)")

        let mild = SyntheticPath(seed: 20261215)
        for _ in 0..<6 {
            mild.walk(seconds: 240)
            mild.walk(seconds: 60, accuracy: 100)
        }
        let mildSummary = run(mild)
        XCTAssertFalse(mildSummary.hasPoorAccuracy, "\(mildSummary.lowQualityShare)")
    }

    /// 300 米的短路线：验证收尾补段
    func testShortRoute() {
        let summary = run(SyntheticPath(seed: 20261215).walk(seconds: 230.8))
        XCTAssertTrue(near(summary.distanceM, 300, 15), "\(summary.distanceM)")
    }

    /// 含零时长间隔的输入：输出里没有 NaN 和无穷
    func testDegenerateInputs() {
        let aggregator = WalkTrackAggregator()
        let samples: [(Double, Double, Double, Double)] = [
            (0, 31.2, 121.4, 10),
            (0, 31.2001, 121.4, 10),
            (5, 31.2001, 121.4, 10),
            (5, 31.2002, 121.4, 10),
            (3, 31.2, 121.4, 10),
            (7, Double.nan, 121.4, 10),
            (8, 31.3, 121.4, -1),
        ]
        for sample in samples {
            aggregator.add(WalkTrackSample(
                time: epoch.addingTimeInterval(sample.0),
                latitude: sample.1, longitude: sample.2, accuracy: sample.3
            ))
        }
        let summary = aggregator.finish(endTime: epoch)
        let numbers = [summary.distanceM, summary.excludedDistanceM, summary.movingSeconds, summary.stopSeconds, summary.lowQualityShare]
            + summary.speedByMinute
        XCTAssertTrue(numbers.allSatisfy(\.isFinite), "\(numbers)")

        let empty = WalkTrackAggregator().finish()
        XCTAssertEqual(empty.distanceM, 0)
        XCTAssertEqual(empty.route.pointCount, 0)
        XCTAssertNil(empty.startedAt)
        XCTAssertNil(WalkTrackAggregator().live().startedAt)
    }

    /// 样本间隔不均匀：静止时 30 秒一个点、移动时 1 秒一个点
    func testSparseSampling() {
        let uniform = run(SyntheticPath(seed: 20261215).walk(seconds: 600).stop().walk(seconds: 600).stop().walk(seconds: 300))
        let sparse = run(SyntheticPath(seed: 20261215).walk(seconds: 600).stop(step: 30).walk(seconds: 600).stop(step: 30).walk(seconds: 300))
        XCTAssertTrue(near(sparse.distanceM, uniform.distanceM, uniform.distanceM * 0.05), "\(sparse.distanceM) / \(uniform.distanceM)")
        XCTAssertTrue(near(sparse.stopSeconds, uniform.stopSeconds, 30), "\(sparse.stopSeconds) / \(uniform.stopSeconds)")
    }

    /// 裁掉结尾的静止：只算到 endTime，后面的样本不进停留和路线
    func testTrimmingTheTail() {
        let path = SyntheticPath(seed: 20261215).walk(seconds: 600).stop(seconds: 1500).walk(seconds: 60)
        let aggregator = WalkTrackAggregator()
        path.samples.forEach { aggregator.add($0) }
        let full = aggregator.finish()
        let trimmed = aggregator.finish(endTime: epoch.addingTimeInterval(600))
        XCTAssertTrue(trimmed.speedByMinute.count == 10 && trimmed.stopSeconds == 0, "\(trimmed.speedByMinute.count) 分钟，停留 \(trimmed.stopSeconds)")
        XCTAssertEqual(trimmed.route.secondOffsets.first, 0)
        XCTAssertLessThanOrEqual(trimmed.route.secondOffsets.max() ?? 0, 600)
        XCTAssertTrue(full.speedByMinute.count == 36 && near(full.stopSeconds, 1500, 60), "\(full.speedByMinute.count) 分钟，停留 \(full.stopSeconds)")
        XCTAssertEqual(full.lastSampleAt, epoch.addingTimeInterval(2159))
        XCTAssertEqual(trimmed.lastSampleAt, epoch.addingTimeInterval(600))
    }

    // MARK: 路线抽稀

    func testRouteThinning() {
        let straight = run(SyntheticPath(seed: 20261215).walk(seconds: 600, jitter: 0))
        XCTAssertEqual(straight.route.pointCount, 2, "\(straight.route.pointCount)")

        // 首尾重合的闭合路线：4 个角都要在，点数不超过 6（起点和终点各算一个）
        let square = run(SyntheticPath(seed: 20261215)
            .walk(seconds: 230.8, heading: 0, jitter: 0)
            .walk(seconds: 230.8, heading: 90, jitter: 0)
            .walk(seconds: 230.8, heading: 180, jitter: 0)
            .walk(seconds: 230.8, heading: 270, jitter: 0))
        let sideDeg = 300 / metersPerDegreeLat
        let sideLon = 300 / (metersPerDegreeLat * cos(31.2 * .pi / 180))
        let corners = [(31.2, 121.4), (31.2 + sideDeg, 121.4), (31.2 + sideDeg, 121.4 + sideLon), (31.2, 121.4 + sideLon)]
        let cornersKept = corners.filter { corner in
            (0..<square.route.pointCount).contains { index in
                distanceMeters(corner.0, corner.1, square.route.latitude[index], square.route.longitude[index]) <= 10
            }
        }.count
        XCTAssertEqual(cornersKept, 4, "\(square.route.latitude)")
        XCTAssertLessThanOrEqual(square.route.pointCount, 6, "\(square.route.pointCount)")

        let wiggly = run(SyntheticPath(seed: 20261215).walk(seconds: 5400, jitter: 6))
        XCTAssertLessThanOrEqual(wiggly.route.pointCount, WalkTrackConstants.maxRoutePoints, "\(wiggly.route.pointCount)")

        let gapped = run(SyntheticPath(seed: 20261215).walk(seconds: 300).gap(180).walk(seconds: 300))
        // 前一段抽成 2 个点，后一段的第一个点是下标 2
        XCTAssertEqual(gapped.route.breaks, [2], "\(gapped.route.breaks)")
        XCTAssertEqual(gapped.route.secondOffsets.first, 0)
    }

    // MARK: 派生指标

    func testDerivedMetrics() {
        XCTAssertTrue(slowedLater(speedByMinute: Array(repeating: 1.4, count: 30) + Array(repeating: 0.8, count: 30), vehicleMinutes: []))
        XCTAssertFalse(slowedLater(speedByMinute: Array(repeating: 1.4, count: 60), vehicleMinutes: []))
        XCTAssertFalse(slowedLater(speedByMinute: [1.4, 0.2], vehicleMinutes: []))

        var histogram = Array(repeating: 0, count: 17)
        histogram[4] = 950
        histogram[16] = 50
        XCTAssertEqual(peakSpeedMps(histogram), 4.125, accuracy: 1e-9)
        XCTAssertTrue(near(distanceMeters(0, 0, 0, 1), 111_195, 200), "\(distanceMeters(0, 0, 0, 1))")
    }
}
