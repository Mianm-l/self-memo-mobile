import Foundation

// MARK: - 设备与连接状态

/// 项圈电源状态：由设备上报的 POWER_OFF 状态包决定，用于区分「主动关机」与「失联异常」
enum CollarPowerState: String, Codable, CaseIterable {
    case on
    case off
    case unknown

    var label: String {
        switch self {
        case .on: return "已开机"
        case .off: return "已关机"
        case .unknown: return "未知"
        }
    }
}

/// 连接健康度：结合 lastSeen 与电量推导，避免把「用户主动关机」误报成「设备失联」
enum CollarConnectionState: Equatable {
    case unknown
    case online
    case delayed
    case offline
    case poweredOff
    case lowBattery

    var label: String {
        switch self {
        case .unknown: return "尚未连接"
        case .online: return "在线"
        case .delayed: return "数据延迟"
        case .offline: return "失联"
        case .poweredOff: return "已关机"
        case .lowBattery: return "电量过低"
        }
    }

    var colorHex: String {
        switch self {
        case .unknown: return "#94A3B8"
        case .online: return "#10B981"
        case .delayed: return "#F59E0B"
        case .offline: return "#EF4444"
        case .poweredOff: return "#94A3B8"
        case .lowBattery: return "#EF4444"
        }
    }

    var symbol: String {
        switch self {
        case .unknown: return "questionmark.circle"
        case .online: return "checkmark.circle.fill"
        case .delayed: return "clock.badge.exclamationmark"
        case .offline: return "wifi.exclamationmark"
        case .poweredOff: return "power.circle"
        case .lowBattery: return "battery.25"
        }
    }
}

/// 一只项圈。主键为出厂写入的 deviceID —— iOS 侧拿不到 MAC，BLE 只给 UUID，不能拿 MAC 当主键
struct CollarDevice: Codable, Identifiable, Equatable {
    var id: String
    var petID: UUID?
    var displayName: String
    var firmwareVersion: String
    var batteryMilliVolt: Int
    var lastSeen: Date?
    var powerState: CollarPowerState
    var lastScratchSeconds: Int

    init(
        id: String,
        petID: UUID? = nil,
        displayName: String = "",
        firmwareVersion: String = "-",
        batteryMilliVolt: Int = 0,
        lastSeen: Date? = nil,
        powerState: CollarPowerState = .unknown,
        lastScratchSeconds: Int = 0
    ) {
        self.id = id
        self.petID = petID
        self.displayName = displayName
        self.firmwareVersion = firmwareVersion
        self.batteryMilliVolt = batteryMilliVolt
        self.lastSeen = lastSeen
        self.powerState = powerState
        self.lastScratchSeconds = lastScratchSeconds
    }

    /// 3.4V 视作空、4.2V 视作满。深睡期间采样，避免 Wi-Fi 发射压降导致虚低
    var batteryFraction: Double {
        guard batteryMilliVolt > 0 else { return 0 }
        let lower = 3400.0
        let upper = 4200.0
        let clamped = min(max(Double(batteryMilliVolt), lower), upper)
        return (clamped - lower) / (upper - lower)
    }

    var batteryText: String {
        guard batteryMilliVolt > 0 else { return "--" }
        return String(format: "%.2fV", Double(batteryMilliVolt) / 1000.0)
    }

    /// 上报间隔 2 小时：3 小时内算在线，8 小时内算延迟，超过即失联
    func connectionState(now: Date = Date()) -> CollarConnectionState {
        if powerState == .off { return .poweredOff }
        guard let lastSeen else { return .unknown }
        if batteryMilliVolt > 0 && batteryMilliVolt < 3450 { return .lowBattery }
        let age = now.timeIntervalSince(lastSeen)
        if age < 3 * 3600 { return .online }
        if age < 8 * 3600 { return .delayed }
        return .offline
    }
}

// MARK: - 行为分段与聚合

enum BehaviorKind: String, Codable, CaseIterable, Identifiable {
    case deepSleep
    case rest
    case active
    case scratch

    var id: String { rawValue }

    var label: String {
        switch self {
        case .deepSleep: return "深睡"
        case .rest: return "静息"
        case .active: return "活动"
        case .scratch: return "抓挠"
        }
    }

    var colorHex: String {
        switch self {
        case .deepSleep: return "#4C1D95"
        case .rest: return "#818CF8"
        case .active: return "#10B981"
        case .scratch: return "#F59E0B"
        }
    }
}

/// 24 小时行为时间轴上的一段
struct BehaviorSegment: Codable, Equatable, Identifiable {
    var kind: BehaviorKind
    var start: Date
    var end: Date

    var id: String { "\(kind.rawValue)-\(Int(start.timeIntervalSince1970))" }

    var minutes: Double { max(0, end.timeIntervalSince(start) / 60) }
}

/// 按天聚合，用于 14 天基线对比
struct DailyBehaviorPoint: Codable, Equatable, Identifiable {
    var day: Date
    var scratchSeconds: Int
    var shakeCount: Int
    var activityMinutes: Int
    var nightWakeCount: Int

    var id: Date { day }
}

// MARK: - 基线

/// 基线用中位数 + MAD（稳健统计），不用均值 + 标准差。
/// 日累计抓挠是重尾偏态分布，均值会被个别异常日拉偏，σ 在样本少时会趋近 0 导致阈值爆炸。
struct HealthBaseline: Codable, Equatable {
    var scratchMedian: Double
    var scratchSigma: Double
    var shakeMedian: Double
    var shakeSigma: Double
    var sampleDays: Int
    var updatedAt: Date

    /// 告警上限：median + 2.5 × 稳健 σ
    var scratchUpperBound: Double { scratchMedian + 2.5 * scratchSigma }
    var shakeUpperBound: Double { shakeMedian + 2.5 * shakeSigma }

    /// 迟滞回退线：回落到这个值以下才允许再次告警，避免在阈值附近反复推送
    var scratchResetBound: Double { scratchMedian + 1.0 * scratchSigma }
}

// MARK: - 健康摘要（服务端 /api/v1/pets/{petId}/health-summary 的响应体）

struct HealthSummary: Codable, Equatable {
    var petID: UUID
    var generatedAt: Date
    var segments: [BehaviorSegment]
    var daily: [DailyBehaviorPoint]
    var baseline: HealthBaseline?
    var batteryMilliVolt: Int?
    var scratchSecondsToday: Int
    var shakeCountToday: Int
    var nightWakeCountLastNight: Int

    static func empty(petID: UUID) -> HealthSummary {
        HealthSummary(
            petID: petID,
            generatedAt: Date(),
            segments: [],
            daily: [],
            baseline: nil,
            batteryMilliVolt: nil,
            scratchSecondsToday: 0,
            shakeCountToday: 0,
            nightWakeCountLastNight: 0
        )
    }

    var hasData: Bool { !segments.isEmpty || !daily.isEmpty }
}

// MARK: - 告警

enum HealthAlertKind: String, Codable, CaseIterable {
    case scratchSurge
    case shakeSurge
    case nightWake
    case deviceOffline
    case lowBattery

    var title: String {
        switch self {
        case .scratchSurge: return "抓挠明显增多"
        case .shakeSurge: return "甩头次数激增"
        case .nightWake: return "夜间睡眠被打断"
        case .deviceOffline: return "项圈失联"
        case .lowBattery: return "项圈电量过低"
        }
    }

    var symbol: String {
        switch self {
        case .scratchSurge: return "hand.raised.fill"
        case .shakeSurge: return "ear.fill"
        case .nightWake: return "moon.zzz.fill"
        case .deviceOffline: return "wifi.exclamationmark"
        case .lowBattery: return "battery.25"
        }
    }

    /// 同一只宠物同类型告警的冷却时间，防止刷屏
    var cooldown: TimeInterval {
        switch self {
        case .deviceOffline: return 12 * 3600
        case .lowBattery: return 24 * 3600
        default: return 24 * 3600
        }
    }
}

struct HealthAlert: Codable, Equatable, Identifiable {
    var id: UUID
    var petID: UUID
    var kind: HealthAlertKind
    var message: String
    var createdAt: Date
    var isRead: Bool

    init(
        id: UUID = UUID(),
        petID: UUID,
        kind: HealthAlertKind,
        message: String,
        createdAt: Date = Date(),
        isRead: Bool = false
    ) {
        self.id = id
        self.petID = petID
        self.kind = kind
        self.message = message
        self.createdAt = createdAt
        self.isRead = isRead
    }
}

// MARK: - BLE 配网下发载荷

/// 通过 GATT 特征值下发给项圈的 JSON。项圈侧按字段名解析后写入 NVS
struct CollarProvisioningRequest: Codable {
    var deviceID: String
    var petID: String
    var ssid: String
    var password: String
    var serverURL: String
    var token: String
    var uploadIntervalMinutes: Int

    init(
        deviceID: String,
        petID: UUID,
        ssid: String,
        password: String,
        serverURL: String,
        token: String,
        uploadIntervalMinutes: Int = 120
    ) {
        self.deviceID = deviceID
        self.petID = petID.uuidString
        self.ssid = ssid
        self.password = password
        self.serverURL = serverURL
        self.token = token
        self.uploadIntervalMinutes = uploadIntervalMinutes
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
