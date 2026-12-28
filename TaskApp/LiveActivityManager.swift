import Foundation
import ActivityKit
import AppIntents

/// 任务实时活动：锁屏上展示任务汇总和待办列表；在 App 打开、回到前台、网页变更和后台刷新时更新。
@MainActor
final class TaskLiveActivityManager {
    static let shared = TaskLiveActivityManager()

    private let baseURL = "https://tasks.suixietai.dpdns.org"
    private let session: URLSession
    private let cacheKey = TaskLiveActivityRange.cacheKey
    private let snapshotKey = "tm.live.tasks.v1"
    private var lastSyncAt: Date = .distantPast
    private var debounceTask: Task<Void, Never>?
    private var isSyncing = false

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        session = URLSession(configuration: cfg)
    }

    // MARK: - 数据模型

    private struct TasksResponse: Decodable {
        let tasks: [LiveTaskItem]
    }

    private struct SettingsResponse: Decodable {
        let timezoneOffsetMinutes: Int?
    }

    private struct LiveTaskItem: Codable {
        let id: String
        let title: String?
        let notes: String?
        let dueAt: Double?
        let remindAt: Double?
        let completed: Bool?
        let completedAt: Double?
        let createdAt: Double?
        let updatedAt: Double?
        let tags: [String]?
    }

    private struct LiveTaskSnapshot: Codable {
        let tasks: [LiveTaskItem]
        let offsetMinutes: Int
        let savedAt: Double
    }

    private struct RowDraft {
        let row: TaskActivityRow
        let planMs: Double
        let createdMs: Double
        let isInTodayScope: Bool
        let isInWeekScope: Bool
    }

    // MARK: - 同步入口

    /// 网页里每次改任务、刷新列表后调用；1.2 秒防抖，避免连续请求。
    func scheduleSync(delay: TimeInterval = 1.2) {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.syncFromServer(force: true)
        }
    }

    @discardableResult
    func syncFromServer(force: Bool = false) async -> Bool {
        let now = Date()
        if !force, now.timeIntervalSince(lastSyncAt) < 20 { return true }
        if isSyncing { return true }
        isSyncing = true
        defer { isSyncing = false }

        do {
            let tasksResponse: TasksResponse = try await fetch("/api/tasks")
            let settingsResponse: SettingsResponse = try await fetch("/api/settings")
            let offset = settingsResponse.timezoneOffsetMinutes ?? currentOffsetMinutes()
            saveTaskSnapshot(tasks: tasksResponse.tasks, offsetMinutes: offset)
            let state = Self.makeState(
                tasks: tasksResponse.tasks,
                offsetMinutes: offset,
                now: Date(),
                isStale: false,
                selectedRangeDays: TaskLiveActivityRange.selectedDays,
                selectedTag: TaskLiveActivityTagSettings.selectedTag
            )
            TaskLiveActivityTagSettings.selectedTag = state.selectedTag
            if let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: cacheKey)
            }
            lastSyncAt = Date()
            await apply(state)
            return true
        } catch {
            let snapshotState = loadTaskSnapshot().map { snapshot in
                Self.makeState(
                    tasks: snapshot.tasks,
                    offsetMinutes: snapshot.offsetMinutes,
                    now: Date(),
                    isStale: true,
                    selectedRangeDays: TaskLiveActivityRange.selectedDays,
                    selectedTag: TaskLiveActivityTagSettings.selectedTag
                )
            }
            if let state = snapshotState {
                TaskLiveActivityTagSettings.selectedTag = state.selectedTag
                await apply(state)
            } else if var cached = loadCachedState() {
                cached.isStale = true
                cached.selectedRangeDays = TaskLiveActivityRange.selectedDays
                await apply(cached)
            }
            return false
        }
    }

    private func fetch<T: Decodable>(_ path: String) async throws -> T {
        guard let url = URL(string: baseURL + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func loadCachedState() -> TaskActivityAttributes.ContentState? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else { return nil }
        return try? JSONDecoder().decode(TaskActivityAttributes.ContentState.self, from: data)
    }

    private func saveTaskSnapshot(tasks: [LiveTaskItem], offsetMinutes: Int) {
        let snapshot = LiveTaskSnapshot(
            tasks: tasks,
            offsetMinutes: offsetMinutes,
            savedAt: Date().timeIntervalSince1970 * 1000.0
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: snapshotKey)
        }
    }

    private func loadTaskSnapshot() -> LiveTaskSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(LiveTaskSnapshot.self, from: data)
    }

    // MARK: - 启动 / 更新实时活动

    private func apply(_ rawState: TaskActivityAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // 以主 App 里保存的当前选择为准，避免网络请求返回时覆盖用户刚切换的范围或标签。
        var state = rawState
        state.selectedRangeDays = TaskLiveActivityRange.selectedDays
        let latestTag = TaskLiveActivityTagSettings.selectedTag
        if let snapshot = loadTaskSnapshot(),
           state.availableTags == nil || state.selectedTag != latestTag {
            state = Self.makeState(
                tasks: snapshot.tasks,
                offsetMinutes: snapshot.offsetMinutes,
                now: Date(),
                isStale: state.isStale,
                selectedRangeDays: state.selectedRangeDays,
                selectedTag: latestTag
            )
            TaskLiveActivityTagSettings.selectedTag = state.selectedTag
        }
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60))
        // 只复用仍然 active 的活动；App 升级/重装后系统可能留下 ended 的旧活动，
        // 若把它当成“已存在”去 update，会导致新版本首次启动时没有可显示的实时活动。
        let existing = Activity<TaskActivityAttributes>.activities.filter { $0.activityState == .active }

        if existing.isEmpty {
            do {
                _ = try Activity<TaskActivityAttributes>.request(
                    attributes: TaskActivityAttributes(),
                    content: content,
                    pushType: nil
                )
            } catch {
                // 用户关闭了实时活动或系统暂不允许；下次同步再试
            }
            return
        }

        var didUpdate = false
        for activity in existing {
            if !didUpdate {
                didUpdate = true
                await activity.update(content)
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // MARK: - 状态构建

    private static func makeState(
        tasks: [LiveTaskItem],
        offsetMinutes: Int,
        now: Date,
        isStale: Bool,
        selectedRangeDays: Int,
        selectedTag: String?
    ) -> TaskActivityAttributes.ContentState {
        let availableTags = Self.availableTags(in: tasks)
        let effectiveTag = Self.effectiveTag(selectedTag, availableTags: availableTags)
        let cal = calendar(for: offsetMinutes)
        let startOfToday = cal.startOfDay(for: now)
        let startMs = startOfToday.timeIntervalSince1970 * 1000
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86400)
        let endOfWeek = cal.date(byAdding: .day, value: 7, to: startOfToday) ?? startOfToday.addingTimeInterval(7 * 86400)
        let endOfWeekMs = endOfWeek.timeIntervalSince1970 * 1000

        var drafts: [RowDraft] = []
        var completedCount = 0

        for task in tasks {
            guard Self.taskMatchesTag(task, selectedTag: effectiveTag) else { continue }
            if task.completed == true {
                completedCount += 1
                continue
            }

            let due = validTimestamp(task.dueAt)
            let remind = validTimestamp(task.remindAt)
            let planMs: Double
            if let due = due {
                planMs = due
            } else if let remind = remind {
                planMs = remind
            } else {
                planMs = Double.greatestFiniteMagnitude
            }

            let scheduled = planMs.isFinite
            let planDate = scheduled ? Date(timeIntervalSince1970: planMs / 1000) : now
            let dayStart = scheduled ? cal.startOfDay(for: planDate) : startOfToday
            let dayDiff = scheduled ? (cal.dateComponents([.day], from: startOfToday, to: dayStart).day ?? 0) : 9999
            let isOverdue = scheduled && planMs < startMs
            // 今天范围 = 已逾期 + 今天到期；一周范围 = 已逾期 + 今天起未来 7 天内。
            let isInTodayScope = scheduled && planMs < endOfToday.timeIntervalSince1970 * 1000
            let isInWeekScope = scheduled && planMs < endOfWeekMs

            let timeLabel: String
            if !scheduled {
                timeLabel = "未排期"
            } else if isOverdue {
                timeLabel = "逾 " + monthDayText(planDate, calendar: cal)
            } else if dayDiff == 0 {
                timeLabel = "今天 " + clockText(planDate, calendar: cal)
            } else if dayDiff == 1 {
                timeLabel = "明天 " + clockText(planDate, calendar: cal)
            } else {
                timeLabel = monthDayText(planDate, calendar: cal) + " " + clockText(planDate, calendar: cal)
            }

            let row = TaskActivityRow(
                id: task.id,
                title: cleanTitle(task.title),
                timeLabel: timeLabel,
                isOverdue: isOverdue,
                isCompleted: false,
                planAt: scheduled ? planMs : nil
            )
            drafts.append(RowDraft(
                row: row,
                planMs: planMs,
                createdMs: task.createdAt ?? 0,
                isInTodayScope: isInTodayScope,
                isInWeekScope: isInWeekScope
            ))
        }

        drafts.sort { a, b in
            if a.planMs != b.planMs { return a.planMs < b.planMs }
            if a.createdMs != b.createdMs { return a.createdMs < b.createdMs }
            return a.row.id < b.row.id
        }

        let todayDrafts = drafts.filter { $0.isInTodayScope }
        let weekDrafts = drafts.filter { $0.isInWeekScope }

        return TaskActivityAttributes.ContentState(
            generatedAt: now,
            offsetMinutes: offsetMinutes,
            selectedRangeDays: TaskLiveActivityRange.normalizedDays(selectedRangeDays),
            completedCount: completedCount,
            todayTotalCount: todayDrafts.count,
            todayOverdueCount: todayDrafts.filter { $0.row.isOverdue }.count,
            weekTotalCount: weekDrafts.count,
            weekOverdueCount: weekDrafts.filter { $0.row.isOverdue }.count,
            todayRows: Array(todayDrafts.prefix(8).map { $0.row }),
            weekRows: Array(weekDrafts.prefix(8).map { $0.row }),
            isStale: isStale,
            errorMessage: nil,
            selectedTag: effectiveTag,
            availableTags: availableTags
        )
    }

    private static func normalizedTaskTags(_ raw: [String]?) -> [String] {
        guard let raw = raw else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let tag = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            if seen.insert(tag.lowercased()).inserted {
                result.append(tag)
            }
        }
        return result
    }

    private static func availableTags(in tasks: [LiveTaskItem]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for task in tasks where task.completed != true {
            for tag in normalizedTaskTags(task.tags) {
                if seen.insert(tag.lowercased()).inserted {
                    result.append(tag)
                }
            }
        }
        return result
    }

    private static func effectiveTag(_ selectedTag: String?, availableTags: [String]) -> String? {
        guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return nil }
        if selectedTag == TaskTagFilterValue.untagged { return selectedTag }
        return availableTags.first {
            $0.caseInsensitiveCompare(selectedTag) == .orderedSame
        }
    }

    private static func taskMatchesTag(_ task: LiveTaskItem, selectedTag: String?) -> Bool {
        guard let selectedTag = selectedTag, !selectedTag.isEmpty else { return true }
        let tags = normalizedTaskTags(task.tags)
        if selectedTag == TaskTagFilterValue.untagged {
            return tags.isEmpty
        }
        return tags.contains {
            $0.caseInsensitiveCompare(selectedTag) == .orderedSame
        }
    }

    /// 用户点锁屏上的标签胶囊后，用本地任务快照立即按新标签重算并刷新活动，随后再后台同步。
    func refreshActivitiesForTagChange() async {
        let activities = Activity<TaskActivityAttributes>.activities.filter { $0.activityState == .active }
        let rangeDays = TaskLiveActivityRange.selectedDays
        let storedTag = TaskLiveActivityTagSettings.selectedTag

        if let snapshot = loadTaskSnapshot() {
            let state = Self.makeState(
                tasks: snapshot.tasks,
                offsetMinutes: snapshot.offsetMinutes,
                now: Date(),
                isStale: activities.first?.content.state.isStale ?? false,
                selectedRangeDays: rangeDays,
                selectedTag: storedTag
            )
            TaskLiveActivityTagSettings.selectedTag = state.selectedTag
            await apply(state)
        } else if !activities.isEmpty {
            var latestState: TaskActivityAttributes.ContentState?
            for activity in activities {
                var state = activity.content.state
                state.selectedRangeDays = rangeDays
                state.selectedTag = Self.effectiveTag(storedTag, availableTags: state.tagOptions)
                latestState = state
                await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60)))
            }
            if let state = latestState, let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: cacheKey)
            }
        }
        scheduleSync(delay: 0.6)
    }

    private static func validTimestamp(_ value: Double?) -> Double? {
        guard let value = value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func cleanTitle(_ raw: String?) -> String {
        let collapsed = (raw ?? "")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = collapsed.isEmpty ? "未命名任务" : collapsed
        if title.count <= 60 { return title }
        return String(title.prefix(59)) + "…"
    }

    private static func clockText(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    private static func monthDayText(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.month, .day], from: date)
        return "\(comps.month ?? 1)/\(comps.day ?? 1)"
    }

    private static func calendar(for offsetMinutes: Int) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: offsetMinutes * 60) ?? .current
        return cal
    }

    private func currentOffsetMinutes() -> Int {
        TimeZone.current.secondsFromGMT() / 60
    }
}

/// 锁屏实时活动里的「今天 / 一周」切换按钮。
/// 采用 LiveActivityIntent 后，系统会在主 App 进程里执行 perform，所以可以直接更新当前实时活动并持久化选择。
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
        let normalized = TaskLiveActivityRange.normalizedDays(days)
        TaskLiveActivityRange.selectedDays = normalized

        var latestState: TaskActivityAttributes.ContentState?
        for activity in Activity<TaskActivityAttributes>.activities where activity.activityState == .active {
            var state = activity.content.state
            state.selectedRangeDays = normalized
            latestState = state
            await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60)))
        }

        if let state = latestState, let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: TaskLiveActivityRange.cacheKey)
        }
        return .result()
    }
}

/// 锁屏实时活动里的标签筛选胶囊：点一下依次切换「全部 → 无标签 → 各标签」，不打开 App。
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
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        TaskLiveActivityTagSettings.selectedTag = trimmed.isEmpty ? nil : trimmed
        await TaskLiveActivityManager.shared.refreshActivitiesForTagChange()
        return .result()
    }
}