import ActivityKit
import SwiftUI
import WidgetKit

/// 锁屏实时活动 + 灵动岛：与小组件 / App 主体共用 AppTheme 语义色与进度条样式。
/// 只展示核心状态（剩余数 / 进度）与高频动作（勾选、刷新），不塞长文案。
struct MemoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemoActivityAttributes.self) { context in
            lockScreenBanner(context)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(accentColor(context))
                            .frame(width: 8, height: 8)
                        Text(context.attributes.listName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    statusBadge(context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    expandedBottom(context)
                }
            } compactLeading: {
                compactLeading(context)
            } compactTrailing: {
                compactTrailing(context)
            } minimal: {
                minimal(context)
            }
        }
    }

    /// @Parameter 参数需默认构造后逐个赋值
    private func toggleIntent(for row: MemoActivityAttributes.TaskRow) -> ToggleLiveActivityReminderIntent {
        let intent = ToggleLiveActivityReminderIntent()
        intent.itemID = row.itemID
        intent.setCompleted = !row.done
        return intent
    }

    /// 有未完成 = 品牌蓝，已清空 = 薄荷绿
    private func accentColor(_ context: ActivityViewContext<MemoActivityAttributes>) -> Color {
        context.state.pendingCount == 0 ? AppTheme.success : AppTheme.brand
    }

    private func completionProgress(_ state: MemoActivityAttributes.ContentState) -> Double {
        let total = state.pendingCount + state.completedCount
        return total == 0 ? 1.0 : Double(state.completedCount) / Double(total)
    }

    /// 状态胶囊：剩余 N 待办（品牌蓝浅底）/ 已清空（薄荷绿浅底）
    private func statusBadge(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let cleared = context.state.pendingCount == 0
        let tint = cleared ? AppTheme.success : AppTheme.brand
        return Text(cleared ? "已清空" : "\(context.state.pendingCount) 待办")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AppTheme.soft(tint), in: Capsule())
            .lineLimit(1)
    }

    // MARK: - 灵动岛展开 / 紧凑 / 最小

    @ViewBuilder
    private func expandedBottom(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let rows = context.state.rows
        if rows.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.success)
                Text("今天没有待办")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        } else {
            let shown = Array(rows.prefix(3))
            let total = context.state.pendingCount + context.state.completedCount
            VStack(alignment: .leading, spacing: 7) {
                ForEach(shown) { row in
                    Button(intent: toggleIntent(for: row)) {
                        TodoRowView(
                            title: row.title,
                            done: row.done,
                            liveActivity: true,
                            circleColor: Color(hex: row.colorHex),
                            timeTag: row.timeTag,
                            isOverdue: row.isOverdue)
                    }
                    .buttonStyle(.plain)
                }
                if total > shown.count {
                    Text("还有 \(total - shown.count) 项")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func compactLeading(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let state = context.state
        if context.attributes.listID == nil && state.stats.count > 1 {
            HStack(spacing: 3) {
                ForEach(state.stats.prefix(3)) { stat in
                    Circle()
                        .fill(Color(hex: stat.colorHex))
                        .frame(width: 6, height: 6)
                        .opacity(stat.pendingCount > 0 ? 1 : 0.35)
                }
            }
        } else {
            let tint = accentColor(context)
            WidgetProgressRing(
                progress: completionProgress(state),
                lineWidth: 2,
                tint: tint,
                track: Color.primary.opacity(0.22)
            ) {
                Image(systemName: state.pendingCount == 0 ? "checkmark" : "checklist")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(tint)
            }
            .frame(width: 17, height: 17)
        }
    }

    private func compactTrailing(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let cleared = context.state.pendingCount == 0
        return Text(cleared ? "✓" : "\(context.state.pendingCount)")
            .font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(cleared ? AppTheme.success : .primary)
    }

    private func minimal(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let cleared = context.state.pendingCount == 0
        return Text(cleared ? "✓" : "\(context.state.pendingCount)")
            .font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(cleared ? AppTheme.success : .primary)
    }

    // MARK: - 锁屏卡片

    @ViewBuilder
    private func lockScreenBanner(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let state = context.state
        let total = state.pendingCount + state.completedCount
        let cleared = state.pendingCount == 0
        let accent = accentColor(context)

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: cleared ? "checkmark.circle.fill" : "checklist")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                Text("今日待办 · \(context.attributes.listName)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if context.attributes.listID == nil && state.stats.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(state.stats.prefix(3)) { stat in
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(Color(hex: stat.colorHex))
                                    .frame(width: 6, height: 6)
                                Text("\(stat.pendingCount)")
                                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    statusBadge(context)
                }
                Button(intent: RefreshLiveActivityIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
            }

            WidgetProgressBar(
                progress: completionProgress(state),
                tint: accent,
                track: Color.primary.opacity(0.14),
                height: 3
            )

            if state.rows.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppTheme.success)
                    Text("今天没有待办")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(state.rows) { row in
                    Button(intent: toggleIntent(for: row)) {
                        TodoRowView(
                            title: row.title,
                            done: row.done,
                            liveActivity: true,
                            circleColor: Color(hex: row.colorHex),
                            timeTag: row.timeTag,
                            isOverdue: row.isOverdue)
                    }
                    .buttonStyle(.plain)
                }
                HStack {
                    Text(cleared ? "今日事项已全部清空" : "共 \(state.pendingCount) 待办 · 已完成 \(state.completedCount)")
                    Spacer()
                    if total > state.rows.count {
                        Text("还有 \(total - state.rows.count) 项")
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
