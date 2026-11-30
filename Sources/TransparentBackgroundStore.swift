import UIKit
import WidgetKit

enum TransparentBackgroundError: LocalizedError {
    case appGroupUnavailable
    case encodeFailed

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "App Group 不可用，无法写入共享容器（免费 Apple ID 通过 AltStore 侧载通常没有 App Group 权限）"
        case .encodeFailed:
            return "切片图片编码失败"
        }
    }
}

/// App Group 常量与透明背景切片的存取
/// 原理:用户在 App 里选一张桌面截图,按组件尺寸裁出对应区块保存到 App Group 容器,
/// 小组件的"透明"样式用它当背景 → 桌面上视觉上完全透出壁纸。
enum TransparentBackgroundStore {
    static let appGroupID = "group.com.mouse.memo.MouseMemo"

    /// iPhone 逻辑分辨率参考,用于按比例从全屏截图裁剪
    static let screenPtSize = CGSize(width: 393, height: 852)

    /// 各小组件规格的逻辑尺寸(pt,按 iPhone Pro 尺寸近似)
    static func widgetPtSize(familyRawValue: String) -> CGSize {
        switch familyRawValue {
        case "systemSmall": return CGSize(width: 158, height: 158)
        case "systemMedium": return CGSize(width: 338, height: 158)
        case "systemLarge": return CGSize(width: 338, height: 354)
        case "systemExtraLargePortrait": return CGSize(width: 361, height: 482)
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

    static func load(family: WidgetFamily) -> UIImage? {
        load(familyRawValue: familyKey(family))
    }

    static func fileURL(familyRawValue: String) -> URL? {
        guard let container = appGroupContainerURL else {
            return nil
        }
        let dir = container.appendingPathComponent("transparent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("bg-\(familyRawValue).png")
    }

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

    static func load(familyRawValue: String) -> UIImage? {
        guard let url = fileURL(familyRawValue: familyRawValue) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func remove(familyRawValue: String) {
        guard let url = fileURL(familyRawValue: familyRawValue) else { return }
        try? FileManager.default.removeItem(at: url)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func savedFamilyKeys() -> [String] {
        guard let container = appGroupContainerURL else {
            return []
        }
        let dir = container.appendingPathComponent("transparent", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files
            .filter { $0.hasPrefix("bg-") && $0.hasSuffix(".png") }
            .map { String($0.dropFirst(3).dropLast(4)) }
    }

    static var isAppGroupAvailable: Bool {
        appGroupContainerURL != nil
    }
}
