import Foundation
import UIKit
import WidgetKit

enum TransparentBackgroundError: LocalizedError {
    case appGroupUnavailable
    case encodeFailed
    case cropFailed

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "App Group 不可用，无法写入共享容器（免费 Apple ID 通过 AltStore 侧载通常没有 App Group 权限）"
        case .encodeFailed:
            return "切片图片编码失败"
        case .cropFailed:
            return "切片裁剪区域无效，请重新选择截图或调整校准"
        }
    }
}

/// 支持透明定位的小组件尺寸规格
enum TransparentWidgetFamily: String, CaseIterable, Codable, Identifiable, Sendable {
    case small = "systemSmall"
    case medium = "systemMedium"
    case large = "systemLarge"
    case extraLargePortrait = "systemExtraLargePortrait"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        case .extraLargePortrait: return "特大竖版"
        }
    }

    var fullTitle: String {
        switch self {
        case .small: return "小组件"
        case .medium: return "中组件"
        case .large: return "大组件"
        case .extraLargePortrait: return "特大竖版"
        }
    }

    var gridSpec: String {
        switch self {
        case .small: return "2×2"
        case .medium: return "4×2"
        case .large: return "4×4"
        case .extraLargePortrait: return "4×6"
        }
    }

    var slots: [TransparentWidgetSlot] {
        TransparentWidgetSlot.slots(forFamilyKey: rawValue)
    }

    var defaultSlot: TransparentWidgetSlot {
        slots.first ?? .topLeft
    }
}

/// 桌面小组件网格定位（按尺寸映射到固定格位）
enum TransparentWidgetSlot: String, Codable, CaseIterable, Identifiable, Sendable {
    case topLeft
    case topRight
    case middleLeft
    case middleRight
    case bottomLeft
    case bottomRight
    case top
    case middle
    case bottom
    case full

    var id: String { rawValue }

    var label: String {
        switch self {
        case .topLeft: return "左上"
        case .topRight: return "右上"
        case .middleLeft: return "左中"
        case .middleRight: return "右中"
        case .bottomLeft: return "左下"
        case .bottomRight: return "右下"
        case .top: return "上"
        case .middle: return "中"
        case .bottom: return "下"
        case .full: return "整页"
        }
    }

    static func slots(forFamilyKey familyKey: String) -> [TransparentWidgetSlot] {
        switch familyKey {
        case "systemSmall":
            return [.topLeft, .topRight, .middleLeft, .middleRight, .bottomLeft, .bottomRight]
        case "systemMedium":
            return [.top, .middle, .bottom]
        case "systemLarge":
            return [.top, .bottom]
        case "systemExtraLargePortrait":
            return [.full]
        default:
            return [.topLeft]
        }
    }

    /// 将任意定位键归一化到目标组件尺寸的有效定位
    func resolved(forFamilyKey familyKey: String) -> TransparentWidgetSlot {
        switch familyKey {
        case "systemSmall":
            switch self {
            case .topLeft, .topRight, .middleLeft, .middleRight, .bottomLeft, .bottomRight:
                return self
            case .top, .full:
                return .topLeft
            case .middle:
                return .middleLeft
            case .bottom:
                return .bottomLeft
            }
        case "systemMedium":
            switch self {
            case .top, .middle, .bottom:
                return self
            case .topLeft, .topRight, .full:
                return .top
            case .middleLeft, .middleRight:
                return .middle
            case .bottomLeft, .bottomRight:
                return .bottom
            }
        case "systemLarge":
            switch self {
            case .top, .bottom:
                return self
            case .topLeft, .topRight, .full:
                return .top
            case .middle, .middleLeft, .middleRight, .bottomLeft, .bottomRight:
                return .bottom
            }
        case "systemExtraLargePortrait":
            return .full
        default:
            return self
        }
    }
}

/// iOS 桌面图标显示模式（iOS 18+ 支持“大图标无文字”模式，组件尺寸与行距会略微变化）
enum HomeScreenIconMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    case large

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "标准图标（带文字）"
        case .large: return "大图标（无文字）"
        }
    }

    var shortLabel: String {
        switch self {
        case .standard: return "标准·带文字"
        case .large: return "大图标·无文字"
        }
    }
}

/// 屏幕网格尺寸解析结果（像素坐标，原点为左上角）
struct HomeScreenGridLayout: Equatable, Sendable {
    let pixelWidth: CGFloat
    let pixelHeight: CGFloat
    let scale: CGFloat
    let isExactPreset: Bool
    let usesLiveWidgetSize: Bool
    let small: CGSize
    let medium: CGSize
    let large: CGSize
    let extraLargePortrait: CGSize
    let left: CGFloat
    let right: CGFloat
    let top: CGFloat
    let middle: CGFloat
    let bottom: CGFloat

    var cornerRadiusPx: CGFloat {
        22.0 * scale
    }

    func cropRectPx(
        familyKey: String,
        slot: TransparentWidgetSlot,
        nudgePt: CGSize = .zero
    ) -> CGRect {
        let resolved = slot.resolved(forFamilyKey: familyKey)
        let dx = round(nudgePt.width * scale)
        let dy = round(nudgePt.height * scale)

        let size: CGSize
        let origin: CGPoint

        switch familyKey {
        case "systemSmall":
            size = small
            switch resolved {
            case .topLeft: origin = CGPoint(x: left, y: top)
            case .topRight: origin = CGPoint(x: right, y: top)
            case .middleLeft: origin = CGPoint(x: left, y: middle)
            case .middleRight: origin = CGPoint(x: right, y: middle)
            case .bottomLeft: origin = CGPoint(x: left, y: bottom)
            case .bottomRight: origin = CGPoint(x: right, y: bottom)
            default: origin = CGPoint(x: left, y: top)
            }
        case "systemMedium":
            size = medium
            switch resolved {
            case .top: origin = CGPoint(x: left, y: top)
            case .middle: origin = CGPoint(x: left, y: middle)
            case .bottom: origin = CGPoint(x: left, y: bottom)
            default: origin = CGPoint(x: left, y: top)
            }
        case "systemLarge":
            size = large
            switch resolved {
            case .bottom:
                // 大号占两行：下位置覆盖第 2~3 行，起点在第 2 行顶部（middle）
                origin = CGPoint(x: left, y: middle)
            default:
                origin = CGPoint(x: left, y: top)
            }
        case "systemExtraLargePortrait":
            size = extraLargePortrait
            let centeredX = round((pixelWidth - extraLargePortrait.width) / 2.0)
            origin = CGPoint(x: centeredX, y: top)
        default:
            size = small
            origin = CGPoint(x: left, y: top)
        }

        let clampedW = min(max(1, round(size.width)), max(1, pixelWidth))
        let clampedH = min(max(1, round(size.height)), max(1, pixelHeight))
        let clampedX = min(max(0, round(origin.x + dx)), max(0, pixelWidth - clampedW))
        let clampedY = min(max(0, round(origin.y + dy)), max(0, pixelHeight - clampedH))
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }
}

/// 预设机型分辨率表与自动比例回退引擎
enum HomeScreenLayoutMetrics {
    struct Preset {
        let width: Int
        let height: Int
        let scale: CGFloat
        let small: CGSize
        let medium: CGSize
        let large: CGSize
        let left: CGFloat
        let right: CGFloat
        let top: CGFloat
        let middle: CGFloat
        let bottom: CGFloat
    }

    private static let standardPresets: [Preset] = [
        // iPhone 16 Pro Max / 17 Pro Max (440 × 956 @3x)
        Preset(width: 1320, height: 2868, scale: 3, small: CGSize(width: 510, height: 510), medium: CGSize(width: 1092, height: 510), large: CGSize(width: 1092, height: 1146), left: 114, right: 696, top: 276, middle: 912, bottom: 1548),
        // iPhone 14 Pro Max / 15 Plus / 15 Pro Max / 16 Plus (430 × 932 @3x)
        Preset(width: 1290, height: 2796, scale: 3, small: CGSize(width: 510, height: 510), medium: CGSize(width: 1092, height: 510), large: CGSize(width: 1092, height: 1146), left: 99, right: 681, top: 252, middle: 888, bottom: 1524),
        // iPhone 16 Pro / 17 / 17 Pro (402 × 874 @3x)
        Preset(width: 1206, height: 2622, scale: 3, small: CGSize(width: 486, height: 486), medium: CGSize(width: 1032, height: 486), large: CGSize(width: 1032, height: 1098), left: 87, right: 633, top: 261, middle: 873, bottom: 1485),
        // iPhone 14 Pro / 15 / 15 Pro / 16 (393 × 852 @3x)
        Preset(width: 1179, height: 2556, scale: 3, small: CGSize(width: 474, height: 474), medium: CGSize(width: 1017, height: 474), large: CGSize(width: 1017, height: 1062), left: 81, right: 624, top: 240, middle: 828, bottom: 1416),
        // iPhone 12 Pro Max / 13 Pro Max / 14 Plus (428 × 926 @3x)
        Preset(width: 1284, height: 2778, scale: 3, small: CGSize(width: 510, height: 510), medium: CGSize(width: 1092, height: 510), large: CGSize(width: 1092, height: 1146), left: 96, right: 678, top: 246, middle: 882, bottom: 1518),
        // iPhone 12 / 12 Pro / 13 / 13 Pro / 14 / 16e (390 × 844 @3x)
        Preset(width: 1170, height: 2532, scale: 3, small: CGSize(width: 474, height: 474), medium: CGSize(width: 1014, height: 474), large: CGSize(width: 1014, height: 1062), left: 78, right: 618, top: 231, middle: 819, bottom: 1407),
        // iPhone XS Max / 11 Pro Max (414 × 896 @3x)
        Preset(width: 1242, height: 2688, scale: 3, small: CGSize(width: 507, height: 507), medium: CGSize(width: 1080, height: 507), large: CGSize(width: 1080, height: 1137), left: 81, right: 654, top: 228, middle: 858, bottom: 1488),
        // iPhone X / XS / 11 Pro (375 × 812 @3x)
        Preset(width: 1125, height: 2436, scale: 3, small: CGSize(width: 465, height: 465), medium: CGSize(width: 987, height: 465), large: CGSize(width: 987, height: 1035), left: 69, right: 591, top: 213, middle: 783, bottom: 1353),
        // iPhone 12 mini / 13 mini (360 × 780 @3x)
        Preset(width: 1080, height: 2340, scale: 3, small: CGSize(width: 447, height: 447), medium: CGSize(width: 948, height: 447), large: CGSize(width: 948, height: 994), left: 66, right: 567, top: 204, middle: 751, bottom: 1298),
        // iPhone XR / 11 (414 × 896 @2x)
        Preset(width: 828, height: 1792, scale: 2, small: CGSize(width: 338, height: 338), medium: CGSize(width: 720, height: 338), large: CGSize(width: 720, height: 758), left: 54, right: 436, top: 160, middle: 580, bottom: 1000),
        // iPhone SE 2 / SE 3 / 8 (375 × 667 @2x)
        Preset(width: 750, height: 1334, scale: 2, small: CGSize(width: 296, height: 296), medium: CGSize(width: 642, height: 296), large: CGSize(width: 642, height: 648), left: 54, right: 400, top: 60, middle: 412, bottom: 764),
    ]

    private static let largeIconPresets: [Preset] = [
        // iPhone 16 Pro Max / 17 Pro Max (440 × 956 @3x)
        Preset(width: 1320, height: 2868, scale: 3, small: CGSize(width: 530, height: 530), medium: CGSize(width: 1138, height: 530), large: CGSize(width: 1138, height: 1136), left: 91, right: 699, top: 276, middle: 882, bottom: 1488),
        // iPhone 14 Pro Max / 15 Plus / 15 Pro Max / 16 Plus (430 × 932 @3x)
        Preset(width: 1290, height: 2796, scale: 3, small: CGSize(width: 530, height: 530), medium: CGSize(width: 1139, height: 530), large: CGSize(width: 1139, height: 1136), left: 75, right: 684, top: 252, middle: 858, bottom: 1464),
        // iPhone 16 Pro / 17 / 17 Pro (402 × 874 @3x)
        Preset(width: 1206, height: 2622, scale: 3, small: CGSize(width: 495, height: 495), medium: CGSize(width: 1053, height: 495), large: CGSize(width: 1053, height: 1050), left: 77, right: 634, top: 255, middle: 810, bottom: 1365),
        // iPhone 14 Pro / 15 / 15 Pro / 16 (393 × 852 @3x)
        Preset(width: 1179, height: 2556, scale: 3, small: CGSize(width: 495, height: 495), medium: CGSize(width: 1047, height: 495), large: CGSize(width: 1047, height: 1047), left: 66, right: 618, top: 243, middle: 795, bottom: 1347),
        // iPhone 12 Pro Max / 13 Pro Max / 14 Plus (428 × 926 @3x)
        Preset(width: 1284, height: 2778, scale: 3, small: CGSize(width: 530, height: 530), medium: CGSize(width: 1138, height: 530), large: CGSize(width: 1138, height: 1136), left: 73, right: 681, top: 246, middle: 852, bottom: 1458),
        // iPhone 12 / 12 Pro / 13 / 13 Pro / 14 / 16e (390 × 844 @3x)
        Preset(width: 1170, height: 2532, scale: 3, small: CGSize(width: 495, height: 495), medium: CGSize(width: 1044, height: 495), large: CGSize(width: 1044, height: 1047), left: 63, right: 612, top: 231, middle: 783, bottom: 1335),
    ]

    static func resolveLayout(
        pixelSize: CGSize,
        iconMode: HomeScreenIconMode,
        recordedDisplaySizes: [String: CGSize] = [:],
        currentDevicePixelSize: CGSize? = nil,
        currentDeviceScale: CGFloat? = nil
    ) -> HomeScreenGridLayout {
        let pxW = max(1, round(pixelSize.width))
        let pxH = max(1, round(pixelSize.height))
        let presets = iconMode == .large ? largeIconPresets : standardPresets

        let matched = presets.first {
            abs($0.width - Int(pxW)) <= 2 && abs($0.height - Int(pxH)) <= 2
        }

        let base: Preset
        let isExactPreset: Bool
        if let matched {
            base = matched
            isExactPreset = true
        } else {
            let fallbackPresets = standardPresets
            let ref = (pxH / pxW < 1.9)
                ? fallbackPresets.last!
                : (iconMode == .large ? largeIconPresets[3] : standardPresets[3])
            let rx = pxW / CGFloat(ref.width)
            let ry = pxH / CGFloat(ref.height)
            let derivedScale = (pxW <= 850) ? CGFloat(2) : CGFloat(3)
            let smallSide = round(ref.small.width * rx)
            let medW = round(ref.medium.width * rx)
            let largeH = round(ref.large.height * ry)
            let left = round((pxW - medW) / 2.0)
            let right = round(pxW - left - smallSide)
            let top = round(ref.top * ry)
            let step = max(smallSide + 20, largeH - smallSide)
            base = Preset(
                width: Int(pxW),
                height: Int(pxH),
                scale: derivedScale,
                small: CGSize(width: smallSide, height: smallSide),
                medium: CGSize(width: medW, height: smallSide),
                large: CGSize(width: medW, height: largeH),
                left: left,
                right: right,
                top: top,
                middle: top + step,
                bottom: top + step * 2
            )
            isExactPreset = false
        }

        let matchesCurrentDevice: Bool = {
            guard let devSize = currentDevicePixelSize else { return false }
            return abs(devSize.width - pxW) <= 2 && abs(devSize.height - pxH) <= 2
        }()

        let effectiveScale = (matchesCurrentDevice ? currentDeviceScale : nil) ?? base.scale
        var small = base.small
        var medium = base.medium
        var large = base.large
        var left = base.left
        var right = base.right
        var top = base.top
        var middle = base.middle
        var bottom = base.bottom
        var usesLiveWidgetSize = false

        if matchesCurrentDevice {
            if let liveSmall = recordedDisplaySizes["systemSmall"], liveSmall.width > 10, liveSmall.height > 10 {
                small = CGSize(width: round(liveSmall.width * effectiveScale), height: round(liveSmall.height * effectiveScale))
                usesLiveWidgetSize = true
            }
            if let liveMedium = recordedDisplaySizes["systemMedium"], liveMedium.width > 10, liveMedium.height > 10 {
                medium = CGSize(width: round(liveMedium.width * effectiveScale), height: round(liveMedium.height * effectiveScale))
                usesLiveWidgetSize = true
            }
            if let liveLarge = recordedDisplaySizes["systemLarge"], liveLarge.width > 10, liveLarge.height > 10 {
                large = CGSize(width: round(liveLarge.width * effectiveScale), height: round(liveLarge.height * effectiveScale))
                usesLiveWidgetSize = true
            }
            if usesLiveWidgetSize {
                left = round((pxW - medium.width) / 2.0)
                right = round(pxW - left - small.width)
                let step = large.height - small.height
                if step > 20 {
                    middle = top + step
                    bottom = top + step * 2
                }
            }
        }

        let defaultStep = max(base.middle - base.top, large.height - small.height)
        var extraLargePortrait = CGSize(width: medium.width, height: large.height + defaultStep)
        if matchesCurrentDevice,
           let liveExtra = recordedDisplaySizes["systemExtraLargePortrait"],
           liveExtra.width > 10, liveExtra.height > 10 {
            extraLargePortrait = CGSize(
                width: round(liveExtra.width * effectiveScale),
                height: round(liveExtra.height * effectiveScale)
            )
            usesLiveWidgetSize = true
        }

        return HomeScreenGridLayout(
            pixelWidth: pxW,
            pixelHeight: pxH,
            scale: effectiveScale,
            isExactPreset: isExactPreset,
            usesLiveWidgetSize: usesLiveWidgetSize,
            small: small,
            medium: medium,
            large: large,
            extraLargePortrait: extraLargePortrait,
            left: left,
            right: right,
            top: top,
            middle: middle,
            bottom: bottom
        )
    }

    static func suggestedIconMode(
        pixelSize: CGSize,
        recordedDisplaySizes: [String: CGSize],
        currentDevicePixelSize: CGSize,
        currentDeviceScale: CGFloat,
        fallback: HomeScreenIconMode
    ) -> HomeScreenIconMode {
        guard abs(currentDevicePixelSize.width - round(pixelSize.width)) <= 2,
              abs(currentDevicePixelSize.height - round(pixelSize.height)) <= 2,
              let liveSmall = recordedDisplaySizes["systemSmall"],
              liveSmall.width > 10 else {
            return fallback
        }
        let std = resolveLayout(pixelSize: pixelSize, iconMode: .standard)
        let lrg = resolveLayout(pixelSize: pixelSize, iconMode: .large)
        let livePx = liveSmall.width * currentDeviceScale
        return abs(livePx - lrg.small.width) < abs(livePx - std.small.width) ? .large : .standard
    }
}

/// 持久化透明背景配置与实时组件尺寸缓存
struct TransparentBackgroundConfig: Codable, Sendable {
    struct RecordedSize: Codable, Equatable, Sendable {
        var width: Double
        var height: Double

        var cgSize: CGSize { CGSize(width: width, height: height) }
    }

    var defaultSlots: [String: String] = [:]
    var iconModeRaw: String = HomeScreenIconMode.standard.rawValue
    var nudgePtX: Double = 0
    var nudgePtY: Double = 0
    var recordedDisplaySizes: [String: RecordedSize] = [:]

    var iconMode: HomeScreenIconMode {
        get { HomeScreenIconMode(rawValue: iconModeRaw) ?? .standard }
        set { iconModeRaw = newValue.rawValue }
    }

    var nudgePt: CGSize {
        get { CGSize(width: nudgePtX, height: nudgePtY) }
        set {
            nudgePtX = newValue.width
            nudgePtY = newValue.height
        }
    }

    var cgRecordedSizes: [String: CGSize] {
        recordedDisplaySizes.mapValues { $0.cgSize }
    }
}

/// App Group 常量与透明背景切片的存取
/// 原理: 用户在 App 里导入一张桌面空白页截图，选择组件尺寸与桌面固定定位（如左上/右中/上/中/下），
/// 自动按设备像素网格裁出对应区块并保存到 App Group 容器，小组件的"透明"样式直接加载对应定位切片。
enum TransparentBackgroundStore {
    /// App Group 标识:正式版与测试版各用各的,值由 project.yml 写进 Info.plist
    static let appGroupID: String = {
        if let id = Bundle.main.object(forInfoDictionaryKey: "MouseMemoAppGroupID") as? String, !id.isEmpty {
            return id
        }
        return "group.com.mouse.memo.MouseMemo"
    }()
    /// 打开本 App 的 URL scheme,同样区分正式版与测试版
    static let urlScheme: String = {
        if let scheme = Bundle.main.object(forInfoDictionaryKey: "MouseMemoURLScheme") as? String, !scheme.isEmpty {
            return scheme
        }
        return "mousememo"
    }()
    private static let configLock = NSLock()

    /// iPhone 逻辑分辨率参考
    static let screenPtSize = CGSize(width: 393, height: 852)

    /// 各小组件规格的逻辑尺寸(pt,按 iPhone Pro 尺寸近似)
    static func widgetPtSize(familyRawValue: String) -> CGSize {
        switch familyRawValue {
        case "systemSmall": return CGSize(width: 158, height: 158)
        case "systemMedium": return CGSize(width: 339, height: 158)
        case "systemLarge": return CGSize(width: 339, height: 354)
        case "systemExtraLargePortrait": return CGSize(width: 339, height: 550)
        case "systemExtraLarge": return CGSize(width: 667, height: 667)
        default: return CGSize(width: 158, height: 158)
        }
    }

    /// AltStore / SideStore 等工具重签名时可能改写 Group ID 并写入 Info.plist["ALTAppGroups"]
    static var candidateAppGroupIDs: [String] {
        var ids = [appGroupID]
        if let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            for id in altGroups where !id.isEmpty && !ids.contains(id) {
                ids.append(id)
            }
        }
        return ids
    }

    static var appGroupContainerURL: URL? {
        for id in candidateAppGroupIDs {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }

    static var isAppGroupAvailable: Bool {
        appGroupContainerURL != nil
    }

    /// WidgetFamily.rawValue 是 Int,统一映射为字符串键(iOS 27 新家族走 default 分支)
    static func familyKey(_ family: WidgetFamily) -> String {
        switch family {
        case .systemSmall: return "systemSmall"
        case .systemMedium: return "systemMedium"
        case .systemLarge: return "systemLarge"
        case .systemExtraLarge: return "systemExtraLarge"
        case .accessoryCircular: return "accessoryCircular"
        case .accessoryRectangular: return "accessoryRectangular"
        case .accessoryInline: return "accessoryInline"
        case .accessoryCorner: return "accessoryCorner"
        default: return "systemExtraLargePortrait"
        }
    }

    // MARK: - Paths

    private static var transparentDirURL: URL? {
        guard let container = appGroupContainerURL else { return nil }
        let dir = container.appendingPathComponent("transparent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var configFileURL: URL? {
        transparentDirURL?.appendingPathComponent("config.json")
    }

    /// 旧版单尺寸切片路径（用于平滑兼容升级前已保存的切片）
    static func fileURL(familyRawValue: String) -> URL? {
        transparentDirURL?.appendingPathComponent("bg-\(familyRawValue).png")
    }

    static func slotFileURL(familyRawValue: String, slot: TransparentWidgetSlot) -> URL? {
        transparentDirURL?.appendingPathComponent("bg-\(familyRawValue)-\(slot.rawValue).png")
    }

    private static var sourceWallpaperURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = base.appendingPathComponent("MouseMemoTransparent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("source-wallpaper.png")
    }

    // MARK: - Config & Live Size Recording

    static func loadConfig() -> TransparentBackgroundConfig {
        configLock.lock()
        defer { configLock.unlock() }
        return loadConfigUnlocked()
    }

    static func saveConfig(_ config: TransparentBackgroundConfig) {
        configLock.lock()
        defer { configLock.unlock() }
        saveConfigUnlocked(config)
    }

    private static func loadConfigUnlocked() -> TransparentBackgroundConfig {
        guard let url = configFileURL,
              let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(TransparentBackgroundConfig.self, from: data) else {
            return TransparentBackgroundConfig()
        }
        return config
    }

    private static func saveConfigUnlocked(_ config: TransparentBackgroundConfig) {
        guard let url = configFileURL,
              let data = try? JSONEncoder().encode(config) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    /// 由 WidgetKit TimelineProvider 调用，回传真机上该规格小组件的真实逻辑尺寸（pt）
    static func recordDisplaySize(_ size: CGSize, family: WidgetFamily) {
        guard size.width > 10, size.height > 10 else { return }
        let key = familyKey(family)
        let roundedW = (Double(size.width) * 10).rounded() / 10
        let roundedH = (Double(size.height) * 10).rounded() / 10

        configLock.lock()
        defer { configLock.unlock() }
        var config = loadConfigUnlocked()
        if let existing = config.recordedDisplaySizes[key],
           abs(existing.width - roundedW) < 0.5,
           abs(existing.height - roundedH) < 0.5 {
            return
        }
        config.recordedDisplaySizes[key] = TransparentBackgroundConfig.RecordedSize(width: roundedW, height: roundedH)
        saveConfigUnlocked(config)
    }

    static func defaultSlot(forFamilyKey familyKey: String) -> TransparentWidgetSlot {
        let config = loadConfig()
        if let raw = config.defaultSlots[familyKey],
           let slot = TransparentWidgetSlot(rawValue: raw) {
            return slot.resolved(forFamilyKey: familyKey)
        }
        return TransparentWidgetSlot.slots(forFamilyKey: familyKey).first ?? .topLeft
    }

    @MainActor
    static func setDefaultSlot(_ slot: TransparentWidgetSlot, forFamilyKey familyKey: String) {
        let resolved = slot.resolved(forFamilyKey: familyKey)
        configLock.lock()
        var config = loadConfigUnlocked()
        config.defaultSlots[familyKey] = resolved.rawValue
        saveConfigUnlocked(config)
        configLock.unlock()
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: - Save & Load Slices

    @MainActor
    static func save(_ image: UIImage, familyRawValue: String) throws {
        guard let url = fileURL(familyRawValue: familyRawValue) else {
            throw TransparentBackgroundError.appGroupUnavailable
        }
        guard let data = image.pngData() else {
            throw TransparentBackgroundError.encodeFailed
        }
        try data.write(to: url, options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }

    @MainActor
    static func save(
        _ image: UIImage,
        familyRawValue: String,
        slot: TransparentWidgetSlot,
        setAsDefault: Bool = true,
        iconMode: HomeScreenIconMode? = nil,
        nudgePt: CGSize? = nil
    ) throws {
        let resolved = slot.resolved(forFamilyKey: familyRawValue)
        let defaults = setAsDefault ? [familyRawValue: resolved] : [:]
        try saveBatch(
            [(familyRawValue: familyRawValue, slot: resolved, image: image)],
            defaultSlots: defaults,
            iconMode: iconMode,
            nudgePt: nudgePt
        )
    }

    @MainActor
    static func saveBatch(
        _ items: [(familyRawValue: String, slot: TransparentWidgetSlot, image: UIImage)],
        defaultSlots: [String: TransparentWidgetSlot],
        iconMode: HomeScreenIconMode? = nil,
        nudgePt: CGSize? = nil
    ) throws {
        try writeBatchFiles(items, defaultSlots: defaultSlots, iconMode: iconMode, nudgePt: nudgePt)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// 线程安全的批量切片落盘方法（可在后台线程执行 PNG 编码与原子写入）
    static func writeBatchFiles(
        _ items: [(familyRawValue: String, slot: TransparentWidgetSlot, image: UIImage)],
        defaultSlots: [String: TransparentWidgetSlot],
        iconMode: HomeScreenIconMode? = nil,
        nudgePt: CGSize? = nil
    ) throws {
        guard isAppGroupAvailable else {
            throw TransparentBackgroundError.appGroupUnavailable
        }
        for item in items {
            let resolved = item.slot.resolved(forFamilyKey: item.familyRawValue)
            guard let url = slotFileURL(familyRawValue: item.familyRawValue, slot: resolved) else {
                throw TransparentBackgroundError.appGroupUnavailable
            }
            guard let data = item.image.pngData() else {
                throw TransparentBackgroundError.encodeFailed
            }
            try data.write(to: url, options: .atomic)
        }

        configLock.lock()
        var config = loadConfigUnlocked()
        for (familyKey, slot) in defaultSlots {
            config.defaultSlots[familyKey] = slot.resolved(forFamilyKey: familyKey).rawValue
        }
        if let iconMode {
            config.iconMode = iconMode
        }
        if let nudgePt {
            config.nudgePt = nudgePt
        }
        saveConfigUnlocked(config)
        configLock.unlock()
    }

    /// 供小组件按尺寸与定位键（"auto" 或具体 slot.rawValue）读取透明切片
    static func load(family: WidgetFamily, positionKey: String = "auto") -> UIImage? {
        let fKey = familyKey(family)
        if positionKey.isEmpty || positionKey == "auto" {
            let config = loadConfig()
            if let raw = config.defaultSlots[fKey],
               let preferred = TransparentWidgetSlot(rawValue: raw)?.resolved(forFamilyKey: fKey),
               let img = load(familyRawValue: fKey, slot: preferred) {
                return img
            }
            if let legacy = load(familyRawValue: fKey) {
                return legacy
            }
            for slot in TransparentWidgetSlot.slots(forFamilyKey: fKey) {
                if let img = load(familyRawValue: fKey, slot: slot) {
                    return img
                }
            }
            return nil
        }

        if let requested = TransparentWidgetSlot(rawValue: positionKey) {
            let resolved = requested.resolved(forFamilyKey: fKey)
            return load(familyRawValue: fKey, slot: resolved)
        }
        return load(familyRawValue: fKey)
    }

    static func load(familyRawValue: String) -> UIImage? {
        guard let url = fileURL(familyRawValue: familyRawValue) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func load(familyRawValue: String, slot: TransparentWidgetSlot) -> UIImage? {
        let resolved = slot.resolved(forFamilyKey: familyRawValue)
        guard let url = slotFileURL(familyRawValue: familyRawValue, slot: resolved) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    @MainActor
    static func remove(familyRawValue: String, slot: TransparentWidgetSlot? = nil) {
        if let slot {
            let resolved = slot.resolved(forFamilyKey: familyRawValue)
            if let url = slotFileURL(familyRawValue: familyRawValue, slot: resolved) {
                try? FileManager.default.removeItem(at: url)
            }
            configLock.lock()
            var config = loadConfigUnlocked()
            if config.defaultSlots[familyRawValue] == resolved.rawValue {
                let remaining = savedSlots(forFamilyKey: familyRawValue)
                if let next = remaining.first {
                    config.defaultSlots[familyRawValue] = next.rawValue
                } else {
                    config.defaultSlots.removeValue(forKey: familyRawValue)
                }
                saveConfigUnlocked(config)
            }
            configLock.unlock()
        } else {
            for candidate in TransparentWidgetSlot.slots(forFamilyKey: familyRawValue) {
                if let url = slotFileURL(familyRawValue: familyRawValue, slot: candidate) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
            if let legacyURL = fileURL(familyRawValue: familyRawValue) {
                try? FileManager.default.removeItem(at: legacyURL)
            }
            configLock.lock()
            var config = loadConfigUnlocked()
            config.defaultSlots.removeValue(forKey: familyRawValue)
            saveConfigUnlocked(config)
            configLock.unlock()
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    @MainActor
    static func removeAllSlices() {
        guard let dir = transparentDirURL else { return }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for file in files where file.hasPrefix("bg-") && file.hasSuffix(".png") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
        configLock.lock()
        var config = loadConfigUnlocked()
        config.defaultSlots.removeAll()
        saveConfigUnlocked(config)
        configLock.unlock()
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func savedSlots(forFamilyKey familyKey: String) -> [TransparentWidgetSlot] {
        guard let dir = transparentDirURL else { return [] }
        let validSlots = TransparentWidgetSlot.slots(forFamilyKey: familyKey)
        return validSlots.filter { slot in
            let url = dir.appendingPathComponent("bg-\(familyKey)-\(slot.rawValue).png")
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    static func hasLegacySlice(forFamilyKey familyKey: String) -> Bool {
        guard let url = fileURL(familyRawValue: familyKey) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func savedFamilyKeys() -> [String] {
        guard let dir = transparentDirURL else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var keys = Set<String>()
        for file in files where file.hasPrefix("bg-") && file.hasSuffix(".png") {
            let core = String(file.dropFirst(3).dropLast(4))
            if let dashIdx = core.firstIndex(of: "-") {
                keys.insert(String(core[..<dashIdx]))
            } else {
                keys.insert(core)
            }
        }
        return Array(keys)
    }

    // MARK: - Cached Source Screenshot & Cropping

    static func saveSourceWallpaper(_ image: UIImage) {
        guard let url = sourceWallpaperURL,
              let data = image.pngData() else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    static func loadSourceWallpaper() -> UIImage? {
        guard let url = sourceWallpaperURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }

    static func cropImage(_ image: UIImage, rectPx: CGRect) -> UIImage? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let maxW = CGFloat(cg.width)
        let maxH = CGFloat(cg.height)
        let cropW = min(max(1, round(rectPx.width)), maxW)
        let cropH = min(max(1, round(rectPx.height)), maxH)
        let cropX = min(max(0, round(rectPx.origin.x)), maxW - cropW)
        let cropY = min(max(0, round(rectPx.origin.y)), maxH - cropH)
        let rect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
        guard let cropped = cg.cropping(to: rect) else { return nil }
        return UIImage(cgImage: cropped, scale: 1.0, orientation: .up)
    }
}
