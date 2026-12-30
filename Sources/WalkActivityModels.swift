import Foundation
import ImageIO
import UniformTypeIdentifiers
import UIKit

// MARK: - 记录方式与标记

/// 一次遛狗记录是怎么来的
enum WalkSource: String, Codable {
    case appleWatch   // 从健康 App 导入的手表训练
    case tracked      // 手机定位记录
    case manual       // 手动补录

    /// 不认识的值按补录处理：以后新增了来源，旧版 App 读到也不至于把整份文件解不开
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = WalkSource(rawValue: raw) ?? .manual
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// 会话上的标记
enum WalkSessionFlag: String, Codable {
    case suspectedVehicle   // 有乘车路段，这段不加距离、速度记 0，时间留在时长里
    case poorAccuracy       // 定位信号差的时段占比高，距离可能偏小
    case autoStopped        // 无位移或超时自动结束，或导入时裁掉了结尾的静止
    case recovered          // 上次没有正常结束，恢复出来的
    case estimatedDistance  // 手动补录未填距离，按时长估算
    case manuallyEdited     // 手表或手机记的记录被手动改过开始时间、备注或距离
    case mergedDuplicate    // 导入时合并了同时段的手机或补录记录
    case noRoute            // 手表导入没同步到路线（多半没定位上），距离用表记的值

    /// 界面和导出里用的名字
    var label: String {
        switch self {
        case .suspectedVehicle: return "含乘车路段"
        case .poorAccuracy: return "信号差"
        case .autoStopped: return "自动结束"
        case .recovered: return "恢复的记录"
        case .estimatedDistance: return "距离为估算"
        case .manuallyEdited: return "已手动修改"
        case .mergedDuplicate: return "已合并重复记录"
        case .noRoute: return "无路线"
        }
    }
}

extension WalkSource {
    /// 界面和导出里用的名字
    var label: String {
        switch self {
        case .appleWatch: return "手表"
        case .tracked: return "手机"
        case .manual: return "补录"
        }
    }
}

/// 遛狗途中的如厕事件类型
enum WalkEventKind: String, Codable {
    case pee
    case poop

    var label: String {
        switch self {
        case .pee: return "尿"
        case .poop: return "便"
        }
    }

    var emoji: String {
        switch self {
        case .pee: return "💧"
        case .poop: return "💩"
        }
    }
}

/// 遛狗途中的排便性状
enum WalkPoopConsistency: String, Codable, CaseIterable, Identifiable {
    case hard    // 硬（成形偏干）
    case soft    // 软
    case watery  // 稀

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hard: return "硬"
        case .soft: return "软"
        case .watery: return "稀"
        }
    }
}

/// 遛狗途中的一次标记（如厕）：时间 + 可选坐标 + 可选排便性状 + 可选关联照片
struct WalkEvent: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var kind: WalkEventKind
    var timestamp: Date
    var latitude: Double?
    var longitude: Double?
    /// 仅对 `.poop` 有意义；旧记录/旧备份缺失或未标性状时为 nil
    var consistency: WalkPoopConsistency?
    /// 关联的遛狗照片编号；手动或进行中纯按钮标记时为 nil
    var photoID: UUID?

    init(
        id: UUID = UUID(),
        kind: WalkEventKind,
        timestamp: Date,
        latitude: Double? = nil,
        longitude: Double? = nil,
        consistency: WalkPoopConsistency? = nil,
        photoID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.consistency = kind == .poop ? consistency : nil
        self.photoID = photoID
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, timestamp, latitude, longitude, consistency, photoID
    }

    /// 有损解码：缺字段或类型不对按默认值处理，未知类型退回「尿」，未知性状当未标
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        kind = (try? container.decode(WalkEventKind.self, forKey: .kind)) ?? .pee
        timestamp = (try? container.decodeIfPresent(Date.self, forKey: .timestamp)) ?? Date(timeIntervalSince1970: 0)
        let lat = (try? container.decodeIfPresent(Double.self, forKey: .latitude)) ?? nil
        let lon = (try? container.decodeIfPresent(Double.self, forKey: .longitude)) ?? nil
        latitude = lat.flatMap { $0.isFinite ? $0 : nil }
        longitude = lon.flatMap { $0.isFinite ? $0 : nil }
        let rawConsistency = (try? container.decodeIfPresent(String.self, forKey: .consistency)) ?? nil
        consistency = kind == .poop ? rawConsistency.flatMap(WalkPoopConsistency.init(rawValue:)) : nil
        photoID = (try? container.decodeIfPresent(UUID.self, forKey: .photoID)) ?? nil
    }
}

/// 从照片 EXIF / TIFF / GPS 读取的拍摄时间与位置
struct WalkPhotoMetadata: Equatable {
    var capturedAt: Date?
    var latitude: Double?
    var longitude: Double?

    static func extract(from data: Data) -> WalkPhotoMetadata {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return WalkPhotoMetadata()
        }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]

        let capturedAt: Date? = {
            if let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String {
                let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
                if let date = parseExifDate(text, offset: offset) { return date }
            }
            if let text = exif?[kCGImagePropertyExifDateTimeDigitized] as? String {
                let offset = exif?[kCGImagePropertyExifOffsetTimeDigitized] as? String
                if let date = parseExifDate(text, offset: offset) { return date }
            }
            if let text = tiff?[kCGImagePropertyTIFFDateTime] as? String {
                return parseExifDate(text, offset: nil)
            }
            return nil
        }()

        let latitude: Double? = {
            guard let value = gps?[kCGImagePropertyGPSLatitude] as? Double, value.isFinite else { return nil }
            let ref = (gps?[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased()
            return ref == "S" ? -abs(value) : abs(value)
        }()

        let longitude: Double? = {
            guard let value = gps?[kCGImagePropertyGPSLongitude] as? Double, value.isFinite else { return nil }
            let ref = (gps?[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased()
            return ref == "W" ? -abs(value) : abs(value)
        }()

        return WalkPhotoMetadata(capturedAt: capturedAt, latitude: latitude, longitude: longitude)
    }

    /// 压缩为 JPEG 的同时保留 EXIF 拍摄时间、GPS 与方向信息
    static func reencodeJPEGWithMetadata(from data: Data, compressionQuality: CGFloat = 0.8) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return UIImage(data: data)?.jpegData(compressionQuality: compressionQuality)
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return UIImage(data: data)?.jpegData(compressionQuality: compressionQuality)
        }

        var outputProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: compressionQuality
        ]
        if let sourceProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            for key in [
                kCGImagePropertyOrientation,
                kCGImagePropertyExifDictionary,
                kCGImagePropertyTIFFDictionary,
                kCGImagePropertyGPSDictionary
            ] {
                if let value = sourceProps[key] {
                    outputProps[key] = value
                }
            }
        }

        CGImageDestinationAddImage(destination, cgImage, outputProps as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return UIImage(data: data)?.jpegData(compressionQuality: compressionQuality)
        }
        return mutableData as Data
    }

    private static func parseExifDate(_ text: String, offset: String?) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let offset = offset?.trimmingCharacters(in: .whitespacesAndNewlines),
           !offset.isEmpty,
           let seconds = parseTimeZoneOffset(offset),
           let tz = TimeZone(secondsFromGMT: seconds) {
            formatter.timeZone = tz
        } else {
            formatter.timeZone = .current
        }
        return formatter.date(from: trimmed)
    }

    private static func parseTimeZoneOffset(_ offset: String) -> Int? {
        if offset == "Z" || offset == "z" { return 0 }
        let sign: Int
        let body: Substring
        if offset.hasPrefix("+") {
            sign = 1
            body = offset.dropFirst()
        } else if offset.hasPrefix("-") {
            sign = -1
            body = offset.dropFirst()
        } else {
            return nil
        }
        let parts = body.split(separator: ":")
        guard parts.count == 2,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]) else {
            return nil
        }
        return sign * (hours * 3600 + minutes * 60)
    }
}

/// 备份 JSON 里内联的一张遛狗照片；平时照片按编号另存文件
struct WalkPhotoRecord: Codable, Equatable {
    var photoID: UUID
    var data: Data
}

/// 一次遛狗的聚合记录。只存汇总值，路线另存文件
struct WalkSession: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var petID: UUID
    var startedAt: Date
    /// 会话所属的自然日，创建时就记下，和进食记录同口径；不事后按 startedAt 推算
    var dayKey: String
    /// 进行中为 nil
    var endedAt: Date?
    var distanceM: Double
    var movingSeconds: TimeInterval
    var stopSeconds: TimeInterval
    var stopCount: Int
    /// 速度直方图：0.25 m/s 一格，下标是速度 ÷ 0.25 m/s，值是落在这格的秒数。只有移动时段计入
    var speedHistogram: [Int]
    /// 逐分钟的平均移动速度（m/s），停留和乘车路段的分钟为 0；保留一位小数
    var speedByMinute: [Double]
    /// speedByMinute 里属于乘车路段的下标
    var vehicleMinutes: [Int]
    var excludedDistanceM: Double
    var source: WalkSource
    /// 来自 Apple Watch 时记下健康里的训练编号，用来去重
    var healthWorkoutUUID: UUID?
    /// 手表记录训练期间的平均心率（次/分）；没有心率数据或非手表记录为 nil
    var averageHeartRate: Double?
    /// 手表记录训练期间的最高心率（次/分）；没有心率数据或非手表记录为 nil
    var maxHeartRate: Double?
    /// 分段配速：手表训练按距离切段（见 `WalkImportRules.paceSplits`），没读到距离样本或旧记录为空
    var paceSplits: [WalkPaceSplit]
    /// 分段配速的算法版本；旧版本（0）的记录刷新时按当前算法重算，见 `WalkImportRules.paceSplitsVersion`
    var paceSplitsVersion: Int
    var flags: [WalkSessionFlag]
    /// 「同时遛了另一只狗」复制出来的一组记录共用同一个 id，独立记录为 nil
    var groupID: UUID?
    var note: String
    /// 手动修正过的距离；为 nil 时用 distanceM。显示和分析都用它
    var manualDistanceM: Double?
    /// 导入时合并掉的那条记录的来源和距离
    var mergedSource: WalkSource?
    var mergedDistanceM: Double?
    var createdAt: Date
    /// 如厕等事件标记（旧记录/旧备份缺省为空）
    var events: [WalkEvent]
    /// 照片编号；照片文件另存，不塞进 JSON（旧记录/旧备份缺省为空）
    var photoIDs: [UUID]

    init(
        id: UUID = UUID(),
        petID: UUID,
        startedAt: Date,
        dayKey: String,
        endedAt: Date? = nil,
        distanceM: Double = 0,
        movingSeconds: TimeInterval = 0,
        stopSeconds: TimeInterval = 0,
        stopCount: Int = 0,
        speedHistogram: [Int] = [],
        speedByMinute: [Double] = [],
        vehicleMinutes: [Int] = [],
        excludedDistanceM: Double = 0,
        source: WalkSource,
        healthWorkoutUUID: UUID? = nil,
        averageHeartRate: Double? = nil,
        maxHeartRate: Double? = nil,
        paceSplits: [WalkPaceSplit] = [],
        paceSplitsVersion: Int = 0,
        flags: [WalkSessionFlag] = [],
        groupID: UUID? = nil,
        note: String = "",
        manualDistanceM: Double? = nil,
        mergedSource: WalkSource? = nil,
        mergedDistanceM: Double? = nil,
        createdAt: Date = Date(),
        events: [WalkEvent] = [],
        photoIDs: [UUID] = []
    ) {
        self.id = id
        self.petID = petID
        self.startedAt = startedAt
        self.dayKey = dayKey
        self.endedAt = endedAt
        self.distanceM = distanceM
        self.movingSeconds = movingSeconds
        self.stopSeconds = stopSeconds
        self.stopCount = stopCount
        self.speedHistogram = speedHistogram
        self.speedByMinute = speedByMinute
        self.vehicleMinutes = vehicleMinutes
        self.excludedDistanceM = excludedDistanceM
        self.source = source
        self.healthWorkoutUUID = healthWorkoutUUID
        self.averageHeartRate = averageHeartRate
        self.maxHeartRate = maxHeartRate
        self.paceSplits = paceSplits
        self.paceSplitsVersion = paceSplitsVersion
        self.flags = flags
        self.groupID = groupID
        self.note = note
        self.manualDistanceM = manualDistanceM
        self.mergedSource = mergedSource
        self.mergedDistanceM = mergedDistanceM
        self.createdAt = createdAt
        self.events = events
        self.photoIDs = photoIDs
    }

    /// 显式写出来：合成的那份只能在 init(from:) 里引用，辅助函数的参数类型里要用就得自己声明
    private enum CodingKeys: String, CodingKey {
        case id, petID, startedAt, dayKey, endedAt
        case distanceM, movingSeconds, stopSeconds, stopCount
        case speedHistogram, speedByMinute, vehicleMinutes, excludedDistanceM
        case source, healthWorkoutUUID, flags, groupID, note
        case averageHeartRate, maxHeartRate, paceSplits, paceSplitsVersion
        case manualDistanceM, mergedSource, mergedDistanceM, createdAt
        case events, photoIDs
    }

    /// 有损解码：编号、宠物、开始时间缺了就算坏记录（由外面的数组跳过），其余字段缺了或类型不对都给默认值。
    /// 标记里不认识的值丢掉，来源不认识按补录
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        petID = try container.decode(UUID.self, forKey: .petID)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        dayKey = Self.text(container, .dayKey)
        endedAt = (try? container.decodeIfPresent(Date.self, forKey: .endedAt)) ?? nil
        distanceM = Self.number(container, .distanceM)
        movingSeconds = Self.number(container, .movingSeconds)
        stopSeconds = Self.number(container, .stopSeconds)
        stopCount = Self.wholeNumber(container, .stopCount)
        speedHistogram = Self.numbers(container, .speedHistogram).map(Self.whole)
        speedByMinute = Self.numbers(container, .speedByMinute)
        vehicleMinutes = Self.numbers(container, .vehicleMinutes).map(Self.whole)
        excludedDistanceM = Self.number(container, .excludedDistanceM)
        source = (try? container.decodeIfPresent(WalkSource.self, forKey: .source)) ?? .manual
        healthWorkoutUUID = (try? container.decodeIfPresent(UUID.self, forKey: .healthWorkoutUUID)) ?? nil
        averageHeartRate = Self.optionalNumber(container, .averageHeartRate)
        maxHeartRate = Self.optionalNumber(container, .maxHeartRate)
        // 分段配速：缺字段或某段坏掉只丢那一段，旧备份不受影响
        paceSplits = (((try? container.decodeIfPresent(WalkLossyArray<WalkPaceSplit>.self, forKey: .paceSplits)) ?? nil)?.elements ?? [])
            .filter { $0.distanceM > 0 && $0.durationSeconds > 0 }
        paceSplitsVersion = Self.wholeNumber(container, .paceSplitsVersion)
        flags = Self.strings(container, .flags).compactMap { WalkSessionFlag(rawValue: $0) }
        groupID = (try? container.decodeIfPresent(UUID.self, forKey: .groupID)) ?? nil
        note = Self.text(container, .note)
        manualDistanceM = (try? container.decodeIfPresent(Double.self, forKey: .manualDistanceM)) ?? nil
        mergedSource = (try? container.decodeIfPresent(WalkSource.self, forKey: .mergedSource)) ?? nil
        mergedDistanceM = (try? container.decodeIfPresent(Double.self, forKey: .mergedDistanceM)) ?? nil
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? startedAt
        events = ((try? container.decodeIfPresent(WalkLossyArray<WalkEvent>.self, forKey: .events)) ?? nil)?.elements ?? []
        photoIDs = (try? container.decodeIfPresent([UUID].self, forKey: .photoIDs)) ?? []
    }

    private static func text(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String {
        (try? container.decodeIfPresent(String.self, forKey: key)) ?? ""
    }

    /// 可选数值：缺字段、类型不对或非有限值都当没有
    private static func optionalNumber(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        guard let value = (try? container.decodeIfPresent(Double.self, forKey: key)) ?? nil, value.isFinite else { return nil }
        return value
    }

    private static func number(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double {
        let value = (try? container.decodeIfPresent(Double.self, forKey: key)) ?? 0
        return value.isFinite ? value : 0
    }

    private static func wholeNumber(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int {
        whole(number(container, key))
    }

    /// 超出 Int 范围或不是有限值的记 0；直接 Int(1e300) 会崩
    private static func whole(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(exactly: value.rounded()) ?? 0
    }

    private static func numbers(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [Double] {
        (try? container.decodeIfPresent([Double].self, forKey: key)) ?? []
    }

    private static func strings(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String] {
        (try? container.decodeIfPresent([String].self, forKey: key)) ?? []
    }

    // MARK: 派生值

    /// 手动改过距离时用改过的值；日合计、基线、能量结余和统计页都用它
    var effectiveDistanceM: Double {
        manualDistanceM ?? distanceM
    }

    /// 会话时长：从开始到结束，停留和乘车路段的时间都在里面；进行中按现在算
    func durationSeconds(now: Date = Date()) -> TimeInterval {
        max(0, (endedAt ?? now).timeIntervalSince(startedAt))
    }

    /// 平均配速（秒/公里）：有效距离 ÷ 时长算出来，手表、手机、补录记录通用；距离或时长非正时为 nil。
    /// 手表训练时长取 `workout.duration`（不含自动暂停），和健康 App 的配速口径一致
    var averagePaceSecondsPerKm: Double? {
        let meters = effectiveDistanceM
        let seconds = durationSeconds()
        guard meters.isFinite, seconds.isFinite, meters > 0, seconds > 0 else { return nil }
        return seconds / (meters / 1000)
    }

    /// 低速（0.3–1.5 m/s）的秒数：直方图下标 1 到 5
    var lowSpeedSeconds: TimeInterval {
        speedHistogram.prefix(6).dropFirst().reduce(0) { $0 + Double($1) }
    }

    /// 中高强度时长：速度达到这只宠物中强度阈值（`WalkIntensityProfile.moderateThresholdMps`）的秒数。
    /// 阈值落在直方图某一格内时按格内线性比例折算。无路线的手表导入没有直方图，
    /// 退回分段配速整段判定：段平均速度过阈值整段算，段内变速识别不了（粗口径，但比全灰误导强）
    func moderatePlusSeconds(profile: WalkIntensityProfile) -> TimeInterval {
        guard speedHistogram.isEmpty else {
            return WalkIntensityProfile.secondsAtOrAbove(profile.moderateThresholdMps, histogram: speedHistogram)
        }
        return paceSplits.reduce(0) { sum, split in
            guard let pace = split.paceSecondsPerKm, 1000 / pace >= profile.moderateThresholdMps else { return sum }
            return sum + split.durationSeconds
        }
    }

    /// 按标准成年中型犬口径（≥1.5 m/s）的中高强度秒数；有宠物档案时用 `moderatePlusSeconds(profile:)`
    var moderatePlusSeconds: TimeInterval {
        moderatePlusSeconds(profile: .standard)
    }

    /// 人工补录的记录没有速度分区和路线
    var hasSpeedZones: Bool {
        source != .manual
    }

    /// 有逐分钟速度数据。补录和「无路线」的手表导入都没有，速度分区、停留统计、时间账本都拼不出来，
    /// 统计和详情页按这个判断，别把这样的记录算进按速度算的指标里
    var hasSpeedData: Bool {
        !speedByMinute.isEmpty
    }

    /// 如厕次数：尿
    var peeCount: Int {
        events.filter { $0.kind == .pee }.count
    }

    /// 如厕次数：便
    var poopCount: Int {
        events.filter { $0.kind == .poop }.count
    }

    /// 指定性状的排便次数
    func poopCount(of consistency: WalkPoopConsistency) -> Int {
        events.filter { $0.kind == .poop && $0.consistency == consistency }.count
    }

    /// 未标记性状的排便次数（兼容历史记录）
    var poopUnmarkedCount: Int {
        events.filter { $0.kind == .poop && $0.consistency == nil }.count
    }
}

/// 抽稀后的路线，最多 60 个点，单独存成文件
struct WalkRoute: Codable, Equatable {
    var latitude: [Double]      // 保留 5 位小数，约 1 米
    var longitude: [Double]
    /// 相对会话开始时间的秒数
    var secondOffsets: [Int]
    /// 断点：这些下标的点不和前一个点连线（中间没有合格定位，或是乘车路段）。
    /// 抽稀后长直线路段只留两端，时间差可以很大，所以断点要显式记，不能按时间间隔推
    var breaks: [Int]

    init(latitude: [Double], longitude: [Double], secondOffsets: [Int], breaks: [Int] = []) {
        self.latitude = latitude
        self.longitude = longitude
        self.secondOffsets = secondOffsets
        self.breaks = breaks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        latitude = (try? container.decodeIfPresent([Double].self, forKey: .latitude)) ?? []
        longitude = (try? container.decodeIfPresent([Double].self, forKey: .longitude)) ?? []
        secondOffsets = (try? container.decodeIfPresent([Int].self, forKey: .secondOffsets)) ?? []
        breaks = (try? container.decodeIfPresent([Int].self, forKey: .breaks)) ?? []
    }

    var pointCount: Int {
        min(latitude.count, longitude.count)
    }
}

/// 备份 JSON 里内联的一条路线；平时路线另存小文件，不进共享的数据文件
struct WalkRouteRecord: Codable, Equatable {
    var sessionID: UUID
    var route: WalkRoute
}

/// 一条会话加上它的路线：导入器和跟踪器成批写入、撤销时放回都用它
struct WalkSessionDraft {
    var session: WalkSession
    var route: WalkRoute?
}

/// 分段配速的一段：固定距离（最后一段为余下距离）和这段用时（秒）。
/// 用时按距离样本的时间戳算，含停留，和平均配速同口径；心率是这段时段内的平均心率（次/分）
struct WalkPaceSplit: Codable, Equatable, Hashable {
    var distanceM: Double
    var durationSeconds: TimeInterval
    var averageHeartRate: Double?

    /// 本段配速（秒/公里）；距离或用时非正时为 nil
    var paceSecondsPerKm: Double? {
        guard distanceM.isFinite, durationSeconds.isFinite, distanceM > 0, durationSeconds > 0 else { return nil }
        return durationSeconds / (distanceM / 1000)
    }

    init(distanceM: Double, durationSeconds: TimeInterval, averageHeartRate: Double? = nil) {
        self.distanceM = distanceM
        self.durationSeconds = durationSeconds
        self.averageHeartRate = averageHeartRate
    }

    private enum CodingKeys: String, CodingKey {
        case distanceM, durationSeconds, averageHeartRate
    }

    /// 有损解码：字段缺失或类型不对按 0 / nil 记，无效段在外面过滤
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let distance = (try? container.decodeIfPresent(Double.self, forKey: .distanceM)) ?? 0
        let duration = (try? container.decodeIfPresent(Double.self, forKey: .durationSeconds)) ?? 0
        distanceM = distance.isFinite ? distance : 0
        durationSeconds = duration.isFinite ? duration : 0
        let heartRate = (try? container.decodeIfPresent(Double.self, forKey: .averageHeartRate)) ?? nil
        averageHeartRate = heartRate.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// 手表训练里的一条距离样本：一段时间内记的距离增量，起止时间相对训练开始（秒）。
/// 分段配速按时间顺序累加它算，样本之间的空档算停留
struct WalkDistanceSample: Equatable {
    var startSeconds: TimeInterval
    var endSeconds: TimeInterval
    var distanceM: Double
}

/// 一条心率样本：时间相对训练开始（秒）和心率值（次/分）。分段配速用它算每段平均心率
struct WalkHeartRateSample: Equatable {
    var timeSeconds: TimeInterval
    var bpm: Double
}

/// 手表训练期间的心率汇总（次/分）
struct WalkHeartRateSummary: Equatable {
    var averageBPM: Double
    var maxBPM: Double
}

/// 一批已删除、5 秒内可撤销的遛狗记录（§11.2）。记录和路线留底，忽略掉的健康训练编号也记下，撤销时一并还原
struct WalkDeletedBatch: Identifiable {
    let id = UUID()
    var drafts: [WalkSessionDraft]
    var dismissedWorkoutUUIDs: [UUID]
}

/// 「这天没遛」标记：把一个没有记录的日子确认为 0
struct RestDayMark: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var petID: UUID
    /// 与进食记录同口径，由 PetFeedingStore.dayKey(for:) 生成
    var dayKey: String
    var note: String
}

// MARK: - 有损解码

/// 逐个元素解码的数组：解不出来的那一个跳过，其余照常。
/// 一条坏记录不能拖垮整份文件，否则进食数据会被整份留档后清空
struct WalkLossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    /// 每个元素先包一层不会抛错的壳再解：直接 try? 解单个元素的话，失败后下标不一定前进，
    /// 第二个元素一坏后面的就全丢了
    init(from decoder: Decoder) throws {
        elements = (try? decoder.singleValueContainer().decode([LossyElement<Element>].self))?
            .compactMap(\.value) ?? []
    }

    private struct LossyElement<Value: Decodable>: Decodable {
        var value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }
}
