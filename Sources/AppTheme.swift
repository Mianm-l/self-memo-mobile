import SwiftUI
import UIKit

/// 全局 Design Token 3.0（「素纸手记 · Paper & Ink」）与通用手帐卡片/胶囊样式。
/// App 主体与 MemoWidget 扩展共用：
/// - 浅色（奶油宣纸）：画布 #F6F2EA + 象牙浮层 #FFFDF9 + 亚麻内嵌 #EFE9DD + 松烟墨文字；
/// - 深色（深夜书房）：黑胡桃画布 #13110F + 胡桃纸浮层 #1D1916 + 深咖亚麻 #26211D；
/// - `brand`（鼠尾草墨绿 #3D6B58 / #6FA88E）用于主操作、活跃进度、选中态；
/// - `terracotta`（陶土暖橘 #C86D44 / #E28B64）用于进食缺口补餐、重点手帐点缀；
/// - `success` 青苔薄荷、`warning` 姜黄琥珀、`danger` 朱砂印泥、`medical` 乌梅紫褐、`walkTeal` 湖山青、`deviceBadge` 铅笔灰；
/// - 保持系统原生 iOS 26 Liquid Glass 悬浮标签栏与顶栏玻璃工具胶囊。
enum AppTheme {
    // MARK: - 自适应语义色

    static let brand = adaptiveColor(light: "#3D6B58", dark: "#6FA88E")
    static let terracotta = adaptiveColor(light: "#C86D44", dark: "#E28B64")
    static let success = adaptiveColor(light: "#4B8B6B", dark: "#6BC295")
    static let warning = adaptiveColor(light: "#C98A2B", dark: "#E5AD4B")
    static let danger = adaptiveColor(light: "#C44536", dark: "#E56E5E")
    static let medical = adaptiveColor(light: "#7A5378", dark: "#B388B1")
    static let walkTeal = adaptiveColor(light: "#2F7A78", dark: "#5CB3B0")
    /// 手表 / 手机等设备来源徽标：铅笔灰，避免和「超限 / 提醒」的琥珀色混淆
    static let deviceBadge = adaptiveColor(light: "#7B746C", dark: "#A0988E")
    /// 未达标 / 中性数据（柱状图、状态圆点）
    static let neutralData = adaptiveColor(light: "#A89E91", dark: "#7C7368")

    // MARK: - 表面层级（浅色奶油宣纸 / 深色深夜书房）

    static let pageBackground = adaptiveColor(light: "#F6F2EA", dark: "#13110F")
    static let cardBackground = adaptiveColor(light: "#FFFDF9", dark: "#1D1916")
    static let innerFill = adaptiveColor(light: "#EFE9DD", dark: "#26211D")

    static let cardBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.085)
            : UIColor(red: 43 / 255, green: 36 / 255, blue: 28 / 255, alpha: 0.085)
    })

    static let dashedLine = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.12)
            : UIColor(red: 43 / 255, green: 36 / 255, blue: 28 / 255, alpha: 0.12)
    })

    /// 进度条 / 进度环底轨（宣纸墨色 9% / 深夜暖白 11%）
    static let trackFill = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.11)
            : UIColor(red: 43 / 255, green: 36 / 255, blue: 28 / 255, alpha: 0.09)
    })

    /// 透明小组件暖纸磨砂护目底（浅色 #FCF9F2 78% / 深色 #1C1815 80%）
    static let widgetScrim = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 28 / 255, green: 24 / 255, blue: 21 / 255, alpha: 0.80)
            : UIColor(red: 252 / 255, green: 249 / 255, blue: 242 / 255, alpha: 0.78)
    })

    /// 透明小组件内嵌块底（浅色墨 6% / 深色暖白 8%）
    static let widgetInnerFill = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 243 / 255, green: 237 / 255, blue: 226 / 255, alpha: 0.08)
            : UIColor(red: 43 / 255, green: 36 / 255, blue: 28 / 255, alpha: 0.06)
    })

    static let cardShadow = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.40)
            : UIColor(red: 43 / 255, green: 36 / 255, blue: 28 / 255, alpha: 0.045)
    })

    // MARK: - 圆角与间距

    /// 大卡片（Hero 卡、主功能卡、餐次/汇总大卡）
    static let cardRadius: CGFloat = 18
    /// 内嵌块 / 子卡（小图框、记录行容器、提示条）
    static let innerRadius: CGFloat = 13
    /// 卡片内边距
    static let cardPadding: CGFloat = 14
    /// 内嵌块内边距
    static let innerPadding: CGFloat = 11
    /// 卡片 / 区块间距
    static let sectionSpacing: CGFloat = 12
    /// 原生 TabView 自动下发底部安全区，滚动内容只需轻度呼吸留白
    static let tabBarClearance: CGFloat = 16

    // MARK: - 色底与内部解析

    /// 语义色浅底（默认 13% 不透明度），用于徽标底、轻提示底
    static func soft(_ color: Color, opacity: Double = 0.13) -> Color {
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

// MARK: - 卡片与手帐装帧修饰器

/// 素纸手记虚线分隔：比生硬灰线更轻量，保留手帐段落呼吸感
struct AppDashedDivider: View {
    var color: Color = AppTheme.dashedLine

    var body: some View {
        DashedLineShape()
            .stroke(color, style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
            .frame(height: 1)
    }
}

private struct DashedLineShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// 大卡片：象牙纸/胡桃纸浮层 + 18pt 连续圆角 + 细描边 + 微暖影 + 可选顶部微光晕 + 可选左边线印记色条
struct AppCardModifier: ViewModifier {
    var padding: CGFloat = AppTheme.cardPadding
    var heroWash: Color? = nil
    var leftStripe: Color? = nil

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
                                colors: [heroWash.opacity(0.068), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
            }
            .overlay(alignment: .leading) {
                if let leftStripe {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(leftStripe)
                        .frame(width: 3.5)
                        .padding(.vertical, 13)
                }
            }
            .overlay(shape.strokeBorder(AppTheme.cardBorder, lineWidth: 0.6))
            .shadow(color: AppTheme.cardShadow, radius: 9, x: 0, y: 2)
    }
}

/// 内嵌块 / 子卡：13pt 连续圆角 + 11pt 内边距 + 指定亚麻底色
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

/// Form / List 统一暖纸底色修饰器：消除系统弹窗或二级列表页的冷灰底色割裂感
struct AppFormSurfaceModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(AppTheme.pageBackground.ignoresSafeArea())
    }
}

extension View {
    /// 大卡片容器（Hero 卡、主功能卡、餐次/汇总大卡）
    func appCard(
        padding: CGFloat = AppTheme.cardPadding,
        heroWash: Color? = nil,
        leftStripe: Color? = nil
    ) -> some View {
        modifier(AppCardModifier(padding: padding, heroWash: heroWash, leftStripe: leftStripe))
    }

    /// 内嵌块 / 子卡容器（提示条、判定块、目标同步条等）
    func appInnerCard(padding: CGFloat = AppTheme.innerPadding, fill: Color = AppTheme.innerFill) -> some View {
        modifier(AppInnerCardModifier(padding: padding, fill: fill))
    }

    /// 滚动内容底部呼吸留白（配合原生 TabView 安全区）
    func appTabBarBottomInset() -> some View {
        padding(.bottom, AppTheme.tabBarClearance)
    }

    /// Form / List 统一暖宣纸/深夜胡桃画布背景
    func appFormSurface() -> some View {
        modifier(AppFormSurfaceModifier())
    }
}

// MARK: - 徽标与三层级胶囊按钮

/// 胶囊徽标：语义色 13% 底 + 语义色文字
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
            .frame(minHeight: compact ? 32 : 42)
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
            .shadow(color: tint.opacity(configuration.isPressed ? 0.14 : 0.22), radius: 8, x: 0, y: 3)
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
            .frame(minHeight: compact ? 32 : 42)
            .background(
                AppTheme.soft(tint, opacity: configuration.isPressed ? 0.22 : 0.12),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(tint.opacity(0.26), lineWidth: 0.8)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// 胶囊幽灵按钮（第 3 层级）：中性亚麻填充底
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
