import Foundation
import SwiftUI

// MARK: - 字体大小配置（区间、标准值与刻度都从这里推导，不在界面里写死）

/// 「设置 → 字体大小」的刻度定义：
/// - 以正文基准字号 `standardPt`（系统 body 17pt）为「标准」；
/// - 可调区间 `minimumPt...maximumPt`，滑块连续可调（按 `sliderStep` 吸附）；
/// - 刻度标注由 `tickStep` 从区间推导（含两端），界面不硬编码档位；
/// - 自定义输入允许区间内任意 pt（保留 1 位小数）。
struct FontSizeConfig: Equatable {
    let minimumPt: Double
    let maximumPt: Double
    let standardPt: Double
    let tickStep: Double
    let sliderStep: Double

    static let `default` = FontSizeConfig(
        minimumPt: 12,
        maximumPt: 24,
        standardPt: 17,
        tickStep: 2,
        sliderStep: 0.5
    )

    /// 刻度值：从 minimumPt 按 tickStep 递增，未对齐时补上 maximumPt
    var tickValues: [Double] {
        guard maximumPt > minimumPt, tickStep > 0 else { return [minimumPt] }
        var values: [Double] = []
        var cursor = minimumPt
        while cursor <= maximumPt + 0.0001 {
            values.append(Self.round1(cursor))
            cursor += tickStep
        }
        if let last = values.last, maximumPt - last > 0.01 {
            values.append(Self.round1(maximumPt))
        }
        return values
    }

    var rangeText: String {
        "\(Self.format(minimumPt))pt – \(Self.format(maximumPt))pt"
    }

    /// 刻度标注文案（具体 pt）
    func tickLabel(for pt: Double) -> String {
        "\(Self.format(pt))pt"
    }

    /// 当前值标注文案
    func valueLabel(for pt: Double) -> String {
        let text = "\(Self.format(pt))pt"
        return isStandard(pt) ? "标准 · \(text)" : text
    }

    func isStandard(_ pt: Double) -> Bool {
        abs(pt - standardPt) < 0.001
    }

    func clamp(_ pt: Double) -> Double {
        min(max(pt, minimumPt), maximumPt)
    }

    /// 按步长吸附并夹到区间内
    func snap(_ pt: Double, step: Double? = nil) -> Double {
        let target = step ?? sliderStep
        guard target > 0 else { return clamp(pt) }
        let snapped = (pt / target).rounded() * target
        return clamp(Self.round1(snapped))
    }

    /// 全局字号倍率（相对标准正文 17pt）
    func scale(for pt: Double) -> CGFloat {
        CGFloat(clamp(pt) / standardPt)
    }

    func nearestTickIndex(to pt: Double) -> Int {
        let ticks = tickValues
        guard !ticks.isEmpty else { return 0 }
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, tick) in ticks.enumerated() {
            let distance = abs(tick - pt)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// 解析用户自定义输入（容忍 "pt" 后缀与空格），无效或越界返回 nil
    func parseCustomInput(_ text: String) -> Double? {
        let cleaned = text
            .replacingOccurrences(of: "pt", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value.isFinite else { return nil }
        guard value >= minimumPt - 0.0001, value <= maximumPt + 0.0001 else { return nil }
        return clamp(Self.round1(value))
    }

    // MARK: 格式化

    static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// 去掉多余小数：17 → "17"，15.5 → "15.5"
    static func format(_ value: Double) -> String {
        let rounded = round1(value)
        if abs(rounded - rounded.rounded()) < 0.0001 {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }
}

// MARK: - 字体大小持久化

/// 全局字体大小存储：`sizePt` 持久化到 UserDefaults，根视图把 `scale` 注入 `\.appFontScale`。
final class FontSizeStore: ObservableObject {
    static let shared = FontSizeStore()
    static let config = FontSizeConfig.default
    static let storageKey = "app.fontSizePt"

    /// 当前字号（正文 pt）
    @Published var sizePt: Double {
        didSet {
            guard sizePt != oldValue else { return }
            persist()
        }
    }

    let config: FontSizeConfig
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, config: FontSizeConfig = .default) {
        self.config = config
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.storageKey) as? Double
        let initial = stored.map { config.clamp(FontSizeConfig.round1($0)) } ?? config.standardPt
        self.sizePt = initial
    }

    /// 全局倍率（相对标准 17pt）
    var scale: CGFloat {
        config.scale(for: sizePt)
    }

    /// 设置页右侧状态文案，如 "17pt"
    var displayText: String {
        "\(FontSizeConfig.format(sizePt))pt"
    }

    var isStandard: Bool {
        config.isStandard(sizePt)
    }

    func setSize(_ pt: Double) {
        let clamped = config.clamp(FontSizeConfig.round1(pt))
        sizePt = clamped
    }

    func resetToStandard() {
        sizePt = config.standardPt
    }

    private func persist() {
        defaults.set(sizePt, forKey: Self.storageKey)
    }
}
