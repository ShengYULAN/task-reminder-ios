import Foundation
import ActivityKit

/// App 和小组件扩展共用的实时活动数据结构。
struct TaskActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var generatedAt: Date
        var offsetMinutes: Int
        var pendingCount: Int
        var todayPendingCount: Int
        var overdueCount: Int
        var completedCount: Int
        var rows: [TaskActivityRow]
        var isStale: Bool
        var errorMessage: String?
    }

    var name: String = "任务"
}

struct TaskActivityRow: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var timeLabel: String
    var isOverdue: Bool
    var isCompleted: Bool
    var planAt: Double?
}