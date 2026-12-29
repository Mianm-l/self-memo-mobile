import SwiftUI
import XCTest
@testable import MouseMemo

/// 遛狗锁屏实时活动的卡片内容映射（v3.5 §5.5）：文案与记录页口径一致、分区档位与 WalkSpeedZone 对齐、
/// locating/stale 状态映射正确。只测纯函数，不碰 ActivityKit 的启动/推送
final class WalkLiveActivityTests: XCTestCase {
    private let profile = WalkIntensityProfile.standard

    // MARK: 文案

    /// 距离文案必须和记录页用的 WalkActivityAnalyzer.distanceText 完全一致
    func testDistanceTextMatchesAnalyzer() {
        let samples: [Double] = [0, 42.4, 850, 999.4, 1000, 1234.5, 9876]
        for meters in samples {
            XCTAssertEqual(
                WalkActivityAttributes.distanceText(meters),
                WalkActivityAnalyzer.distanceText(meters),
                "\(meters) 米的文案两边不一致")
        }
    }

    func testDistanceCompactText() {
        XCTAssertEqual(WalkActivityAttributes.distanceCompactText(0), "0m")
        XCTAssertEqual(WalkActivityAttributes.distanceCompactText(852.6), "853m")
        XCTAssertEqual(WalkActivityAttributes.distanceCompactText(1234.5), "1.2km")
    }

    /// 速度：m/s 一位小数，与记录页 livePanel 的 String(format: "%.1f") 一致
    func testSpeedText() {
        XCTAssertEqual(WalkActivityAttributes.speedText(0), "0.0")
        XCTAssertEqual(WalkActivityAttributes.speedText(2.34), "2.3")
    }

    // MARK: 分区映射

    /// liveZone 必须和 WalkSpeedZone 五档一一对应。样例取每档中间值，不压阈值边界
    /// （standard 档:0.3 / 0.75 / 1.5 / 3.5 m/s）
    func testLiveZoneMatchesSpeedZone() {
        let cases: [(speedMps: Double, expected: WalkLiveZone)] = [
            (0.1, .stay),
            (0.5, .sniff),
            (1.0, .stroll),
            (2.5, .trot),
            (5.0, .sprint),
        ]
        for (speedMps, expected) in cases {
            XCTAssertEqual(
                WalkLiveActivityManager.liveZone(speedMps: speedMps, profile: profile),
                expected,
                "\(speedMps) m/s 应为 \(expected.rawValue)")
        }
    }

    /// 宠物化档位（阈值随档案缩放）也要映射一致。超小型犬 factor 0.75，阈值整体下移
    func testLiveZoneWithScaledProfile() {
        let scaled = WalkIntensityProfile(species: .dog, sizeClass: .toy, lifeStage: .adult, ageYears: nil, isBrachycephalic: false)
        XCTAssertEqual(scaled.factor, 0.75, accuracy: 0.0001)
        // 停留线固定 0.3 不随档案缩放，其余取每档中点，不压边界
        let cases: [(speedMps: Double, expected: WalkLiveZone)] = [
            (0.15, .stay),
            ((WalkTrackConstants.stationarySpeedMps + scaled.sniffUpperMps) / 2, .sniff),
            ((scaled.sniffUpperMps + scaled.moderateThresholdMps) / 2, .stroll),
            ((scaled.moderateThresholdMps + scaled.sprintThresholdMps) / 2, .trot),
            (scaled.sprintThresholdMps + 1.0, .sprint),
        ]
        for (speedMps, expected) in cases {
            XCTAssertEqual(
                WalkLiveActivityManager.liveZone(speedMps: speedMps, profile: scaled),
                expected,
                "\(speedMps) m/s 在超小型犬档应为 \(expected.rawValue)")
        }
    }

    // MARK: 状态映射

    func testContentStateLocating() {
        let state = WalkLiveActivityManager.makeContentState(WalkLiveActivityManager.Payload(
            petName: "旺财",
            petEmoji: "🐶",
            startedAt: nil,
            distanceM: 0,
            speedMps: 0,
            zone: .stay,
            isStale: false,
            accentHex: "#0D9488"))
        XCTAssertTrue(state.isLocating)
        XCTAssertNil(state.startedAt)
        XCTAssertFalse(state.isStale)
        XCTAssertEqual(state.accentHex, "#0D9488")
    }

    func testContentStateTrackingAndStale() {
        let startedAt = Date(timeIntervalSince1970: 1_766_000_000)
        let state = WalkLiveActivityManager.makeContentState(WalkLiveActivityManager.Payload(
            petName: "旺财",
            petEmoji: "🐶",
            startedAt: startedAt,
            distanceM: 1234.5,
            speedMps: 2.34,
            zone: .trot,
            isStale: true,
            accentHex: "#2563EB"))
        XCTAssertFalse(state.isLocating)
        XCTAssertEqual(state.startedAt, startedAt)
        XCTAssertEqual(state.distanceM, 1234.5)
        XCTAssertEqual(state.speedMps, 2.34, accuracy: 0.0001)
        XCTAssertEqual(state.zone, .trot)
        XCTAssertTrue(state.isStale)
    }

    // MARK: 自由取色配置

    func testAccentHexValidation() {
        XCTAssertTrue(WalkLiveAccent.isValid("#0D9488"))
        XCTAssertTrue(WalkLiveAccent.isValid("#ff0000"))
        XCTAssertFalse(WalkLiveAccent.isValid("0D9488"))       // 缺 #
        XCTAssertFalse(WalkLiveAccent.isValid("#0D94"))        // 位数不足
        XCTAssertFalse(WalkLiveAccent.isValid("#0D94880"))     // 超长
        XCTAssertFalse(WalkLiveAccent.isValid("#0D94G8"))      // 非十六进制
    }

    /// 存取走 App Group defaults；不合法的值写不进去，读取时兜底回默认青绿
    func testAccentHexStoreAndFallback() {
        let original = WalkLiveAccent.storedHex
        defer { WalkLiveAccent.set(original) }

        WalkLiveAccent.set("#2563EB")
        XCTAssertEqual(WalkLiveAccent.storedHex, "#2563EB")

        // 直接写一个非法值进来（绕过 set 的校验），读取要兜底
        UserDefaults(suiteName: TransparentBackgroundStore.appGroupID)?.set("#bad", forKey: "walkLiveAccentHex")
        XCTAssertEqual(WalkLiveAccent.storedHex, WalkLiveAccent.defaultHex)
    }

    func testHexFromColor() {
        XCTAssertEqual(WalkLiveAccent.hex(from: Color(red: 1, green: 0, blue: 0)), "#FF0000")
        XCTAssertEqual(WalkLiveAccent.hex(from: Color(red: 0, green: 0.5, blue: 1)), "#0080FF")
    }
}
