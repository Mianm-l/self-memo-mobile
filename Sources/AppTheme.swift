import SwiftUI

/// 全局 Design Token 与通用卡片/胶囊样式。
/// 约定：
/// - `brand` 只用于主按钮、选中态、当前进度/活跃指示，不再表示「未达标 / 差值」；
/// - 未达标用 `neutralData`，达标用 `success`，超限/需确认用 `warning`，删除/高危用 `danger`；
/// - 医疗/用药用 `medical`，手表等设备来源徽标用中性的 `deviceBadge`（冷灰），不再借用琥珀色；
/// - 大卡片圆角 20、内嵌块/子卡 14、徽标/按钮统一 Capsule。
enum AppTheme {
    // MARK: - 语义色

    static let brand = Color(hex: "#2563EB")
    static let success = Color(hex: "#10B981")
    static let warning = Color(hex: "#F59E0B")
    static let danger = Color(hex: "#EF4444")
    static let medical = Color(hex: "#8B5CF6")
    /// 手表 / 手机等设备来源徽标：冷灰，避免和「超限 / 提醒」的琥珀色混淆
    static let deviceBadge = Color(hex: "#64748B")
    /// 未达标 / 中性数据（柱状图、状态圆点）：不再用品牌蓝表示「差值」
    static let neutralData = Color(uiColor: .systemGray2)

    // MARK: - 表面

    static let pageBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let innerFill = Color(uiColor: .tertiarySystemFill)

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
    /// 压栈二级页底部为悬浮标签栏预留的安全区
    static let tabBarClearance: CGFloat = 84

    // MARK: - 色底

    /// 语义色浅底（默认 14% 不透明度），用于徽标底、轻提示底
    static func soft(_ color: Color, opacity: Double = 0.14) -> Color {
        color.opacity(opacity)
    }
}

// MARK: - 卡片修饰器

/// 大卡片：白/深灰浮层 + 20pt 连续圆角 + 16pt 内边距
struct AppCardModifier: ViewModifier {
    var padding: CGFloat = AppTheme.cardPadding

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                AppTheme.cardBackground,
                in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
            )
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
    func appCard(padding: CGFloat = AppTheme.cardPadding) -> some View {
        modifier(AppCardModifier(padding: padding))
    }

    /// 内嵌块 / 子卡容器（提示条、判定块、目标同步条等）
    func appInnerCard(padding: CGFloat = AppTheme.innerPadding, fill: Color = AppTheme.innerFill) -> some View {
        modifier(AppInnerCardModifier(padding: padding, fill: fill))
    }

    /// 压栈二级页的滚动内容底部留白，避免被悬浮标签栏遮挡
    func appTabBarBottomInset() -> some View {
        padding(.bottom, AppTheme.tabBarClearance)
    }
}

// MARK: - 徽标与按钮

/// 胶囊徽标：语义色 14% 底 + 语义色文字
struct AppBadge: View {
    let text: String
    var color: Color = AppTheme.brand
    var font: Font = .caption2.weight(.semibold)

    var body: some View {
        Text(text)
            .font(font.monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AppTheme.soft(color), in: Capsule())
    }
}

/// 胶囊次按钮：浅底 + 语义色文字，和主按钮（填充）形成一级/二级层次
struct AppTintedCapsuleButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AppTheme.soft(tint, opacity: configuration.isPressed ? 0.24 : 0.14), in: Capsule())
            .contentShape(Capsule())
    }
}

// Color(hex:) 定义在 RemindersStore.swift（App 与小组件共用该文件），这里直接复用。
