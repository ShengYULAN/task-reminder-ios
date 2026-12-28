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

/// 小组件与实时活动共用的标签筛选特殊值：「无标签」= 只显示没有任何标签的任务。
enum TaskTagFilterValue {
    static let untagged = "__tm_untagged__"
}

/// 保存在主 App 的 UserDefaults 里；实时活动里的标签筛选选择（nil = 全部）。
enum TaskLiveActivityTagSettings {
    private static let selectedKey = "tm.live.tagFilter"

    static var selectedTag: String? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: selectedKey) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: selectedKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: selectedKey)
            }
        }
    }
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
        /// 当前按哪个标签筛选；nil 表示「全部」，`TaskTagFilterValue.untagged` 表示「无标签」。
        var selectedTag: String? = nil
        /// 当前任务里出现过的全部标签，用于在锁屏上循环切换。
        var availableTags: [String]? = nil

        var tagOptions: [String] {
            availableTags ?? []
        }

        var selectedTagLabel: String {
            guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return "全部" }
            if selectedTag == TaskTagFilterValue.untagged { return "无标签" }
            return "#\(selectedTag)"
        }

        /// 动态岛等位置显示当前激活筛选的短文案；「全部」时不显示。
        var selectedTagBadgeText: String? {
            guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return nil }
            return selectedTag == TaskTagFilterValue.untagged ? "无标签" : "#\(selectedTag)"
        }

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