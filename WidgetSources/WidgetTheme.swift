import SwiftUI
import WidgetKit

/// 小组件 / 实时活动共用视觉 Token：与 App 主体（AppTheme）同一套语义色、圆角与状态口径。
/// - 进度环/进度条固定品牌蓝表示当前进度；
/// - 达标 / 已清空 = 薄荷绿，超限 / 逾期 = 暖琥珀，未达标 = 中性灰（文字弱化为次要色）；
/// - 透明 / Liquid Glass 外观下叠一层半透明系统底色，壁纸杂乱时仍保证文字与图标对比度。
enum WidgetTheme {
    static let brand = AppTheme.brand
    static let success = AppTheme.success
    static let warning = AppTheme.warning
    static let danger = AppTheme.danger
    static let neutral = AppTheme.neutralData

    static let cardRadius: CGFloat = AppTheme.cardRadius
    static let innerRadius: CGFloat = AppTheme.innerRadius
    static let smallInnerRadius: CGFloat = 10

    /// 透明外观下垫在壁纸切片之上的系统底色不透明度（浅色模式压白、深色模式压黑）
    static let readableScrimOpacity: Double = 0.62

    /// 容器底色：透明外观时叠在壁纸切片上，保证内容可读
    static func containerFill(isTransparent: Bool) -> Color {
        isTransparent
            ? Color(uiColor: .systemBackground).opacity(readableScrimOpacity)
            : Color(uiColor: .systemBackground)
    }

    /// 内嵌块底色
    static func innerFill(isTransparent: Bool) -> Color {
        isTransparent
            ? Color.primary.opacity(0.08)
            : Color(uiColor: .secondarySystemBackground)
    }

    /// 进度条 / 进度环底轨
    static func track(isTransparent: Bool) -> Color {
        isTransparent
            ? Color.primary.opacity(0.16)
            : Color(uiColor: .tertiarySystemFill)
    }

    /// 待办强调色：已清空 = 薄荷绿；有未完成 = 分类色（全部分类时传品牌蓝）
    static func todoAccent(pendingCount: Int, listColor: Color) -> Color {
        pendingCount == 0 ? success : listColor
    }

    /// 进食状态徽标 / 圆点色：与主 App 一致，达标绿、超限琥珀、未达标中性灰
    static func feedingStatusTint(forRatio ratio: Double) -> Color {
        if ratio >= 0.90 && ratio <= 1.10 { return success }
        if ratio > 1.10 { return warning }
        return neutral
    }

    /// 进食状态文字色：未达标弱化为次要文字（同主 App Hero 卡）
    static func feedingStatusText(forRatio ratio: Double) -> Color {
        if ratio >= 0.90 && ratio <= 1.10 { return success }
        if ratio > 1.10 { return warning }
        return .secondary
    }
}

// MARK: - 进度指示

/// 进度环：品牌蓝表示当前进度（与主 App Hero 卡同一语义），中心可放百分比 / 剩余数
struct WidgetProgressRing<Content: View>: View {
    let progress: Double
    var lineWidth: CGFloat = 5
    var tint: Color = WidgetTheme.brand
    var track: Color = Color(uiColor: .tertiarySystemFill)
    private let content: Content

    init(
        progress: Double,
        lineWidth: CGFloat = 5,
        tint: Color = WidgetTheme.brand,
        track: Color = Color(uiColor: .tertiarySystemFill),
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.lineWidth = lineWidth
        self.tint = tint
        self.track = track
        self.content = content()
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: Swift.min(Swift.max(progress, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            content
        }
    }
}

/// 胶囊进度条：统一小组件里的进度指示样式
struct WidgetProgressBar: View {
    let progress: Double
    var tint: Color = WidgetTheme.brand
    var track: Color = Color(uiColor: .tertiarySystemFill)
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            let clamped = Swift.min(Swift.max(progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(track)
                Capsule()
                    .fill(tint)
                    .frame(width: proxy.size.width * clamped)
            }
        }
        .frame(height: height)
    }
}

// MARK: - 徽标

/// 小组件计数 / 状态胶囊：填充款（白字语义底）或浅底款（语义字 14% 底）
struct WidgetCountBadge: View {
    let text: String
    var color: Color = WidgetTheme.brand
    var filled: Bool = true

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(filled ? Color.white : color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(filled ? color : AppTheme.soft(color), in: Capsule())
            .lineLimit(1)
    }
}
