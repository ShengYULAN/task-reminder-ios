import WidgetKit
import SwiftUI
import Foundation
import AppIntents
import ActivityKit

// 和主 App 共用同一个线上任务服务（数据来自 /api/tasks 和 /api/settings）
private let appBaseURL = "https://tasks.suixietai.dpdns.org"
private let widgetKindName = "TaskTodayWidget"
private let weekWidgetKindName = "TaskWeekWidget"

// MARK: - 显示时间范围（点小组件左上角的时间标题可切换：今天 / 三天 / 一周 / 30天）

enum WeekRangeOption: Int, CaseIterable, Hashable {
    case oneDay = 1
    case threeDays = 3
    case week = 7
    case month = 30

    var title: String {
        switch self {
        case .oneDay: return "今天"
        case .threeDays: return "三天"
        case .week: return "一周"
        case .month: return "30天"
        }
    }
}

enum WeekRangeSettings {
    private static let daysKey = "tm.widget.week.rangeDays"
    private static let pickerOpenKey = "tm.widget.week.pickerOpen"
    private static let fastReloadKey = "tm.widget.week.fastReloadUntil"
    private static let fastReloadWindow: TimeInterval = 8

    static var selected: WeekRangeOption {
        get {
            let stored = UserDefaults.standard.integer(forKey: daysKey)
            return WeekRangeOption(rawValue: stored) ?? .week
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: daysKey)
        }
    }

    static var selectedDays: Int { selected.rawValue }

    static var isPickerOpen: Bool {
        get { UserDefaults.standard.bool(forKey: pickerOpenKey) }
        set { UserDefaults.standard.set(newValue, forKey: pickerOpenKey) }
    }

    static func apply(_ range: WeekRangeOption) {
        selected = range
        isPickerOpen = false
    }

    // 小组件里的点按交互只需要改展示状态，先给一个很短的标记，
    // 让 timeline provider 直接用本地缓存立刻重绘，不再等网络请求。
    static func markFastReload() {
        let until = Date().timeIntervalSince1970 + fastReloadWindow
        UserDefaults.standard.set(until, forKey: fastReloadKey)
    }

    static var shouldUseCachedEntry: Bool {
        let until = UserDefaults.standard.double(forKey: fastReloadKey)
        guard until > 0 else { return false }
        if Date().timeIntervalSince1970 <= until {
            return true
        }
        UserDefaults.standard.removeObject(forKey: fastReloadKey)
        return false
    }
}

// MARK: - 小组件交互（点「一周 ⌄」展开时间范围选项，再点一个选项立刻切换）

struct ToggleWeekRangePickerIntent: AppIntent {
    static var title: LocalizedStringResource = "展开或收起时间范围"
    static var description = IntentDescription("展开或收起小组件上的时间范围选项")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        let willOpen = !WeekRangeSettings.isPickerOpen
        WeekRangeSettings.isPickerOpen = willOpen
        if willOpen {
            TaskTagFilterSettings.isPickerOpen = false
        }
        WeekRangeSettings.markFastReload()
        WidgetCenter.shared.reloadTimelines(ofKind: weekWidgetKindName)
        return .result()
    }
}

struct SelectWeekRangeIntent: AppIntent {
    static var title: LocalizedStringResource = "切换显示的时间范围"
    static var description = IntentDescription("在今天、三天、一周和 30 天之间切换小组件显示范围")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "显示天数")
    var days: Int

    init(days: Int) {
        self.days = days
    }

    init() {}

    func perform() async throws -> some IntentResult {
        WeekRangeSettings.apply(WeekRangeOption(rawValue: days) ?? .week)
        TaskTagFilterSettings.isPickerOpen = false
        WeekRangeSettings.markFastReload()
        WidgetCenter.shared.reloadTimelines(ofKind: weekWidgetKindName)
        return .result()
    }
}

// MARK: - 小组件标签筛选（点标签胶囊展开「全部 + 各标签」选项）

enum TaskTagFilterSettings {
    private static let selectedKey = "tm.widget.tagFilter"
    private static let pickerOpenKey = "tm.widget.tagPickerOpen"

    static var selected: String? {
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

    static var isPickerOpen: Bool {
        get { UserDefaults.standard.bool(forKey: pickerOpenKey) }
        set { UserDefaults.standard.set(newValue, forKey: pickerOpenKey) }
    }

    static func apply(_ tag: String?) {
        selected = tag
        isPickerOpen = false
    }
}

struct ToggleWeekTagPickerIntent: AppIntent {
    static var title: LocalizedStringResource = "展开或收起标签筛选"
    static var description = IntentDescription("展开或收起小组件上的标签筛选选项")
    static var openAppWhenRun: Bool { false }

    func perform() async throws -> some IntentResult {
        let willOpen = !TaskTagFilterSettings.isPickerOpen
        TaskTagFilterSettings.isPickerOpen = willOpen
        if willOpen {
            WeekRangeSettings.isPickerOpen = false
        }
        WeekRangeSettings.markFastReload()
        WidgetCenter.shared.reloadTimelines(ofKind: weekWidgetKindName)
        return .result()
    }
}

struct SelectWeekTagIntent: AppIntent {
    static var title: LocalizedStringResource = "按标签筛选任务"
    static var description = IntentDescription("在小组件上按标签筛选显示的任务")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "标签")
    var tag: String

    init(tag: String) {
        self.tag = tag
    }

    init() {}

    func perform() async throws -> some IntentResult {
        TaskTagFilterSettings.apply(tag)
        WeekRangeSettings.markFastReload()
        WidgetCenter.shared.reloadTimelines(ofKind: weekWidgetKindName)
        return .result()
    }
}

// 实时活动「今天 / 一周」切换。这个声明在小组件扩展里只负责让 Button 能编译和显示；
// LiveActivityIntent 会由系统放到主 App 进程执行，真正逻辑在 TaskApp/LiveActivityManager.swift。
struct SelectLiveRangeIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "切换实时活动显示范围"
    static var description = IntentDescription("在「今天」和「一周」之间切换锁屏实时活动显示的任务")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "显示天数")
    var days: Int

    init(days: Int) {
        self.days = days
    }

    init() {}

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

// 实时活动标签筛选：锁屏空间有限，点标签胶囊依次切换「全部 → 无标签 → 各标签」。
// 同样在主 App 的 LiveActivityManager.swift 里实现真正的筛选和更新逻辑。
struct SelectLiveTagIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "切换实时活动标签筛选"
    static var description = IntentDescription("依次切换锁屏实时活动按哪个标签筛选任务")
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "标签")
    var tag: String

    init(tag: String) {
        self.tag = tag
    }

    init() {}

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

// MARK: - API 数据模型

struct TaskItem: Codable, Identifiable {
    let id: String
    let title: String
    let notes: String?
    let dueAt: Double?
    let remindAt: Double?
    let earlyMinutes: Int?
    let repeatMinutes: Int?
    let completed: Bool?
    let completedAt: Double?
    let createdAt: Double?
    let updatedAt: Double?
    var tags: [String]? = nil
}

private func normalizedTaskTags(_ raw: [String]?) -> [String] {
    guard let raw = raw else { return [] }
    var seen = Set<String>()
    var result: [String] = []
    for item in raw {
        let tag = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { continue }
        let key = tag.lowercased()
        if seen.insert(key).inserted {
            result.append(tag)
        }
    }
    return result
}

private func taskMatchesTag(_ task: TaskItem, selectedTag: String?) -> Bool {
    guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return true }
    let tags = normalizedTaskTags(task.tags)
    if selectedTag == TaskTagFilterValue.untagged {
        return tags.isEmpty
    }
    return tags.contains {
        $0.caseInsensitiveCompare(selectedTag) == .orderedSame
    }
}

enum TaskTagFilter {
    static func availableTags(in tasks: [TaskItem]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for task in tasks where task.completed != true {
            for tag in normalizedTaskTags(task.tags) {
                let key = tag.lowercased()
                if seen.insert(key).inserted {
                    result.append(tag)
                }
            }
        }
        return result
    }

    static func effectiveTag(_ selectedTag: String?, availableTags: [String]) -> String? {
        guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return nil }
        if selectedTag == TaskTagFilterValue.untagged { return selectedTag }
        return availableTags.first {
            $0.caseInsensitiveCompare(selectedTag) == .orderedSame
        }
    }
}

private struct TasksResponse: Codable {
    let tasks: [TaskItem]
}

private struct SettingsResponse: Codable {
    let timezoneOffsetMinutes: Int?
}

private struct CachedSnapshot: Codable {
    let tasks: [TaskItem]
    let offsetMinutes: Int
    let savedAt: Double
}

// MARK: - Timeline Entry

struct TaskEntry: TimelineEntry {
    let date: Date
    let tasks: [TaskItem]
    let offsetMinutes: Int
    let isStale: Bool
    let errorMessage: String?
    let fetchedAt: Date?
}

extension TaskEntry {
    static var sample: TaskEntry {
        let now = Date()
        let ms = now.timeIntervalSince1970 * 1000.0
        let hour = 3600.0 * 1000.0
        let minute = 60.0 * 1000.0
        let tasks: [TaskItem] = [
            TaskItem(id: "sample-1", title: "回复客户邮件", notes: nil, dueAt: ms + 45.0 * minute, remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms),
            TaskItem(id: "sample-2", title: "去超市买鸡蛋和牛奶", notes: nil, dueAt: ms + 3.0 * hour, remindAt: ms + 3.0 * hour, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms),
            TaskItem(id: "sample-3", title: "整理今天的会议纪要", notes: nil, dueAt: ms + 5.0 * hour, remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: true, completedAt: ms, createdAt: ms, updatedAt: ms),
            TaskItem(id: "sample-4", title: "预约下周体检", notes: nil, dueAt: nil, remindAt: ms + 2.0 * hour, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms)
        ]
        return TaskEntry(date: now, tasks: tasks, offsetMinutes: 480, isStale: false, errorMessage: nil, fetchedAt: now)
    }

    static var sampleWeek: TaskEntry {
        let now = Date()
        let ms = now.timeIntervalSince1970 * 1000.0
        let offset = 480
        let cal = calendar(for: offset)
        let start = cal.startOfDay(for: now)
        let hour = 3600.0 * 1000.0

        func at(_ dayOffset: Int, _ hourOfDay: Double) -> Double {
            let day = cal.date(byAdding: .day, value: dayOffset, to: start) ?? start.addingTimeInterval(Double(dayOffset) * 86400)
            return day.timeIntervalSince1970 * 1000.0 + hourOfDay * hour
        }

        let tasks: [TaskItem] = [
            TaskItem(id: "sample-w1", title: "整理本周工作计划", notes: nil, dueAt: at(0, 9), remindAt: at(0, 9), earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms, tags: ["工作"]),
            TaskItem(id: "sample-w2", title: "回复客户邮件", notes: nil, dueAt: at(1, 10), remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms, tags: ["工作"]),
            TaskItem(id: "sample-w3", title: "去超市买鸡蛋和牛奶", notes: nil, dueAt: at(2, 18), remindAt: at(2, 18), earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms, tags: ["生活"]),
            TaskItem(id: "sample-w4", title: "确认物料申请规格型号", notes: nil, dueAt: at(3, 12), remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms, tags: ["工作"]),
            TaskItem(id: "sample-w5", title: "预约下周体检", notes: nil, dueAt: at(5, 15), remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: false, completedAt: nil, createdAt: ms, updatedAt: ms, tags: ["生活"]),
            TaskItem(id: "sample-w6", title: "整理今天的会议纪要", notes: nil, dueAt: at(0, 8), remindAt: nil, earlyMinutes: nil, repeatMinutes: nil, completed: true, completedAt: ms, createdAt: ms, updatedAt: ms, tags: ["工作"])
        ]
        return TaskEntry(date: now, tasks: tasks, offsetMinutes: offset, isStale: false, errorMessage: nil, fetchedAt: now)
    }
}

// MARK: - 时间和日期工具

private func calendar(for offsetMinutes: Int) -> Calendar {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: offsetMinutes * 60) ?? .current
    return cal
}

private func dayStartDate(_ date: Date, offsetMinutes: Int) -> Date {
    calendar(for: offsetMinutes).startOfDay(for: date)
}

private func clockText(_ ms: Double, offsetMinutes: Int) -> String {
    let cal = calendar(for: offsetMinutes)
    let comps = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000.0))
    return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
}

private func overdueDateText(_ ms: Double, offsetMinutes: Int) -> String {
    let cal = calendar(for: offsetMinutes)
    let comps = cal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: ms / 1000.0))
    return "逾 \(comps.month ?? 1)/\(comps.day ?? 1)"
}

private func headerDateText(_ date: Date, offsetMinutes: Int) -> String {
    let cal = calendar(for: offsetMinutes)
    let comps = cal.dateComponents([.month, .day, .weekday], from: date)
    let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let idx = max(0, min(6, (comps.weekday ?? 1) - 1))
    return "\(comps.month ?? 1)月\(comps.day ?? 1)日 \(weekdays[idx])"
}

private func shortDateText(_ date: Date, offsetMinutes: Int) -> String {
    let cal = calendar(for: offsetMinutes)
    let comps = cal.dateComponents([.month, .day, .weekday], from: date)
    let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let idx = max(0, min(6, (comps.weekday ?? 1) - 1))
    return "\(comps.month ?? 1)/\(comps.day ?? 1) \(weekdays[idx])"
}

// MARK: - 今日清单筛选（规则与网页端 /api/today 一致）

struct TodayTask: Identifiable {
    let id: String
    let title: String
    let timeLabel: String
    let isOverdue: Bool
    let isCompleted: Bool
}

private func buildTodayTasks(_ tasks: [TaskItem], now: Date, offsetMinutes: Int) -> [TodayTask] {
    let start = dayStartDate(now, offsetMinutes: offsetMinutes)
    let end = start.addingTimeInterval(86400)
    let startMs = start.timeIntervalSince1970 * 1000.0
    let endMs = end.timeIntervalSince1970 * 1000.0

    func inToday(_ ms: Double?) -> Bool {
        guard let ms = ms else { return false }
        if ms <= 0 { return false }
        return ms >= startMs && ms < endMs
    }

    // 1. 未完成且已过期（dueAt 在昨天或更早）
    let active = tasks.filter { $0.completed != true }
    var overdue: [TaskItem] = []
    var overdueIds = Set<String>()
    for task in active {
        if let due = task.dueAt, due > 0, due < startMs {
            overdue.append(task)
            overdueIds.insert(task.id)
        }
    }

    // 2. 未完成，dueAt 或 remindAt 落在今天（按设置里的时区偏移算日界）
    var today: [TaskItem] = []
    for task in active where !overdueIds.contains(task.id) {
        if inToday(task.dueAt) || inToday(task.remindAt) {
            today.append(task)
        }
    }

    // 3. 今天计划内已经完成的（置底展示完成状态）
    var completedToday: [TaskItem] = []
    for task in tasks where task.completed == true {
        if inToday(task.dueAt) || inToday(task.remindAt) {
            completedToday.append(task)
        }
    }

    let createdKey: (TaskItem) -> Double = { $0.createdAt ?? 0 }
    let planKey: (TaskItem) -> Double = { $0.dueAt ?? $0.remindAt ?? Double.greatestFiniteMagnitude }
    let dueKey: (TaskItem) -> Double = { $0.dueAt ?? Double.greatestFiniteMagnitude }

    overdue.sort { a, b in
        let ad = dueKey(a)
        let bd = dueKey(b)
        if ad != bd { return ad < bd }
        return createdKey(a) < createdKey(b)
    }
    today.sort { a, b in
        let ap = planKey(a)
        let bp = planKey(b)
        if ap != bp { return ap < bp }
        return createdKey(a) < createdKey(b)
    }
    completedToday.sort { a, b in
        let ap = planKey(a)
        let bp = planKey(b)
        if ap != bp { return ap < bp }
        return createdKey(a) < createdKey(b)
    }

    func row(for task: TaskItem, overdueFlag: Bool, completedFlag: Bool) -> TodayTask {
        var label = ""
        if overdueFlag, let due = task.dueAt {
            label = overdueDateText(due, offsetMinutes: offsetMinutes)
        } else if let due = task.dueAt, due > 0 {
            label = clockText(due, offsetMinutes: offsetMinutes) + " 截止"
        } else if let remind = task.remindAt, remind > 0 {
            label = clockText(remind, offsetMinutes: offsetMinutes) + " 提醒"
        }
        let trimmed = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return TodayTask(
            id: task.id,
            title: trimmed.isEmpty ? "未命名任务" : trimmed,
            timeLabel: label,
            isOverdue: overdueFlag && !completedFlag,
            isCompleted: completedFlag
        )
    }

    var rows: [TodayTask] = []
    rows.append(contentsOf: overdue.map { row(for: $0, overdueFlag: true, completedFlag: false) })
    rows.append(contentsOf: today.map { row(for: $0, overdueFlag: false, completedFlag: false) })
    rows.append(contentsOf: completedToday.map { row(for: $0, overdueFlag: false, completedFlag: true) })
    return rows
}

struct TodayModel {
    let items: [TodayTask]
    let pendingCount: Int
    let completedCount: Int
    let dateText: String
    let shortDateLabel: String
    let isStale: Bool

    init(entry: TaskEntry) {
        let rows = buildTodayTasks(entry.tasks, now: entry.date, offsetMinutes: entry.offsetMinutes)
        let doneCount = rows.filter { $0.isCompleted }.count
        self.items = rows
        self.completedCount = doneCount
        self.pendingCount = rows.count - doneCount
        self.dateText = headerDateText(entry.date, offsetMinutes: entry.offsetMinutes)
        self.shortDateLabel = shortDateText(entry.date, offsetMinutes: entry.offsetMinutes)
        self.isStale = entry.isStale
    }

    var badgeText: String {
        if items.isEmpty { return "暂无" }
        if pendingCount == 0 { return "全部完成" }
        return "\(pendingCount) 项待办"
    }

    var nextPending: TodayTask? {
        items.first { !$0.isCompleted }
    }
}

// MARK: - 数据加载

enum TaskDataLoader {
    private static let cacheKey = "tm.widget.cache.v1"

    static func loadEntry() async -> TaskEntry {
        do {
            async let tasksRequest = fetchTasks()
            let offset = (try? await fetchOffset()) ?? 480
            let tasks = try await tasksRequest
            saveCache(tasks: tasks, offsetMinutes: offset)
            TaskTagFilterSettings.selected = TaskTagFilter.effectiveTag(
                TaskTagFilterSettings.selected,
                availableTags: TaskTagFilter.availableTags(in: tasks)
            )
            let now = Date()
            return TaskEntry(date: now, tasks: tasks, offsetMinutes: offset, isStale: false, errorMessage: nil, fetchedAt: now)
        } catch {
            if let cached = loadCache() {
                return TaskEntry(
                    date: Date(),
                    tasks: cached.tasks,
                    offsetMinutes: cached.offsetMinutes,
                    isStale: true,
                    errorMessage: nil,
                    fetchedAt: Date(timeIntervalSince1970: cached.savedAt / 1000.0)
                )
            }
            return TaskEntry(date: Date(), tasks: [], offsetMinutes: 480, isStale: true, errorMessage: "暂时连不上任务服务", fetchedAt: nil)
        }
    }

    static func loadCachedEntry() -> TaskEntry? {
        guard let cached = loadCache() else { return nil }
        return TaskEntry(
            date: Date(),
            tasks: cached.tasks,
            offsetMinutes: cached.offsetMinutes,
            isStale: false,
            errorMessage: nil,
            fetchedAt: Date(timeIntervalSince1970: cached.savedAt / 1000.0)
        )
    }

    private static func fetchTasks() async throws -> [TaskItem] {
        let response: TasksResponse = try await fetch("/api/tasks")
        return response.tasks
    }

    private static func fetchOffset() async throws -> Int {
        let response: SettingsResponse = try await fetch("/api/settings")
        return response.timezoneOffsetMinutes ?? 480
    }

    private static func fetch<T: Decodable>(_ path: String) async throws -> T {
        guard let url = URL(string: appBaseURL + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func saveCache(tasks: [TaskItem], offsetMinutes: Int) {
        let snapshot = CachedSnapshot(tasks: tasks, offsetMinutes: offsetMinutes, savedAt: Date().timeIntervalSince1970 * 1000.0)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }

    private static func loadCache() -> CachedSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(CachedSnapshot.self, from: data)
    }
}

// MARK: - Timeline Provider

struct TaskTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> TaskEntry {
        TaskEntry.sample
    }

    func getSnapshot(in context: Context, completion: @escaping (TaskEntry) -> Void) {
        if context.isPreview {
            completion(TaskEntry.sample)
            return
        }
        Task {
            let entry = await TaskDataLoader.loadEntry()
            completion(entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TaskEntry>) -> Void) {
        Task {
            let base = await TaskDataLoader.loadEntry()
            var entries: [TaskEntry] = [base]
            if base.errorMessage == nil {
                let offset = base.offsetMinutes
                let now = Date()
                let nowMs = now.timeIntervalSince1970 * 1000.0
                let start = dayStartDate(now, offsetMinutes: offset)
                let end = start.addingTimeInterval(86400)
                let endMs = end.timeIntervalSince1970 * 1000.0
                var points: [Double] = []
                for task in base.tasks where task.completed != true {
                    if let remind = task.remindAt, remind > nowMs, remind < endMs { points.append(remind) }
                    if let due = task.dueAt, due > nowMs, due < endMs { points.append(due) }
                }
                let unique = Array(Set(points)).sorted().prefix(6)
                for ms in unique {
                    // 到点后 1 秒切一条，用 entry.date 重新判断逾期样式
                    let entryDate = Date(timeIntervalSince1970: ms / 1000.0 + 1.0)
                    entries.append(TaskEntry(date: entryDate, tasks: base.tasks, offsetMinutes: offset, isStale: base.isStale, errorMessage: nil, fetchedAt: base.fetchedAt))
                }
                // 过了零点切一条：日期标题自动变成新的一天，清单等下次刷新再更新
                let nextDay = end.addingTimeInterval(2.0)
                if nextDay > now {
                    entries.append(TaskEntry(date: nextDay, tasks: base.tasks, offsetMinutes: offset, isStale: base.isStale, errorMessage: nil, fetchedAt: base.fetchedAt))
                }
            }
            entries.sort { $0.date < $1.date }
            completion(Timeline(entries: entries, policy: .after(Date(timeIntervalSinceNow: 30 * 60))))
        }
    }
}

// MARK: - 配色

private enum Palette {
    static let text = Color(red: 0.11, green: 0.13, blue: 0.18)
    static let secondary = Color(red: 0.43, green: 0.47, blue: 0.55)
    static let accent = Color(red: 0.29, green: 0.44, blue: 1.0)
    static let accentSoft = Color(red: 0.90, green: 0.94, blue: 1.0)
    static let danger = Color(red: 0.88, green: 0.25, blue: 0.25)
    static let dangerSoft = Color(red: 1.0, green: 0.92, blue: 0.92)
    static let done = Color(red: 0.62, green: 0.66, blue: 0.72)
}

// MARK: - 小组件界面

struct TaskRowView: View {
    let task: TodayTask
    var titleSize: CGFloat = 13.5
    var timeSize: CGFloat = 10.5

    var body: some View {
        HStack(spacing: 7) {
            statusIcon
            Text(task.title)
                .font(.system(size: titleSize, weight: task.isCompleted ? .regular : .semibold))
                .foregroundStyle(task.isCompleted ? Palette.done : Palette.text)
                .strikethrough(task.isCompleted, color: Palette.done)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !task.timeLabel.isEmpty {
                Text(task.timeLabel)
                    .font(.system(size: timeSize, weight: .semibold))
                    .foregroundStyle(timeColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(timeBackground, in: Capsule())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(minHeight: 20)
    }

    @ViewBuilder
    private var statusIcon: some View {
        ZStack {
            if task.isCompleted {
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 16, height: 16)
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .strokeBorder(task.isOverdue ? Palette.danger.opacity(0.75) : Palette.secondary.opacity(0.45), lineWidth: 1.5)
                    .frame(width: 16, height: 16)
            }
        }
        .frame(width: 16, height: 16)
    }

    private var timeColor: Color {
        if task.isOverdue { return Palette.danger }
        if task.isCompleted { return Palette.done }
        return Palette.accent
    }

    private var timeBackground: Color {
        if task.isOverdue { return Palette.dangerSoft }
        if task.isCompleted { return Color.clear }
        return Palette.accentSoft
    }
}

struct WidgetHeaderView: View {
    let model: TodayModel
    var titleSize: CGFloat = 15
    var dateSize: CGFloat = 12

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("今天")
                .font(.system(size: titleSize, weight: .heavy))
                .foregroundStyle(Palette.text)
            Text(model.dateText)
                .font(.system(size: dateSize, weight: .medium))
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            if model.isStale {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.danger)
            }
            Text(model.badgeText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Palette.accentSoft, in: Capsule())
                .lineLimit(1)
        }
    }
}

struct WidgetEmptyView: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 34, height: 34)
                .background(Palette.accentSoft, in: Circle())
            Text("今天没有要做的任务")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Palette.text)
            Text("好好休息，或点开「任务」加一条")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WidgetErrorView: View {
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.secondary)
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.text)
            Text("连上网络后会自动刷新")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SmallWidgetView: View {
    let model: TodayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text("今天")
                    .font(.system(size: 12.5, weight: .heavy))
                    .foregroundStyle(Palette.text)
                Text(model.shortDateLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if model.isStale {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.danger)
                }
            }
            if model.items.isEmpty {
                Spacer(minLength: 0)
                Text("今天没有\n安排")
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(1)
                Text("好好休息 🎉")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                Spacer(minLength: 0)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(model.pendingCount)")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .foregroundStyle(model.pendingCount == 0 ? Palette.accent : Palette.text)
                    Text(model.pendingCount == 0 ? "全部完成" : "项待办")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Spacer(minLength: 0)
                }
                if model.completedCount > 0 {
                    Text("已完成 \(model.completedCount) 项")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 0)
                if let next = model.nextPending {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("下一项")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Palette.secondary)
                        Text(next.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                        if !next.timeLabel.isEmpty {
                            Text(next.timeLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(next.isOverdue ? Palette.danger : Palette.accent)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text("今天的任务都完成啦 🎉")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }
}

struct MediumWidgetView: View {
    let model: TodayModel

    private var visibleTasks: [TodayTask] { Array(model.items.prefix(3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            WidgetHeaderView(model: model)
            if model.items.isEmpty {
                WidgetEmptyView()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(visibleTasks) { task in
                        TaskRowView(task: task)
                    }
                }
                Spacer(minLength: 0)
                if model.items.count > visibleTasks.count {
                    Text("还有 \(model.items.count - visibleTasks.count) 项 · 打开查看全部")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
    }
}

struct LargeWidgetView: View {
    let model: TodayModel

    private var visibleTasks: [TodayTask] { Array(model.items.prefix(8)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderView(model: model, titleSize: 16, dateSize: 12.5)
            if model.items.isEmpty {
                WidgetEmptyView()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visibleTasks) { task in
                        TaskRowView(task: task, titleSize: 14.5, timeSize: 11)
                    }
                }
                Spacer(minLength: 0)
                Text(footerText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
    }

    private var footerText: String {
        let more = max(0, model.items.count - visibleTasks.count)
        if more > 0 { return "还有 \(more) 项 · 打开「任务」查看全部" }
        if model.pendingCount == 0 { return "今天的任务全部完成 🎉" }
        return "共 \(model.items.count) 项 · 点击打开「任务」"
    }
}

struct TaskWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TaskEntry

    var body: some View {
        Group {
            if let error = entry.errorMessage {
                WidgetErrorView(message: error)
            } else {
                content
            }
        }
        .widgetURL(URL(string: "taskreminder://today"))
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [
                    Color(red: 0.965, green: 0.975, blue: 1.0),
                    Color(red: 0.935, green: 0.95, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        let model = TodayModel(entry: entry)
        switch family {
        case .systemSmall:
            SmallWidgetView(model: model)
        case .systemLarge:
            LargeWidgetView(model: model)
        default:
            MediumWidgetView(model: model)
        }
    }
}

// MARK: - 一周任务（今天起 7 天）

private func validTimestamp(_ value: Double?) -> Double? {
    guard let value = value, value > 0 else { return nil }
    return value
}

private func weekdayName(_ weekday: Int) -> String {
    let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    let idx = max(0, min(6, weekday - 1))
    return names[idx]
}

private func monthDayText(_ date: Date, offsetMinutes: Int) -> String {
    let comps = calendar(for: offsetMinutes).dateComponents([.month, .day], from: date)
    return "\(comps.month ?? 1)/\(comps.day ?? 1)"
}

struct WeekTaskRow: Identifiable {
    let id: String
    let title: String
    let dayLabel: String
    let dayDateLabel: String
    let timeLabel: String
    let dayIndex: Int
    let isOverdue: Bool
    let isCompleted: Bool
}

private struct WeekTaskDraft {
    let row: WeekTaskRow
    let sortMs: Double
    let createdMs: Double
}

struct WeekModel {
    let rows: [WeekTaskRow]
    let pendingCount: Int
    let overdueCount: Int
    let dateRangeText: String
    let isStale: Bool
    let range: WeekRangeOption
    let isPickerOpen: Bool
    let selectedTag: String?
    let availableTags: [String]
    let isTagPickerOpen: Bool

    init(
        entry: TaskEntry,
        range: WeekRangeOption = .week,
        pickerOpen: Bool = false,
        selectedTag: String? = nil,
        tagPickerOpen: Bool = false
    ) {
        let offset = entry.offsetMinutes
        let cal = calendar(for: offset)
        let start = dayStartDate(entry.date, offsetMinutes: offset)
        let rangeDays = max(1, range.rawValue)
        let end = cal.date(byAdding: .day, value: rangeDays, to: start) ?? start.addingTimeInterval(Double(rangeDays) * 86400)
        let startMs = start.timeIntervalSince1970 * 1000.0
        let endMs = end.timeIntervalSince1970 * 1000.0

        self.range = range
        self.isPickerOpen = pickerOpen
        let tags = TaskTagFilter.availableTags(in: entry.tasks)
        let effectiveTag = TaskTagFilter.effectiveTag(selectedTag, availableTags: tags)
        self.availableTags = tags
        self.selectedTag = effectiveTag
        self.isTagPickerOpen = tagPickerOpen && !pickerOpen && (!tags.isEmpty || effectiveTag != nil)

        var overdueDrafts: [WeekTaskDraft] = []
        var pendingDrafts: [WeekTaskDraft] = []

        // 桌面小组件只展示未完成任务，已完成任务不再出现在列表或统计里
        for task in entry.tasks where task.completed != true && taskMatchesTag(task, selectedTag: effectiveTag) {
            let due = validTimestamp(task.dueAt)
            let remind = validTimestamp(task.remindAt)
            let created = task.createdAt ?? 0
            let rawTitle = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.isEmpty ? "未命名任务" : rawTitle

            // 已过期且没完成的：单独置顶成「逾期」
            if let due = due, due < startMs {
                let dueDate = Date(timeIntervalSince1970: due / 1000.0)
                let row = WeekTaskRow(
                    id: task.id,
                    title: title,
                    dayLabel: "逾期",
                    dayDateLabel: monthDayText(dueDate, offsetMinutes: offset),
                    timeLabel: clockText(due, offsetMinutes: offset) + " 截止",
                    dayIndex: -1,
                    isOverdue: true,
                    isCompleted: false
                )
                overdueDrafts.append(WeekTaskDraft(row: row, sortMs: due, createdMs: created))
                continue
            }

            // 计划时间：落在窗口内的截止时间优先，其次才是提醒时间
            let dueInside: Bool = {
                guard let due = due else { return false }
                return due >= startMs && due < endMs
            }()
            let remindInside: Bool = {
                guard let remind = remind else { return false }
                return remind >= startMs && remind < endMs
            }()
            guard dueInside || remindInside else { continue }

            let planMs: Double
            let usesDue: Bool
            if dueInside, let due = due {
                planMs = due
                usesDue = true
            } else if let remind = remind {
                planMs = remind
                usesDue = false
            } else {
                continue
            }

            let planDate = Date(timeIntervalSince1970: planMs / 1000.0)
            let dayStart = cal.startOfDay(for: planDate)
            let dayIndex = max(0, min(rangeDays - 1, cal.dateComponents([.day], from: start, to: dayStart).day ?? 0))
            let weekday = cal.dateComponents([.weekday], from: planDate).weekday ?? 1
            let dayLabel: String
            if dayIndex == 0 {
                dayLabel = "今天"
            } else if dayIndex == 1 {
                dayLabel = "明天"
            } else {
                dayLabel = weekdayName(weekday)
            }
            let timeLabel = clockText(planMs, offsetMinutes: offset) + (usesDue ? " 截止" : " 提醒")
            let row = WeekTaskRow(
                id: task.id,
                title: title,
                dayLabel: dayLabel,
                dayDateLabel: monthDayText(planDate, offsetMinutes: offset),
                timeLabel: timeLabel,
                dayIndex: dayIndex,
                isOverdue: false,
                isCompleted: false
            )
            pendingDrafts.append(WeekTaskDraft(row: row, sortMs: planMs, createdMs: created))
        }

        let sortClosure: (WeekTaskDraft, WeekTaskDraft) -> Bool = { a, b in
            if a.sortMs != b.sortMs { return a.sortMs < b.sortMs }
            if a.createdMs != b.createdMs { return a.createdMs < b.createdMs }
            return a.row.id < b.row.id
        }

        let overdueSorted = overdueDrafts.sorted(by: sortClosure)
        let pendingSorted = pendingDrafts.sorted(by: sortClosure)

        self.rows = overdueSorted.map { $0.row } + pendingSorted.map { $0.row }
        self.overdueCount = overdueSorted.count
        self.pendingCount = overdueSorted.count + pendingSorted.count
        if range == .oneDay {
            let weekday = cal.dateComponents([.weekday], from: start).weekday ?? 1
            self.dateRangeText = monthDayText(start, offsetMinutes: offset) + " " + weekdayName(weekday)
        } else {
            let endLast = end.addingTimeInterval(-1)
            self.dateRangeText = monthDayText(start, offsetMinutes: offset) + " – " + monthDayText(endLast, offsetMinutes: offset)
        }
        self.isStale = entry.isStale
    }

    var rangeDays: Int { max(1, range.rawValue) }

    var selectedTagLabel: String {
        guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return "全部" }
        if selectedTag == TaskTagFilterValue.untagged { return "无标签" }
        return "#\(selectedTag)"
    }

    var selectedTagLongLabel: String {
        selectedTag == nil ? "全部标签" : selectedTagLabel
    }

    var emptyTitle: String {
        let rangePrefix = range == .oneDay ? "今天" : "未来 \(rangeDays) 天"
        guard let selectedTag = selectedTag else { return rangePrefix + "没有待办任务" }
        if selectedTag == TaskTagFilterValue.untagged { return rangePrefix + "没有无标签的待办任务" }
        return rangePrefix + "没有「#\(selectedTag)」的待办任务"
    }

    var smallEmptyTitle: String {
        let rangePrefix = range == .oneDay ? "今天" : "\(rangeDays) 天内"
        guard let selectedTag = selectedTag else { return rangePrefix + "\n没待办" }
        if selectedTag == TaskTagFilterValue.untagged { return rangePrefix + "\n没有无标签任务" }
        return rangePrefix + "\n没有 #\(selectedTag)"
    }

    var allDoneText: String {
        range == .oneDay ? "今天的任务都完成啦 🎉" : "这 \(rangeDays) 天的任务都完成啦 🎉"
    }

    var allDoneFooterText: String {
        range == .oneDay ? "今天的任务全部完成 🎉" : "这 \(rangeDays) 天的任务全部完成 🎉"
    }

    var badgeText: String {
        if rows.isEmpty { return "暂无" }
        return "\(pendingCount) 项待办"
    }

    var nextPending: WeekTaskRow? {
        rows.first
    }
}

// MARK: - 一周任务时间线

struct WeekTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> TaskEntry {
        TaskEntry.sampleWeek
    }

    func getSnapshot(in context: Context, completion: @escaping (TaskEntry) -> Void) {
        if context.isPreview || context.family == .accessoryCircular {
            completion(TaskEntry.sampleWeek)
            return
        }
        Task {
            let entry = await TaskDataLoader.loadEntry()
            completion(entry)
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TaskEntry>) -> Void) {
        // 锁屏圆形只显示固定的快速新建入口，不需要拉任务数据或定时刷新。
        if context.family == .accessoryCircular {
            completion(Timeline(entries: [TaskEntry.sampleWeek], policy: .never))
            return
        }
        // 点小组件里的时间标题或时间范围按钮时，先用本地缓存同步返回一条时间线，
        // 让界面立刻响应；下一次 timeline 刷新再走网络核对数据。
        if WeekRangeSettings.shouldUseCachedEntry,
           let cached = TaskDataLoader.loadCachedEntry() {
            completion(makeTimeline(from: cached, refreshAfter: 60))
            return
        }
        Task {
            let base = await TaskDataLoader.loadEntry()
            completion(makeTimeline(from: base, refreshAfter: 30 * 60))
        }
    }

    private func makeTimeline(from base: TaskEntry, refreshAfter: TimeInterval) -> Timeline<TaskEntry> {
        var entries: [TaskEntry] = [base]
        if base.errorMessage == nil {
            let offset = base.offsetMinutes
            let cal = calendar(for: offset)
            let now = Date()
            let nowMs = now.timeIntervalSince1970 * 1000.0
            let start = dayStartDate(now, offsetMinutes: offset)
            let rangeDays = WeekRangeSettings.selectedDays
            let end = cal.date(byAdding: .day, value: rangeDays, to: start) ?? start.addingTimeInterval(Double(rangeDays) * 86400)
            let endMs = end.timeIntervalSince1970 * 1000.0
            var points: [Double] = []
            for task in base.tasks where task.completed != true {
                if let remind = task.remindAt, remind > nowMs, remind < endMs { points.append(remind) }
                if let due = task.dueAt, due > nowMs, due < endMs { points.append(due) }
            }
            let unique = Array(Set(points)).sorted().prefix(10)
            for ms in unique {
                let entryDate = Date(timeIntervalSince1970: ms / 1000.0 + 1.0)
                entries.append(TaskEntry(date: entryDate, tasks: base.tasks, offsetMinutes: offset, isStale: base.isStale, errorMessage: nil, fetchedAt: base.fetchedAt))
            }
            // 每天零点切一条，让「今天/明天」和时间窗口跟着日期往后滚
            for dayOffset in 1...max(1, rangeDays) {
                if let midnight = cal.date(byAdding: .day, value: dayOffset, to: start) {
                    let entryDate = midnight.addingTimeInterval(2.0)
                    if entryDate > now {
                        entries.append(TaskEntry(date: entryDate, tasks: base.tasks, offsetMinutes: offset, isStale: base.isStale, errorMessage: nil, fetchedAt: base.fetchedAt))
                    }
                }
            }
        }
        entries.sort { $0.date < $1.date }
        return Timeline(entries: entries, policy: .after(Date(timeIntervalSinceNow: refreshAfter)))
    }
}

// MARK: - 一周任务界面

struct WeekHeaderView: View {
    let model: WeekModel
    var titleSize: CGFloat = 15
    var dateSize: CGFloat = 12

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Button(intent: ToggleWeekRangePickerIntent()) {
                HStack(spacing: 3) {
                    Text(model.range.title)
                        .font(.system(size: titleSize, weight: .heavy))
                        .foregroundStyle(Palette.text)
                    Image(systemName: model.isPickerOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: max(8, titleSize * 0.62), weight: .bold))
                        .foregroundStyle(Palette.secondary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换时间范围，当前\(model.range.title)")

            Text(model.dateRangeText)
                .font(.system(size: dateSize, weight: .medium))
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Spacer(minLength: 2)
            WeekTagFilterButton(model: model)
            if model.isStale {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.danger)
            }
            Text(model.badgeText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Palette.accentSoft, in: Capsule())
                .lineLimit(1)
        }
    }
}

struct WeekTagFilterButton: View {
    let model: WeekModel
    var compact: Bool = false

    var body: some View {
        if !model.availableTags.isEmpty || model.selectedTag != nil {
            Button(intent: ToggleWeekTagPickerIntent()) {
                HStack(spacing: 2) {
                    Text(model.selectedTagLabel)
                        .font(.system(size: compact ? 9.5 : 10, weight: .semibold))
                        .foregroundStyle(model.selectedTag == nil ? Palette.secondary : Palette.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(maxWidth: compact ? 42 : 68, alignment: .leading)
                    Image(systemName: model.isTagPickerOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: compact ? 6.5 : 7.5, weight: .bold))
                        .foregroundStyle(model.selectedTag == nil ? Palette.secondary : Palette.accent)
                }
                .padding(.horizontal, compact ? 4.5 : 6)
                .padding(.vertical, compact ? 1.5 : 2.5)
                .background(
                    model.selectedTag == nil ? Color.white.opacity(0.72) : Palette.accentSoft,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        model.selectedTag == nil ? Palette.secondary.opacity(0.22) : Palette.accent.opacity(0.35),
                        lineWidth: 1
                    )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("按标签筛选，当前\(model.selectedTagLongLabel)")
        }
    }
}

struct WeekTagPickerView: View {
    let availableTags: [String]
    let selectedTag: String?
    var compact: Bool = false

    private var options: [(value: String, title: String)] {
        let maxTags = compact ? 6 : 10
        var result: [(value: String, title: String)] = [
            ("", "全部"),
            (TaskTagFilterValue.untagged, "无标签")
        ]
        for tag in availableTags.prefix(maxTags) {
            result.append((tag, "#\(tag)"))
        }
        return result
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: compact ? 48 : 58), spacing: 5, alignment: .leading)]
    }

    private func isSelected(_ value: String) -> Bool {
        if value.isEmpty { return selectedTag == nil }
        guard let selectedTag = selectedTag else { return false }
        return selectedTag.caseInsensitiveCompare(value) == .orderedSame
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 5) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let chosen = isSelected(option.value)
                Button(intent: SelectWeekTagIntent(tag: option.value)) {
                    Text(option.title)
                        .font(.system(size: compact ? 10 : 11.5, weight: .semibold))
                        .foregroundStyle(chosen ? Color.white : Palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 4)
                        .padding(.vertical, compact ? 4 : 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(chosen ? Palette.accent : Color.white.opacity(0.78))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(chosen ? Color.clear : Palette.secondary.opacity(0.22), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.value.isEmpty ? "全部标签" : (option.value == TaskTagFilterValue.untagged ? "无标签" : "标签\(option.title)"))
            }
        }
    }
}

struct WeekRangePickerView: View {
    let selected: WeekRangeOption
    var compact: Bool = false

    var body: some View {
        if compact {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 5),
                    GridItem(.flexible(), spacing: 5)
                ],
                spacing: 5
            ) {
                ForEach(WeekRangeOption.allCases, id: \.rawValue) { option in
                    rangeButton(option, fontSize: 11, verticalPadding: 4.5)
                }
            }
        } else {
            HStack(spacing: 6) {
                ForEach(WeekRangeOption.allCases, id: \.rawValue) { option in
                    rangeButton(option, fontSize: 12, verticalPadding: 5)
                }
            }
        }
    }

    private func rangeButton(_ option: WeekRangeOption, fontSize: CGFloat, verticalPadding: CGFloat) -> some View {
        Button(intent: SelectWeekRangeIntent(days: option.rawValue)) {
            Text(option.title)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(option == selected ? Color.white : Palette.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, verticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(option == selected ? Palette.accent : Color.white.opacity(0.78))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(option == selected ? Color.clear : Palette.secondary.opacity(0.22), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示\(option.title)")
    }
}

struct WeekTaskRowView: View {
    let task: WeekTaskRow
    var titleSize: CGFloat = 13.5
    var timeSize: CGFloat = 10.5

    var body: some View {
        HStack(spacing: 6) {
            statusIcon
            VStack(alignment: .leading, spacing: 0) {
                Text(task.dayLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(dayColor)
                    .lineLimit(1)
                Text(task.dayDateLabel)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
            .frame(width: 36, alignment: .leading)
            Text(task.title)
                .font(.system(size: titleSize, weight: task.isCompleted ? .regular : .semibold))
                .foregroundStyle(task.isCompleted ? Palette.done : Palette.text)
                .strikethrough(task.isCompleted, color: Palette.done)
                .lineLimit(1)
            Spacer(minLength: 2)
            if !task.timeLabel.isEmpty {
                Text(task.timeLabel)
                    .font(.system(size: timeSize, weight: .semibold))
                    .foregroundStyle(timeColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(timeBackground, in: Capsule())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private var statusIcon: some View {
        ZStack {
            if task.isCompleted {
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 15, height: 15)
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(.white)
            } else {
                Circle()
                    .strokeBorder(task.isOverdue ? Palette.danger.opacity(0.75) : Palette.secondary.opacity(0.45), lineWidth: 1.5)
                    .frame(width: 15, height: 15)
            }
        }
        .frame(width: 15, height: 15)
    }

    private var dayColor: Color {
        if task.isCompleted { return Palette.done }
        if task.isOverdue { return Palette.danger }
        if task.dayLabel == "今天" { return Palette.accent }
        return Palette.secondary
    }

    private var timeColor: Color {
        if task.isOverdue { return Palette.danger }
        if task.isCompleted { return Palette.done }
        return Palette.accent
    }

    private var timeBackground: Color {
        if task.isOverdue { return Palette.dangerSoft }
        if task.isCompleted { return Color.clear }
        return Palette.accentSoft
    }
}

struct WeekEmptyView: View {
    let rangeDays: Int
    var filterTag: String? = nil

    private var filterLabel: String? {
        guard let filterTag = filterTag, !filterTag.isEmpty else { return nil }
        return filterTag == TaskTagFilterValue.untagged ? "无标签" : "#\(filterTag)"
    }

    private var title: String {
        if let filterLabel = filterLabel {
            return rangeDays == 1 ? "今天没有「\(filterLabel)」的待办任务" : "未来 \(rangeDays) 天没有「\(filterLabel)」的待办任务"
        }
        return rangeDays == 1 ? "今天没有待办任务" : "未来 \(rangeDays) 天没有待办任务"
    }

    private var subtitle: String {
        filterLabel == nil ? "好好休息，或点开「任务」加一条" : "换个筛选，或点开「任务」加一条"
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: filterLabel == nil ? "calendar" : "tag")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .frame(width: 34, height: 34)
                .background(Palette.accentSoft, in: Circle())
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WeekSmallWidgetView: View {
    let model: WeekModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Button(intent: ToggleWeekRangePickerIntent()) {
                    HStack(spacing: 2) {
                        Text(model.range.title)
                            .font(.system(size: 12.5, weight: .heavy))
                            .foregroundStyle(Palette.text)
                        Image(systemName: model.isPickerOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Palette.secondary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换时间范围，当前\(model.range.title)")

                Text(model.dateRangeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Spacer(minLength: 0)
                WeekTagFilterButton(model: model, compact: true)
                if model.isStale {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.danger)
                }
            }
            if model.isPickerOpen {
                WeekRangePickerView(selected: model.range, compact: true)
                Spacer(minLength: 0)
                Text("选一个时间范围")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            } else if model.isTagPickerOpen {
                WeekTagPickerView(availableTags: model.availableTags, selectedTag: model.selectedTag, compact: true)
                Spacer(minLength: 0)
                Text(model.selectedTag == nil ? "选一个标签筛选" : "当前筛选：\(model.selectedTagLabel)")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if model.rows.isEmpty {
                Spacer(minLength: 0)
                Text(model.smallEmptyTitle)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(Palette.text)
                    .lineSpacing(1)
                Text(model.selectedTag == nil ? "好好休息 🎉" : "换个筛选看看")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                Spacer(minLength: 0)
            } else {
                if model.pendingCount == 0 {
                    Text("全部完成")
                        .font(.system(size: 23, weight: .heavy))
                        .foregroundStyle(Palette.accent)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text("\(model.pendingCount)")
                            .font(.system(size: 32, weight: .heavy, design: .rounded))
                            .foregroundStyle(Palette.text)
                        Text("项待办")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Palette.text)
                        Spacer(minLength: 0)
                    }
                }
                Spacer(minLength: 0)
                if let next = model.nextPending {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(next.dayLabel == "逾期" ? "待处理" : "下一项")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(next.isOverdue ? Palette.danger : Palette.secondary)
                        Text(next.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                        if !next.timeLabel.isEmpty {
                            Text("\(next.dayLabel) \(next.dayDateLabel) · \(next.timeLabel)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(next.isOverdue ? Palette.danger : Palette.accent)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                } else {
                    Text(model.allDoneText)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }
}

struct WeekMediumWidgetView: View {
    let model: WeekModel

    private var visibleTasks: [WeekTaskRow] { Array(model.rows.prefix(3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            WeekHeaderView(model: model)
            if model.isPickerOpen {
                WeekRangePickerView(selected: model.range)
                Spacer(minLength: 0)
                Text("选一个时间范围 · 当前：\(model.range.title) \(model.dateRangeText)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if model.isTagPickerOpen {
                WeekTagPickerView(availableTags: model.availableTags, selectedTag: model.selectedTag)
                Spacer(minLength: 0)
                Text("选一个标签筛选 · 当前：\(model.selectedTagLongLabel)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else if model.rows.isEmpty {
                WeekEmptyView(rangeDays: model.rangeDays, filterTag: model.selectedTag)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(visibleTasks) { task in
                        WeekTaskRowView(task: task)
                    }
                }
                Spacer(minLength: 0)
                if model.rows.count > visibleTasks.count {
                    Text("还有 \(model.rows.count - visibleTasks.count) 项 · 打开查看全部")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                } else if model.selectedTag != nil {
                    Text("\(model.selectedTagLongLabel) · 共 \(model.rows.count) 项")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
    }
}

struct WeekLargeWidgetView: View {
    let model: WeekModel

    private var visibleTasks: [WeekTaskRow] { Array(model.rows.prefix(8)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WeekHeaderView(model: model, titleSize: 16, dateSize: 12.5)
            if model.isPickerOpen {
                WeekRangePickerView(selected: model.range)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text("选一个时间范围")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Text("当前显示：\(model.range.title) · \(model.dateRangeText)，点一下上面的选项立刻切换")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                }
            } else if model.isTagPickerOpen {
                WeekTagPickerView(availableTags: model.availableTags, selectedTag: model.selectedTag)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text("按标签筛选任务")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Text("当前：\(model.selectedTagLongLabel) · 点一下上面的选项立刻切换，选「全部」显示所有任务")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                }
            } else if model.rows.isEmpty {
                WeekEmptyView(rangeDays: model.rangeDays, filterTag: model.selectedTag)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visibleTasks) { task in
                        WeekTaskRowView(task: task, titleSize: 14, timeSize: 11)
                    }
                }
                Spacer(minLength: 0)
                Text(footerText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
    }

    private var footerText: String {
        let tagPrefix = model.selectedTag != nil ? "\(model.selectedTagLabel) · " : ""
        let more = max(0, model.rows.count - visibleTasks.count)
        if more > 0 { return tagPrefix + "还有 \(more) 项 · 点击打开「任务」查看全部" }
        if model.overdueCount > 0 { return tagPrefix + "共 \(model.rows.count) 项 · 含逾期 \(model.overdueCount) 项 · 点击打开「任务」" }
        if model.rangeDays == 1 { return tagPrefix + "共 \(model.rows.count) 项 · 今天 · 点击打开「任务」" }
        return tagPrefix + "共 \(model.rows.count) 项 · 今天起 \(model.rangeDays) 天 · 点击打开「任务」"
    }
}

struct TaskWeekEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TaskEntry

    var body: some View {
        Group {
            if let error = entry.errorMessage {
                WidgetErrorView(message: error)
            } else {
                content
            }
        }
        .widgetURL(URL(string: "taskreminder://week"))
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [
                    Color(red: 0.965, green: 0.975, blue: 1.0),
                    Color(red: 0.935, green: 0.95, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        let model = WeekModel(
            entry: entry,
            range: WeekRangeSettings.selected,
            pickerOpen: WeekRangeSettings.isPickerOpen,
            selectedTag: TaskTagFilterSettings.selected,
            tagPickerOpen: TaskTagFilterSettings.isPickerOpen
        )
        switch family {
        case .systemSmall:
            WeekSmallWidgetView(model: model)
        case .systemLarge:
            WeekLargeWidgetView(model: model)
        default:
            WeekMediumWidgetView(model: model)
        }
    }
}

// MARK: - 锁屏快速新建任务

// 和主 App 桌面图标同款的蓝紫渐变圆角方块 + 白色圆环标志，
// 中间改成加号，让锁屏入口既能认出是「任务」，又能一眼看出是新建。
struct QuickAddPlusShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let arm = min(rect.width, rect.height) / 2
        path.move(to: CGPoint(x: center.x, y: center.y - arm))
        path.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        path.move(to: CGPoint(x: center.x - arm, y: center.y))
        path.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        return path
    }
}

struct QuickAddBrandIcon: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 79.0 / 255.0, green: 146.0 / 255.0, blue: 1.0),
                                Color(red: 91.0 / 255.0, green: 92.0 / 255.0, blue: 215.0 / 255.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Circle()
                    .strokeBorder(Color.white, lineWidth: side * 0.095)
                    .padding(side * 0.155)
                QuickAddPlusShape()
                    .stroke(Color.white, style: StrokeStyle(lineWidth: side * 0.055, lineCap: .round))
                    .frame(width: side * 0.34, height: side * 0.34)
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct QuickAddWidgetView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .containerBackground(for: .widget) {
                switch family {
                case .accessoryCircular:
                    AccessoryWidgetBackground()
                default:
                    Color.clear
                }
            }
            // widgetURL 必须挂在最外层，保证点整个小组件都能直接拉起 App
            .widgetURL(URL(string: "taskreminder://quick-add"))
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .accessoryCircular:
            QuickAddBrandIcon()
                .padding(3)
        case .accessoryRectangular:
            HStack(spacing: 8) {
                QuickAddBrandIcon()
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text("新建任务")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("点一下，打开 App 直接说")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.82))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        default:
            EmptyView()
        }
    }
}

// 复用现有的 TaskWeekWidget kind：桌面尺寸显示一周任务，锁屏圆形显示快速新建入口。
// 锁屏任务清单改由实时活动展示，不再提供锁屏矩形任务列表小组件。
struct TaskWeekOrQuickAddEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TaskEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            QuickAddWidgetView()
        default:
            TaskWeekEntryView(entry: entry)
        }
    }
}

@main
struct TaskWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TaskWeekWidget()
        TaskLiveActivityWidget()
    }
}

struct TaskTodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetKindName, provider: TaskTimelineProvider()) { entry in
            TaskWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("今日任务")
        .description("显示今天的任务清单、截止时间和完成状态")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

struct TaskWeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: weekWidgetKindName, provider: WeekTimelineProvider()) { entry in
            TaskWeekOrQuickAddEntryView(entry: entry)
        }
        .configurationDisplayName("任务")
        .description("桌面显示一周任务；锁屏圆形快速新建任务")
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge,
            .accessoryCircular
        ])
        .contentMarginsDisabled()
    }
}

// MARK: - 锁屏实时活动

private enum ActivityPalette {
    static let background = Color(red: 0.055, green: 0.075, blue: 0.16)
    static let accent = Color(red: 0.43, green: 0.69, blue: 1.0)
    static let warn = Color(red: 1.0, green: 0.64, blue: 0.36)
}

struct TaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskActivityAttributes.self) { context in
            TaskLiveActivityLockScreenView(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 4) {
                        Image(systemName: "checklist")
                        Text("任务")
                        if let tagText = context.state.selectedTagBadgeText {
                            Text(tagText)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ActivityPalette.accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.currentTotalCount) 项待办")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        if context.state.currentRows.isEmpty {
                            Text(context.state.selectedTag != nil ? "暂无「\(context.state.selectedTagLabel)」的待办任务" : "暂无待办任务")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.82))
                        } else {
                            ForEach(Array(context.state.currentRows.prefix(2))) { row in
                                HStack(spacing: 5) {
                                    Text(row.timeLabel)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(row.isOverdue ? ActivityPalette.warn : ActivityPalette.accent)
                                        .frame(width: 54, alignment: .leading)
                                        .lineLimit(1)
                                    Text(row.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "checklist")
                    .foregroundStyle(ActivityPalette.accent)
            } compactTrailing: {
                Text("\(context.state.currentTotalCount)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ActivityPalette.accent)
            } minimal: {
                Image(systemName: "checklist")
                    .foregroundStyle(ActivityPalette.accent)
            }
        }
    }
}

struct TaskLiveActivityLockScreenView: View {
    let state: TaskActivityAttributes.ContentState
    let isStale: Bool

    private var visibleRows: [TaskActivityRow] {
        Array(state.currentRows.prefix(8))
    }

    private var hiddenCount: Int {
        max(0, state.currentTotalCount - visibleRows.count)
    }

    private var statsText: String {
        var text = "逾期\(state.currentOverdueCount)·完成\(state.completedCount)"
        if hiddenCount > 0 {
            text += "·还有\(hiddenCount)项"
        }
        return text
    }

    private var emptyText: String {
        if state.selectedTag != nil {
            return state.selectedRange == .today ? "今天没有「\(state.selectedTagLabel)」的任务" : "一周内没有「\(state.selectedTagLabel)」的待办任务"
        }
        return state.selectedRange == .today ? "今天没有要做的任务" : "一周内没有待办任务"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1.5) {
            header
            if visibleRows.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 0.3) {
                    ForEach(visibleRows) { row in
                        TaskActivityRowView(row: row)
                    }
                }
                .padding(.top, 0.5)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .foregroundStyle(.white)
        .activityBackgroundTint(ActivityPalette.background)
        .activitySystemActionForegroundColor(.white)
        .widgetURL(URL(string: "taskreminder://today"))
    }

    // 锁屏高度上限 160pt：把范围切换、标签筛选、汇总并进标题行，尽量把高度留给任务列表
    private var header: some View {
        HStack(spacing: 2) {
            QuickAddBrandIcon()
                .frame(width: 16, height: 16)
            liveRangeToggle
            liveTagFilterButton
            Text("待办 \(state.currentTotalCount)")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(ActivityPalette.accent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Text(statsText)
                .font(.system(size: 9.3, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
            Spacer(minLength: 1)
            if isStale {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ActivityPalette.warn)
            }
            Text("更新 \(clockText(state.generatedAt.timeIntervalSince1970 * 1000.0, offsetMinutes: state.offsetMinutes))")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            quickAddLink
        }
    }

    private var nextTagForCycle: String {
        let tags = state.tagOptions
        let options: [String?] = [nil, TaskTagFilterValue.untagged] + tags.map { Optional($0) }
        let current = state.selectedTag
        let currentIndex = options.firstIndex { option in
            switch (option, current) {
            case (nil, nil):
                return true
            case let (lhs?, rhs?):
                return lhs.caseInsensitiveCompare(rhs) == .orderedSame
            default:
                return false
            }
        } ?? options.count - 1
        return options[(currentIndex + 1) % options.count] ?? ""
    }

    private var nextTagLabel: String {
        let next = nextTagForCycle
        if next.isEmpty { return "全部" }
        if next == TaskTagFilterValue.untagged { return "无标签" }
        return "#\(next)"
    }

    @ViewBuilder
    private var liveTagFilterButton: some View {
        if !state.tagOptions.isEmpty || state.selectedTag != nil {
            Button(intent: SelectLiveTagIntent(tag: nextTagForCycle)) {
                HStack(spacing: 1.5) {
                    Text(state.selectedTagLabel)
                        .font(.system(size: 9.2, weight: .bold))
                        .foregroundStyle(state.selectedTag == nil ? Color.white.opacity(0.78) : ActivityPalette.background)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(maxWidth: 40, alignment: .leading)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 6.8, weight: .bold))
                        .foregroundStyle(state.selectedTag == nil ? Color.white.opacity(0.55) : ActivityPalette.background.opacity(0.72))
                }
                .padding(.horizontal, 4.5)
                .padding(.vertical, 2.5)
                .background(
                    state.selectedTag == nil ? Color.white.opacity(0.10) : ActivityPalette.accent,
                    in: Capsule()
                )
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("切换标签筛选，当前\(state.selectedTagLabel)，点按切换到\(nextTagLabel)")
        }
    }

    // 实时活动内的「今天 / 一周」切换：点按只改展示范围，不打开 App。
    private var liveRangeToggle: some View {
        HStack(spacing: 0) {
            liveRangeButton(.today)
            liveRangeButton(.week)
        }
        .padding(1)
        .background(Color.white.opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func liveRangeButton(_ option: TaskLiveActivityRange) -> some View {
        let selected = state.selectedRange == option
        return Button(intent: SelectLiveRangeIntent(days: option.rawValue)) {
            Text(option.title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(selected ? ActivityPalette.background : Color.white.opacity(0.72))
                .padding(.horizontal, 4.5)
                .padding(.vertical, 2.5)
                .background(selected ? ActivityPalette.accent : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(selected ? "\(option.title)，已选中" : "切换到\(option.title)")
    }

    // 实时活动里的「添加任务」入口：点按后直接拉起 App 的原生快速输入页（与锁屏快速新建小组件一致）
    private var quickAddLink: some View {
        Link(destination: URL(string: "taskreminder://quick-add")!) {
            HStack(spacing: 2) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .heavy))
                Text("添加任务")
                    .font(.system(size: 10.5, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(ActivityPalette.background)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 3.5)
            .background(ActivityPalette.accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("添加任务")
    }

    private var emptyState: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ActivityPalette.accent)
            Text(emptyText)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 15)
    }
}

private struct TaskActivityRowView: View {
    let row: TaskActivityRow

    var body: some View {
        HStack(spacing: 4.5) {
            Image(systemName: "circle")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(row.isOverdue ? ActivityPalette.warn : Color.white.opacity(0.82))
                .frame(width: 8)
            Text(row.timeLabel)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(row.isOverdue ? ActivityPalette.warn : Color.white.opacity(0.62))
                .frame(width: 56, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(row.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 14.3)
    }
}