import ActivityKit
import Foundation

struct MemoActivityAttributes: ActivityAttributes {
    struct TaskRow: Codable, Hashable, Identifiable {
        let itemID: String
        let title: String
        let done: Bool
        let colorHex: String

        var id: String { itemID }
    }

    struct ContentState: Codable, Hashable {
        let rows: [TaskRow]
        let pendingCount: Int
        let completedCount: Int
        let updatedAt: Date
    }

    /// nil 表示全部分类;非 nil 为指定提醒事项分类的 calendarIdentifier
    let listID: String?
    let listName: String
}
