import SwiftUI
import UIKit

/// 全局 Design Token 4.0（「清屿宠记 · Cool Pet Journal」）与通用手帐卡片/胶囊样式。
/// App 主体与 MemoWidget 扩展共用：
/// - 浅色（晨雾清蓝）：冰雾蓝白画布 #F2F5F9 + 纯白浮层 #FFFFFF + 浅雾内嵌 #E8EEF5 + 深海墨蓝文字；
/// - 深色（极夜星蓝）：深海夜蓝 #0F141C + 深板岩卡 #171E29 + 深蓝内嵌 #202938；
/// - 全站统一冷蓝体系（零杂色、零紫调）：
///   `brand`（冰川钴蓝 #2563A6 / #5FA4E8）用于主操作、活跃进度、选中态；
///   `terracotta`（峡湾冰青 #248299 / #57BED4，保留原 Token 名兼容引用）用于进食缺口提示与辅色强调；
///   `success` 极地松绿、`warning` 冷雾琥珀、`danger` 冷绯红、`medical` 深海钢蓝、`walkTeal` 冰湖青蓝、`deviceBadge` 冷石板灰；
/// - 保持系统原生 iOS 26 Liquid Glass 悬浮标签栏与顶栏玻璃工具胶囊。
enum AppTheme {
    // MARK: - 自适应语义色（统一冰川蓝冷调体系）

    static let brand = adaptiveColor(light: "#2563A6", dark: "#5FA4E8")
    /// 辅色强调（峡湾冰青，沿用原属性名保持全站调用兼容）
    static let terracotta = adaptiveColor(light: "#248299", dark: "#57BED4")
    static let success = adaptiveColor(light: "#258A74", dark: "#55C2A9")
    static let warning = adaptiveColor(light: "#B88230", dark: "#E5B25D")
    static let danger = adaptiveColor(light: "#C94D59", dark: "#EA7782")
    /// 病史 / 用药 / 蛋白图例：深海钢蓝（同色系去紫）
    static let medical = adaptiveColor(light: "#3B6D8C", dark: "#76AED0")
    static let walkTeal = adaptiveColor(light: "#237E8A", dark: "#57BFC9")
    /// 手表 / 手机等设备来源徽标：冷石板灰，避免和「超限 / 提醒」的琥珀色混淆
    static let deviceBadge = adaptiveColor(light: "#6B7B90", dark: "#8EA0B6")
    /// 未达标 / 中性数据（柱状图、状态圆点）
    static let neutralData = adaptiveColor(light: "#94A3B8", dark: "#73849B")

    /// 宠物头像柔冷底色
    static let dogAvatarTint = adaptiveColor(light: "#DCEBFA", dark: "#243A54")
    static let catAvatarTint = adaptiveColor(light: "#D9EFF2", dark: "#1E3B42")

    // MARK: - 表面层级（浅色晨雾清蓝 / 深色极夜星蓝）

    static let pageBackground = adaptiveColor(light: "#F2F5F9", dark: "#0F141C")
    static let cardBackground = adaptiveColor(light: "#FFFFFF", dark: "#171E29")
    static let innerFill = adaptiveColor(light: "#E8EEF5", dark: "#202938")

    static let cardBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 214 / 255, green: 230 / 255, blue: 250 / 255, alpha: 0.085)
            : UIColor(red: 26 / 255, green: 44 / 255, blue: 70 / 255, alpha: 0.075)
    })

    static let dashedLine = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 214 / 255, green: 230 / 255, blue: 250 / 255, alpha: 0.11)
            : UIColor(red: 26 / 255, green: 44 / 255, blue: 70 / 255, alpha: 0.10)
    })

    /// 进度条 / 进度环底轨（深蓝灰 8.5% / 冰雾白 11%）
    static let trackFill = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 214 / 255, green: 230 / 255, blue: 250 / 255, alpha: 0.11)
            : UIColor(red: 26 / 255, green: 44 / 255, blue: 70 / 255, alpha: 0.085)
    })

    /// 透明小组件冰雾磨砂护目底（浅色 #F5F8FC 78% / 深色 #141C27 80%）
    static let widgetScrim = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 20 / 255, green: 28 / 255, blue: 39 / 255, alpha: 0.80)
            : UIColor(red: 245 / 255, green: 248 / 255, blue: 252 / 255, alpha: 0.78)
    })

    /// 透明小组件内嵌块底（浅色深蓝 6% / 深色冰雾白 8%）
    static let widgetInnerFill = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 214 / 255, green: 230 / 255, blue: 250 / 255, alpha: 0.08)
            : UIColor(red: 26 / 255, green: 44 / 255, blue: 70 / 255, alpha: 0.06)
    })

    static let cardShadow = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.42)
            : UIColor(red: 20 / 255, green: 36 / 255, blue: 60 / 255, alpha: 0.05)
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

/// 大卡片：纯白/深板岩浮层 + 18/20pt 连续圆角 + 细描边 + 微冷影 + 可选冷雾渐变头卡底 + 可选左边线印记色条
struct AppCardModifier: ViewModifier {
    var padding: CGFloat = AppTheme.cardPadding
    var heroWash: Color? = nil
    var leftStripe: Color? = nil

    func body(content: Content) -> some View {
        let radius: CGFloat = heroWash != nil ? 20 : AppTheme.cardRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(padding)
            .background {
                ZStack {
                    shape.fill(AppTheme.cardBackground)
                    if let heroWash {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.clear,
                                    heroWash.opacity(0.065),
                                    AppTheme.terracotta.opacity(0.055),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        shape.fill(
                            RadialGradient(
                                colors: [heroWash.opacity(0.09), Color.clear],
                                center: .topTrailing,
                                startRadius: 6,
                                endRadius: 150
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
            .overlay(shape.strokeBorder(AppTheme.cardBorder, lineWidth: 0.65))
            .shadow(color: AppTheme.cardShadow, radius: 10, x: 0, y: 3)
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

// MARK: - 定制宠物头像组件（内置白博美 / 蓝金渐层手绘头像，App 与小组件共用）

/// 统一宠物头像视图：优先加载 Assets 中的手绘萌宠头像，缺省时优雅降级为物种 Emoji。
/// - `cornerRadius == nil` 渲染圆形（切宠胶囊用）；传入数值（如 `14`）渲染连续圆角方标（Hero 头卡用）。
struct PetAvatarView: View {
    let species: PetSpecies
    var size: CGFloat = 28
    var cornerRadius: CGFloat? = nil

    private var assetName: String {
        switch species {
        case .dog: return "PetAvatarDog"
        case .cat: return "PetAvatarCat"
        }
    }

    private var backdropColor: Color {
        switch species {
        case .dog: return AppTheme.dogAvatarTint
        case .cat: return AppTheme.catAvatarTint
        }
    }

    var body: some View {
        let base = Group {
            if let uiImage = UIImage(named: assetName) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.14)
            } else {
                Text(species.emoji)
                    .font(.system(size: size * 0.56))
            }
        }
        .frame(width: size, height: size)
        .background(backdropColor)

        if let cornerRadius {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            base
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.55), lineWidth: 0.6))
        } else {
            base
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.6))
        }
    }
}

// Color(hex:) 定义在 RemindersStore.swift（App 与小组件共用该文件）。
