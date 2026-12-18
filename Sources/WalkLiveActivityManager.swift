import ActivityKit
import Foundation
import SwiftUI
import UIKit

/// 实时活动强调色的用户配置（v3.5 §5.5）：设置页自由取色（系统 ColorPicker），存 App Group
/// UserDefaults。卡片内容随 30 秒 checkpoint 把色带出去，改完不用重开记录；存不合法就回退遛狗青绿
enum WalkLiveAccent {
    static let defaultHex = "#0D9488"   // 遛狗青绿
    private static let key = "walkLiveAccentHex"

    static var storedHex: String {
        let hex = UserDefaults(suiteName: TransparentBackgroundStore.appGroupID)?.string(forKey: key) ?? ""
        return isValid(hex) ? hex : defaultHex
    }

    static func set(_ hex: String) {
        guard isValid(hex) else { return }
        UserDefaults(suiteName: TransparentBackgroundStore.appGroupID)?.set(hex, forKey: key)
    }

    /// 只收 #RRGGBB（六位十六进制）；透明度不支持（ColorPicker 关掉了 opacity）
    static func isValid(_ hex: String) -> Bool {
        hex.count == 7 && hex.hasPrefix("#") && hex.dropFirst().allSatisfy(\.isHexDigit)
    }

    /// SwiftUI Color → "#RRGGBB"（经 UIColor 取 RGB，扩展色域色彩会被折进 sRGB）
    static func hex(from color: Color) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(
            format: "#%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded()))
    }
}

/// 手机定位遛狗的锁屏实时活动管理（v3.5 §5.5）。开始记录挂上、结束/转补录收掉。
/// 与待办实时活动（MemoLiveActivityManager）是两种 ActivityAttributes，互不影响、可以同屏共存；
/// 遛狗卡片本身同一时间只保留一张。调用方统一 `Task { @MainActor in … }` 进来，
/// 「内容没变就不推」的节流由调用侧（WalkTrackingManager）持有上次推送状态来判断
enum WalkLiveActivityManager {
    /// 内容的 staleDate 前瞻：进程被系统杀掉后没人再推送，超时后系统把卡片标记为 stale，
    /// 卡片 UI 据此显示「位置未更新」
    static let staleInterval: TimeInterval = 90

    static var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    static var activeActivities: [Activity<WalkActivityAttributes>] {
        Activity<WalkActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
    }

    /// 卡片内容的输入。主 App 跟踪器组装，纯数据便于单测
    struct Payload: Equatable {
        let petName: String
        let petEmoji: String
        /// 首个合格定位前为 nil
        let startedAt: Date?
        let distanceM: Double
        let speedMps: Double
        let zone: WalkLiveZone
        let isStale: Bool
        /// 用户自选强调色（#RRGGBB），设置页改了 30 秒内随推送生效
        let accentHex: String
    }

    /// 纯函数：把跟踪器的实时状态映射成卡片内容
    static func makeContentState(_ payload: Payload) -> WalkActivityAttributes.ContentState {
        WalkActivityAttributes.ContentState(
            startedAt: payload.startedAt,
            distanceM: payload.distanceM,
            speedMps: payload.speedMps,
            zone: payload.zone,
            isStale: payload.isStale,
            accentHex: payload.accentHex)
    }

    /// 把 `WalkSpeedZone`（主 App 侧，阈值随宠物档案）转成共享展示档位
    static func liveZone(speedMps: Double, profile: WalkIntensityProfile) -> WalkLiveZone {
        switch WalkSpeedZone(speedMps: speedMps, profile: profile) {
        case .stay: return .stay
        case .sniff: return .sniff
        case .stroll: return .stroll
        case .trot: return .trot
        case .sprint: return .sprint
        }
    }

    /// 启动；已有本类型卡片（进程被杀后遗留）就先收掉再开新的，避免重复堆叠
    @discardableResult
    static func startOrRefresh(payload: Payload) async throws -> Bool {
        guard areActivitiesEnabled else { return false }

        let content = ActivityContent(
            state: makeContentState(payload),
            staleDate: Date().addingTimeInterval(staleInterval))
        let attributes = WalkActivityAttributes(
            petName: payload.petName,
            petEmoji: payload.petEmoji)

        let existing = activeActivities
        if let current = existing.first {
            for extra in existing where extra.id != current.id {
                await end(extra)
            }
            await current.update(content)
            return true
        }
        _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
        return true
    }

    /// 推送内容并顺带续 staleDate（checkpoint 每 30 秒一次，足够续上 90 秒前瞻）
    static func push(_ state: WalkActivityAttributes.ContentState) async {
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(staleInterval))
        for activity in activeActivities {
            await activity.update(content)
        }
    }

    static func endAll() async {
        for activity in activeActivities {
            await end(activity)
        }
    }

    /// App 启动时收掉上次进程遗留的卡片。启动时跟踪器必然空闲（有会话也走崩溃恢复→补录），
    /// 这时不收的话，上一段被杀掉的遛狗卡片会一直挂在锁屏上
    static func endOrphans() {
        guard areActivitiesEnabled else { return }
        for activity in Activity<WalkActivityAttributes>.activities {
            Task { await end(activity) }
        }
    }

    private static func end(_ activity: Activity<WalkActivityAttributes>) async {
        let finalContent = ActivityContent(state: activity.content.state, staleDate: .now)
        await activity.end(finalContent, dismissalPolicy: .immediate)
    }
}
