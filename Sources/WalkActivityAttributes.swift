import ActivityKit
import SwiftUI

/// 手机定位遛狗的锁屏实时活动属性（v3.5 §5.5）。静态属性在活动存续期不变（开始时锁定的宠物），
/// 会变的统计全走 ContentState。主 App 与 MemoWidget 扩展共用本文件，
/// 分区阈值判断仍留在主 App 的 `WalkSpeedZone`，这里只承载展示用的档位、名字与颜色
struct WalkActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 计时起点 = 首个合格定位；还没拿到时为 nil（等待时间不计入，与记录页口径一致）。
        /// 卡片上的时长用系统原生 `Text(timerInterval:)` 自走，不需要为走秒推送更新
        let startedAt: Date?
        let distanceM: Double
        let speedMps: Double
        let zone: WalkLiveZone
        /// 还没拿到第一个合格定位
        var isLocating: Bool { startedAt == nil }
        /// 跟踪器检测到定位连续未更新（可能信号弱或缓存定位），琥珀色提示
        let isStale: Bool
        /// 用户自选强调色（#RRGGBB，设置页自由取色），着色状态点/爪印/玻璃底
        let accentHex: String
    }

    /// 开始记录时锁定的宠物，存续期不变
    let petName: String
    let petEmoji: String
}

/// 锁屏卡片上的强度分区：与 `WalkSpeedZone` 五档一一对应（§0.6 D 宠物化分区），
/// 颜色/名字和主 App 记录页保持一致；强调色用户可自由配置（WalkLiveAccent），默认遛狗青绿
enum WalkLiveZone: String, Codable, Hashable {
    case stay
    case sniff
    case stroll
    case trot
    case sprint

    var label: String {
        switch self {
        case .stay: return "停留"
        case .sniff: return "嗅闻"
        case .stroll: return "散步"
        case .trot: return "小跑"
        case .sprint: return "冲刺"
        }
    }

    var color: Color {
        switch self {
        case .stay: return Color(uiColor: .systemGray3)
        case .sniff: return Color(red: 0x14 / 255, green: 0xB8 / 255, blue: 0xA6 / 255)   // 青色 #14B8A6
        case .stroll: return AppTheme.success
        case .trot: return AppTheme.warning
        case .sprint: return AppTheme.danger
        }
    }
}

// MARK: - 文案与格式化（双端共用，口径与记录页一致）

extension WalkActivityAttributes {
    /// 距离：与 `WalkActivityAnalyzer.distanceText` 同口径——1 公里以上保留一位小数，不足的按米
    static func distanceText(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000)
        }
        return "\(Int(meters.rounded())) 米"
    }

    /// 灵动岛紧凑区用的短距离：宽度有限，米数不带「米」字
    static func distanceCompactText(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1fkm", meters / 1000)
        }
        return "\(Int(meters.rounded()))m"
    }

    /// 速度：与记录页 livePanel 一致，m/s 保留一位小数
    static func speedText(_ mps: Double) -> String {
        String(format: "%.1f", mps)
    }
}
