import ActivityKit
import SwiftUI
import WidgetKit

/// 手机定位遛狗的锁屏实时活动 + 灵动岛（v3.5 §5.5）。纯展示：距离 / 时长（系统计时器自走）/
/// 速度 / 强度分区，口径与记录页 livePanel 一致。强调色用户自由取色（设置页 ColorPicker，
/// 随卡片内容推送，默认遛狗青绿）。没拿到首个合格定位显示「正在等定位」，
/// 定位冻结或系统标 stale 显示「位置未更新」。点卡片跳回遛狗页
struct WalkLiveActivity: Widget {
    private let deepLink = URL(string: "\(TransparentBackgroundStore.urlScheme)://walk")!

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WalkActivityAttributes.self) { context in
            lockScreenBanner(context)
                .widgetURL(deepLink)
                .activitySystemActionForegroundColor(.primary)
                // 不自绘背景：锁屏卡片吃系统液态玻璃材质，这里只按用户选的色叠一层很浅着色
                .activityBackgroundTint(accent(context).opacity(0.16))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Text(context.attributes.petEmoji)
                            .font(.system(size: 14))
                        Text(context.attributes.petName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    zoneBadge(context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    metricsRow(context, valueSize: 17)
                }
            } compactLeading: {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent(context))
            } compactTrailing: {
                Text(WalkActivityAttributes.distanceCompactText(context.state.distanceM))
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(.primary)
            } minimal: {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(accent(context))
            }
        }
    }

    // MARK: - 状态提示与分区

    /// 用户自选强调色；hex 非法时 Color(hex:) 落 systemBlue——正常到不了这，跟踪器侧已兜底遛狗青绿
    private func accent(_ context: ActivityViewContext<WalkActivityAttributes>) -> Color {
        Color(hex: context.state.accentHex)
    }

    /// 定位还没就绪（等待不计入时长）或已经冻结（app 检测 / 系统标 stale）
    private func statusHint(_ context: ActivityViewContext<WalkActivityAttributes>) -> String? {
        if context.state.isLocating { return "正在等定位，拿到后开始计时" }
        if context.state.isStale || context.isStale { return "位置未更新，可能信号弱" }
        return nil
    }

    private func zoneBadge(_ state: WalkActivityAttributes.ContentState) -> some View {
        Text(state.zone.label)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(state.zone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AppTheme.soft(state.zone.color), in: Capsule())
            .lineLimit(1)
    }

    // MARK: - 指标行（距离 / 时长 / 速度）

    private func metricsRow(_ context: ActivityViewContext<WalkActivityAttributes>, valueSize: CGFloat) -> some View {
        let state = context.state
        return HStack(alignment: .center, spacing: 0) {
            metric(title: "距离") {
                Text(WalkActivityAttributes.distanceText(state.distanceM))
                    .font(.system(size: valueSize, weight: .bold).monospacedDigit())
            }
            Divider().frame(height: valueSize + 14)
            metric(title: "时长") {
                if let startedAt = state.startedAt {
                    // 系统原生计时器自走，不需要为走秒推送更新
                    Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                        .font(.system(size: valueSize, weight: .bold).monospacedDigit())
                } else {
                    Text("—")
                        .font(.system(size: valueSize, weight: .bold).monospacedDigit())
                }
            }
            Divider().frame(height: valueSize + 14)
            metric(title: "速度") {
                Text("\(WalkActivityAttributes.speedText(state.speedMps)) m/s")
                    .font(.system(size: valueSize, weight: .bold).monospacedDigit())
            }
        }
    }

    private func metric(title: String, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            value()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
    }

    // MARK: - 锁屏卡片

    private func lockScreenBanner(_ context: ActivityViewContext<WalkActivityAttributes>) -> some View {
        let state = context.state
        // 卡片本身做大（12-18 用户反馈：不是放大内容，是卡片做大）。宽度系统定死贴屏幕边距，
        // 这里用最小高度把卡片撑高、内容垂直居中；字号保持原样。总高约 148pt，在锁屏上限内
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent(context))
                    .frame(width: 8, height: 8)
                Text("\(context.attributes.petEmoji) \(context.attributes.petName) · \(state.isLocating ? "正在等定位" : "遛狗中")")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                zoneBadge(state)
            }

            metricsRow(context, valueSize: 20)

            if let hint = statusHint(context) {
                HStack(spacing: 5) {
                    Image(systemName: state.isLocating ? "location.slash" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(hint)
                        .font(.system(size: 12))
                }
                .foregroundStyle(state.isLocating ? Color.secondary : AppTheme.warning)
            }
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, minHeight: 120)
        .padding(.vertical, 14)
    }
}
