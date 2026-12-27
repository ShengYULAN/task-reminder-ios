import Foundation
import ActivityKit

/// 锁屏实时活动可选的显示范围：今天（含逾期）或一周（含逾期 + 未来 7 天）。
enum TaskLiveActivityRange: Int, CaseIterable {
    case today = 1
    case week = 7

    var title: String {
        self == .today ? "今天" : "一周"
    }

    static func normalizedDays(_ days: Int) -> Int {
        days == 1 ? 1 : 7
    }

    /// 保存在主 App 的 UserDefaults 里；LiveActivityIntent 会在主 App 进程执行，所以两处读写的是同一份。
    static var selectedDays: Int {
        get { normalizedDays(UserDefaults.standard.integer(forKey: "tm.live.rangeDays")) }
        set { UserDefaults.standard.set(normalizedDays(newValue), forKey: "tm.live.rangeDays") }
    }

    static let cacheKey = "tm.live.cache.v2"
}

/// App 和小组件扩展共用的实时活动数据结构。
struct TaskActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var generatedAt: Date
        var offsetMinutes: Int
        var selectedRangeDays: Int
        var completedCount: Int
        var todayTotalCount: Int
        var todayOverdueCount: Int
        var weekTotalCount: Int
        var weekOverdueCount: Int
        var todayRows: [TaskActivityRow]
        var weekRows: [TaskActivityRow]
        var isStale: Bool
        var errorMessage: String?

        var selectedRange: TaskLiveActivityRange {
            TaskLiveActivityRange(rawValue: selectedRangeDays) ?? .week
        }

        var currentRows: [TaskActivityRow] {
            selectedRange == .today ? todayRows : weekRows
        }

        var currentTotalCount: Int {
            selectedRange == .today ? todayTotalCount : weekTotalCount
        }

        var currentOverdueCount: Int {
            selectedRange == .today ? todayOverdueCount : weekOverdueCount
        }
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