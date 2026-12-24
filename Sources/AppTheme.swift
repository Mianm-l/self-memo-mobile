import SwiftUI
import UIKit

/// 全局 Design Token 2.0（「温润秩序 · Warm Precision」）与通用卡片/胶囊样式。
/// App 主体与 MemoWidget 扩展共用：
/// - 浅色：温润矿石白画布 #F4F5F8 + 纯白浮层卡片 + 0.5pt 细描边与微投影；
/// - 深色：深邃曜石 #0B0E14 + 浮层 #141923 + 内嵌 #1C2331 + 高亮自适应语义色；
/// - `brand` 只用于主按钮、选中态、当前进度/活跃指示，不再表示「未达标 / 差值」；
/// - 未达标用 `neutralData`，达标用 `success`，超限/需确认用 `warning`，删除/高危用 `danger`；
/// - 医疗/用药用 `medical`，户外/低速用 `walkTeal`，设备来源徽标用冷灰 `deviceBadge`；
/// - 大卡片圆角 20、内嵌块/子卡 14、徽标/按钮统一 Capsule。
enum AppTheme {
    // MARK: - 自适应语义色

    static let brand = adaptiveColor(light: "#2563EB", dark: "#4F8EFF")
    static let success = adaptiveColor(light: "#10B981", dark: "#34D399")
    static let warning = adaptiveColor(light: "#F59E0B", dark: "#FBBF24")
    static let danger = adaptiveColor(light: "#EF4444", dark: "#F87171")
    static let medical = adaptiveColor(light: "#7C3AED", dark: "#A78BFA")
    static let walkTeal = adaptiveColor(light: "#0D9488", dark: "#2DD4BF")
    /// 手表 / 手机等设备来源徽标：冷灰，避免和「超限 / 提醒」的琥珀色混淆
    static let deviceBadge = adaptiveColor(light: "#64748B", dark: "#94A3B8")
    /// 未达标 / 中性数据（柱状图、状态圆点）：不再用品牌蓝表示「差值」
    static let neutralData = Color(uiColor: .systemGray2)

    // MARK: - 表面层级（浅色矿石白 / 深色曜石）

    static let pageBackground = adaptiveColor(light: "#F4F5F8", dark: "#0B0E14")
    static let cardBackground = adaptiveColor(light: "#FFFFFF", dark: "#141923")
    static let innerFill = adaptiveColor(light: "#F0F2F7", dark: "#1C2331")

    static let cardBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor(red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.06)
    })

    static let cardShadow = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.32)
            : UIColor(red: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.04)
    })

    // MARK: - 圆角与间距

    /// 大卡片（Hero 卡、主功能卡、餐次/汇总大卡）
    static let cardRadius: CGFloat = 20
    /// 内嵌块 / 子卡（小图框、记录行容器、提示条）
    static let innerRadius: CGFloat = 14
    /// 卡片内边距
    static let cardPadding: CGFloat = 16
    /// 内嵌块内边距
    static let innerPadding: CGFloat = 12
    /// 卡片 / 区块间距
    static let sectionSpacing: CGFloat = 14
    /// 原生 TabView 自动下发底部安全区，滚动内容只需轻度呼吸留白
    static let tabBarClearance: CGFloat = 16

    // MARK: - 色底与内部解析

    /// 语义色浅底（默认 14% 不透明度），用于徽标底、轻提示底
    static func soft(_ color: Color, opacity: Double = 0.14) -> Color {
        color.opacity(opacity)
    }

    private static func adaptiveColor(light: String, dark: String) -> Color {
        let lightUI = uiColor(hex: light)
        let darkUI = uiColor(hex: dark)
        return Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? darkUI : lightUI
        })
    }

    private static func uiColor(hex: String) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else {
            return .systemBlue
        }
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: 1.0
        )
    }
}

// MARK: - 卡片修饰器

/// 大卡片：白/深石浮层 + 20pt 连续圆角 + 细描边 + 微投影 + 可选顶部微光晕
struct AppCardModifier: ViewModifier {
    var padding: CGFloat = AppTheme.cardPadding
    var heroWash: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(AppTheme.cardBackground)
                    if let heroWash {
                        shape.fill(
                            LinearGradient(
                                colors: [heroWash.opacity(0.065), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
            }
            .overlay(shape.strokeBorder(AppTheme.cardBorder, lineWidth: 0.5))
            .shadow(color: AppTheme.cardShadow, radius: 10, x: 0, y: 2)
    }
}

/// 内嵌块 / 子卡：14pt 连续圆角 + 12pt 内边距 + 指定底色
struct AppInnerCardModifier: ViewModifier {
    var padding: CGFloat = AppTheme.innerPadding
    var fill: Color = AppTheme.innerFill

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                fill,
                in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
            )
    }
}

extension View {
    /// 大卡片容器（Hero 卡、主功能卡、餐次/汇总大卡）
    func appCard(padding: CGFloat = AppTheme.cardPadding, heroWash: Color? = nil) -> some View {
        modifier(AppCardModifier(padding: padding, heroWash: heroWash))
    }

    /// 内嵌块 / 子卡容器（提示条、判定块、目标同步条等）
    func appInnerCard(padding: CGFloat = AppTheme.innerPadding, fill: Color = AppTheme.innerFill) -> some View {
        modifier(AppInnerCardModifier(padding: padding, fill: fill))
    }

    /// 滚动内容底部呼吸留白（配合原生 TabView 安全区）
    func appTabBarBottomInset() -> some View {
        padding(.bottom, AppTheme.tabBarClearance)
    }
}

// MARK: - 徽标与三层级胶囊按钮

/// 胶囊徽标：语义色 14% 底 + 语义色文字
struct AppBadge: View {
    let text: String
    var color: Color = AppTheme.brand
    var font: AppFont = .caption2.weight(.semibold)

    var body: some View {
        Text(text)
            .appFont(font.monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(AppTheme.soft(color), in: Capsule())
    }
}

/// 胶囊主按钮（第 1 层级）：语义色实心填充 + 轻微顶部光泽与同色柔影
struct AppPrimaryPillButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 13 : 16)
            .frame(minHeight: compact ? 32 : 44)
            .background(
                LinearGradient(
                    colors: [tint.opacity(0.90), tint],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
            )
            .shadow(color: tint.opacity(configuration.isPressed ? 0.14 : 0.24), radius: 8, x: 0, y: 3)
            .opacity(configuration.isPressed ? 0.90 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// 胶囊次按钮（第 2 层级）：语义色浅底 + 细描边
struct AppSecondaryPillButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, compact ? 12 : 14)
            .frame(minHeight: compact ? 32 : 44)
            .background(
                AppTheme.soft(tint, opacity: configuration.isPressed ? 0.22 : 0.12),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(tint.opacity(0.24), lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// 胶囊幽灵按钮（第 3 层级）：中性内嵌填充底
struct AppGhostPillButtonStyle: ButtonStyle {
    var compact: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(compact ? .caption.weight(.semibold) : .subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, compact ? 11 : 14)
            .frame(minHeight: compact ? 32 : 38)
            .background(
                AppTheme.innerFill.opacity(configuration.isPressed ? 0.75 : 1),
                in: Capsule()
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// 紧凑胶囊次按钮：浅底 + 语义色文字，适合行内/卡片头部操作
struct AppTintedCapsuleButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppTheme.soft(tint, opacity: configuration.isPressed ? 0.24 : 0.13), in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

// Color(hex:) 定义在 RemindersStore.swift（App 与小组件共用该文件）。
