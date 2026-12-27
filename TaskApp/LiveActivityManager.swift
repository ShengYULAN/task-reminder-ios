import Foundation
import ActivityKit

/// 任务实时活动：锁屏上展示任务汇总和待办列表；在 App 打开、回到前台、网页变更和后台刷新时更新。
@MainActor
final class TaskLiveActivityManager {
    static let shared = TaskLiveActivityManager()

    private let baseURL = "https://tasks.suixietai.dpdns.org"
    private let session: URLSession
    private let cacheKey = "tm.live.cache.v1"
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

    private struct LiveTaskItem: Decodable {
        let id: String
        let title: String?
        let notes: String?
        let dueAt: Double?
        let remindAt: Double?
        let completed: Bool?
        let completedAt: Double?
        let createdAt: Double?
        let updatedAt: Double?
    }

    private struct RowDraft {
        let row: TaskActivityRow
        let planMs: Double
        let createdMs: Double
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
            let state = Self.makeState(
                tasks: tasksResponse.tasks,
                offsetMinutes: offset,
                now: Date(),
                isStale: false
            )
            if let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: cacheKey)
            }
            lastSyncAt = Date()
            await apply(state)
            return true
        } catch {
            if let cached = loadCachedState() {
                var stale = cached
                stale.isStale = true
                await apply(stale)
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

    // MARK: - 启动 / 更新实时活动

    private func apply(_ state: TaskActivityAttributes.ContentState) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(45 * 60))
        let existing = Activity<TaskActivityAttributes>.activities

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
        isStale: Bool
    ) -> TaskActivityAttributes.ContentState {
        let cal = calendar(for: offsetMinutes)
        let startOfToday = cal.startOfDay(for: now)
        let startMs = startOfToday.timeIntervalSince1970 * 1000
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86400)
        let endMs = endOfToday.timeIntervalSince1970 * 1000

        var drafts: [RowDraft] = []
        var completedCount = 0
        var todayPendingCount = 0

        for task in tasks {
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
            let isToday = scheduled && planMs >= startMs && planMs < endMs
            if isToday { todayPendingCount += 1 }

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
            drafts.append(RowDraft(row: row, planMs: planMs, createdMs: task.createdAt ?? 0))
        }

        drafts.sort { a, b in
            if a.planMs != b.planMs { return a.planMs < b.planMs }
            if a.createdMs != b.createdMs { return a.createdMs < b.createdMs }
            return a.row.id < b.row.id
        }

        let overdueCount = drafts.filter { $0.row.isOverdue }.count
        let rows = Array(drafts.prefix(8).map { $0.row })

        return TaskActivityAttributes.ContentState(
            generatedAt: now,
            offsetMinutes: offsetMinutes,
            pendingCount: drafts.count,
            todayPendingCount: todayPendingCount,
            overdueCount: overdueCount,
            completedCount: completedCount,
            rows: rows,
            isStale: isStale,
            errorMessage: nil
        )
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