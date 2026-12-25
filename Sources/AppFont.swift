import SwiftUI

// MARK: - 可缩放字体（「设置 → 字体大小」全局生效）

/// 全局字号缩放倍率：根视图注入 `FontSizeStore.scale`，未注入时默认 1.0（小组件 / 预览保持原字号）。
private struct AppFontScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var appFontScale: CGFloat {
        get { self[AppFontScaleKey.self] }
        set { self[AppFontScaleKey.self] = newValue }
    }
}

/// 替代 SwiftUI `Font` 的可缩放字体描述：
/// - 语义字号（caption / subheadline / body ...）按系统默认 pt 记录基准值，再乘以全局倍率；
/// - 固定字号 `.system(size:weight:design:)` 同样按倍率缩放；
/// - 保留 `weight` / `monospacedDigit` / `monospaced` 链式写法，调用处与原生 `Font` 一致。
struct AppFont {
    enum Base {
        case text(TextStyle)
        case fixed(CGFloat)
    }

    enum TextStyle {
        case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2

        /// 对应系统默认 Dynamic Type 的基准字号（pt）
        var baseSize: CGFloat {
            switch self {
            case .largeTitle: return 34
            case .title: return 28
            case .title2: return 22
            case .title3: return 20
            case .headline: return 17
            case .body: return 17
            case .callout: return 16
            case .subheadline: return 15
            case .footnote: return 13
            case .caption: return 12
            case .caption2: return 11
            }
        }

        /// 系统语义字号的默认字重（headline 默认 semibold，其余 regular）
        var baseWeight: Font.Weight {
            switch self {
            case .headline: return .semibold
            default: return .regular
            }
        }
    }

    var base: Base
    private var explicitWeight: Font.Weight?
    private var explicitDesign: Font.Design?
    private var usesMonospacedDigit: Bool = false
    private var usesMonospaced: Bool = false

    init(base: Base, weight: Font.Weight? = nil, design: Font.Design? = nil) {
        self.base = base
        self.explicitWeight = weight
        self.explicitDesign = design
    }

    // MARK: 语义字号

    static let largeTitle = AppFont(base: .text(.largeTitle))
    static let title = AppFont(base: .text(.title))
    static let title2 = AppFont(base: .text(.title2))
    static let title3 = AppFont(base: .text(.title3))
    static let headline = AppFont(base: .text(.headline))
    static let body = AppFont(base: .text(.body))
    static let callout = AppFont(base: .text(.callout))
    static let subheadline = AppFont(base: .text(.subheadline))
    static let footnote = AppFont(base: .text(.footnote))
    static let caption = AppFont(base: .text(.caption))
    static let caption2 = AppFont(base: .text(.caption2))

    // MARK: 固定字号

    static func system(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> AppFont {
        AppFont(base: .fixed(size), weight: weight, design: design)
    }

    // MARK: 链式修饰

    func weight(_ weight: Font.Weight) -> AppFont {
        var copy = self
        copy.explicitWeight = weight
        return copy
    }

    func design(_ design: Font.Design) -> AppFont {
        var copy = self
        copy.explicitDesign = design
        return copy
    }

    func monospacedDigit() -> AppFont {
        var copy = self
        copy.usesMonospacedDigit = true
        return copy
    }

    func monospaced() -> AppFont {
        var copy = self
        copy.usesMonospaced = true
        return copy
    }

    // MARK: 解析

    /// 按全局倍率解析成 SwiftUI `Font`
    func resolve(scale: CGFloat) -> Font {
        let baseSize: CGFloat
        let defaultWeight: Font.Weight
        switch base {
        case .text(let style):
            baseSize = style.baseSize
            defaultWeight = style.baseWeight
        case .fixed(let size):
            baseSize = size
            defaultWeight = .regular
        }

        let resolvedSize = max(baseSize * max(scale, 0.1), 1)
        var font = Font.system(
            size: resolvedSize,
            weight: explicitWeight ?? defaultWeight,
            design: explicitDesign ?? .default
        )
        if usesMonospacedDigit {
            font = font.monospacedDigit()
        }
        if usesMonospaced {
            font = font.monospaced()
        }
        return font
    }
}

// MARK: - View 修饰器

private struct AppFontModifier: ViewModifier {
    let font: AppFont
    @Environment(\.appFontScale) private var scale

    func body(content: Content) -> some View {
        content.font(font.resolve(scale: scale))
    }
}

extension View {
    /// 替代 `.font(...)`：字号随「设置 → 字体大小」的全局倍率缩放
    func appFont(_ font: AppFont) -> some View {
        modifier(AppFontModifier(font: font))
    }
}
