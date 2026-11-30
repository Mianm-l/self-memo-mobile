import SwiftUI
import WidgetKit

struct MemoWidgetView: View {
    let entry: MemoEntry
    @Environment(\.widgetFamily) private var family

    private var maxRows: Int {
        switch family {
        case .systemLarge: return 14
        case .systemMedium: return 8
        default: return 4
        }
    }

    var body: some View {
        Group {
            if entry.needsAuth {
                VStack(spacing: 6) {
                    Image(systemName: "lock.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(.secondary)
                    Text("打开随手备忘\n授权提醒事项")
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entry.pending.isEmpty && entry.completed.isEmpty {
                VStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(.green)
                    Text("今天没有待办")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .containerBackground(for: .widget) {
            entry.style == .transparent ? Color.clear : Color(uiColor: .systemBackground)
        }
        .widgetURL(URL(string: "reminders://"))
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle()
                    .fill(entry.listColor)
                    .frame(width: 8, height: 8)
                Text(entry.listName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if !entry.pending.isEmpty {
                    Text("\(entry.pending.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.blue, in: Capsule())
                }
            }
            let shownPending = Array(entry.pending.prefix(maxRows))
            ForEach(shownPending, id: \.itemID) { item in
                Button(intent: toggleIntent(item, completed: true)) {
                    TodoRowView(title: item.title, done: false, compact: true, circleColor: entry.listColor)
                }
                .buttonStyle(.plain)
            }
            let remainingSlots = maxRows - shownPending.count
            if remainingSlots > 0 {
                ForEach(entry.completed.prefix(remainingSlots), id: \.itemID) { item in
                    Button(intent: toggleIntent(item, completed: false)) {
                        TodoRowView(title: item.title, done: true, compact: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            let total = entry.pending.count + entry.completed.count
            if total > maxRows {
                Text("还有 \(total - maxRows) 项")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// @Parameter 参数需默认构造后逐个赋值
    private func toggleIntent(_ item: ReminderItem, completed: Bool) -> ToggleReminderIntent {
        let intent = ToggleReminderIntent()
        intent.itemID = item.itemID
        intent.setCompleted = completed
        return intent
    }
}
