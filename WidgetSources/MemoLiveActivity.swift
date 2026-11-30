import ActivityKit
import SwiftUI
import WidgetKit

struct MemoLiveActivity: Widget {
    private static let mintGreen = Color(hex: "#10B981")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemoActivityAttributes.self) { context in
            lockScreenBanner(context)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text("\(context.attributes.listName) · 今日待办")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.pendingCount == 0 ? "已清空" : "\(context.state.pendingCount) 待办")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(context.state.pendingCount == 0 ? Self.mintGreen : .secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.rows.isEmpty {
                        Label("今天没有待办", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(context.state.rows.prefix(3)) { row in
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
                        }
                        .padding(.top, 2)
                    }
                }
            } compactLeading: {
                if context.attributes.listID == nil && context.state.stats.count > 1 {
                    HStack(spacing: 3) {
                        ForEach(context.state.stats.prefix(3)) { stat in
                            Circle()
                                .fill(Color(hex: stat.colorHex))
                                .frame(width: 6, height: 6)
                                .opacity(stat.pendingCount > 0 ? 1 : 0.35)
                        }
                    }
                } else {
                    Image(systemName: context.state.pendingCount == 0 ? "checkmark.circle.fill" : "checklist")
                        .foregroundStyle(context.state.pendingCount == 0 ? Self.mintGreen : .blue)
                }
            } compactTrailing: {
                Text(context.state.pendingCount == 0 ? "✓" : "\(context.state.pendingCount)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(context.state.pendingCount == 0 ? Self.mintGreen : .primary)
            } minimal: {
                Text(context.state.pendingCount == 0 ? "✓" : "\(context.state.pendingCount)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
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

    @ViewBuilder
    private func lockScreenBanner(_ context: ActivityViewContext<MemoActivityAttributes>) -> some View {
        let total = context.state.pendingCount + context.state.completedCount

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.square.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.blue)
                Text("今日待办 · \(context.attributes.listName)")
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if context.attributes.listID == nil && context.state.stats.count > 1 {
                    HStack(spacing: 6) {
                        ForEach(context.state.stats.prefix(3)) { stat in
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
                    Text(context.state.pendingCount == 0 ? "已清空" : "\(context.state.pendingCount) 待办")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(context.state.pendingCount == 0 ? Self.mintGreen : .secondary)
                }
                Button(intent: RefreshLiveActivityIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(3)
                }
                .buttonStyle(.plain)
            }

            if context.state.rows.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Self.mintGreen)
                    Text("今天没有待办")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            } else {
                ForEach(context.state.rows) { row in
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
                    Text(context.state.pendingCount == 0 ? "今日事项已全部清空" : "共 \(context.state.pendingCount) 待办 · 已完成 \(context.state.completedCount)")
                    Spacer()
                    if total > context.state.rows.count {
                        Text("还有 \(total - context.state.rows.count) 项")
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
