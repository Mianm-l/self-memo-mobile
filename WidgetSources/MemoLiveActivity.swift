import ActivityKit
import SwiftUI
import WidgetKit

struct MemoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MemoActivityAttributes.self) { context in
            lockScreenBanner(context)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.listName)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.pendingCount == 0 ? "已清空" : "\(context.state.pendingCount) 待办")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.rows.isEmpty {
                        Label("今天没有待办", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(context.state.rows.prefix(3)) { row in
                                Button(intent: toggleIntent(for: row)) {
                                    TodoRowView(
                                        title: row.title,
                                        done: row.done,
                                        liveActivity: true,
                                        circleColor: Color(hex: row.colorHex))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.pendingCount == 0 ? "checkmark.circle.fill" : "checklist")
                    .foregroundStyle(context.state.pendingCount == 0 ? .green : .blue)
            } compactTrailing: {
                Text("\(context.state.pendingCount)")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(context.state.pendingCount == 0 ? .green : .primary)
            } minimal: {
                Text("\(context.state.pendingCount)")
                    .font(.caption2.monospacedDigit().bold())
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checklist")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("今日待办 · \(context.attributes.listName)")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(context.state.pendingCount == 0 ? "已清空" : "\(context.state.pendingCount) 待办")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(context.state.pendingCount == 0 ? .green : .secondary)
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
                        .foregroundStyle(.green)
                    Text("今天没有待办")
                        .font(.subheadline)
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
                            circleColor: Color(hex: row.colorHex))
                    }
                    .buttonStyle(.plain)
                }
                let total = context.state.pendingCount + context.state.completedCount
                if total > context.state.rows.count {
                    Text("还有 \(total - context.state.rows.count) 项")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
