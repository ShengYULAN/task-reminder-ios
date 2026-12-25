import Foundation
import UserNotifications

/// 本地提醒：从任务后端拉取任务，把「提前 / 到点 / 重复」排进 iOS 本地通知。
/// 免费 Apple ID 签名不能用 APNs 远程推送，用本地通知也能在锁屏、App 被划掉后正常响。
actor NotificationManager {
    static let shared = NotificationManager()

    private let baseURL = "https://tasks.suixietai.dpdns.org"
    private let session: URLSession
    private let taskPrefix = "tm.task."
    private let summaryId = "tm.summary.daily"
    private var lastSyncAt: Date = .distantPast
    private var debounceTask: Task<Void, Never>?
    private var isSyncing = false

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        session = URLSession(configuration: cfg)
    }

    // MARK: - Models

    private struct TaskListResponse: Decodable {
        let tasks: [TaskItem]
    }

    private struct TaskItem: Decodable {
        let id: String
        let title: String?
        let notes: String?
        let dueAt: Double?
        let remindAt: Double?
        let earlyMinutes: Int?
        let repeatMinutes: Int?
        let completed: Bool?
    }

    private struct SettingsResponse: Decodable {
        let summaryEnabled: Bool?
        let summaryTime: String?
        let timezoneOffsetMinutes: Int?
    }

    private enum Stage {
        case early
        case onTime
        case repeatFire
    }

    private struct Planned {
        let date: Date
        let task: TaskItem
        let stage: Stage
    }

    // MARK: - 启动与权限

    nonisolated func bootstrap() {
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
            _ = await NotificationManager.shared.syncFromServer(force: true)
        }
    }

    /// 网页里每次改任务、刷新列表后都会通知原生；这里做 1.2 秒防抖再同步
    func scheduleSync(delay: TimeInterval = 1.2) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            _ = await self.syncFromServer(force: true)
        }
    }

    // MARK: - 同步与排期

    @discardableResult
    func syncFromServer(force: Bool = false) async -> Bool {
        let now = Date()
        if !force, now.timeIntervalSince(lastSyncAt) < 20 { return true }
        if isSyncing { return true }

        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        guard auth.authorizationStatus == .authorized || auth.authorizationStatus == .provisional else {
            return false
        }

        isSyncing = true
        defer { isSyncing = false }
        do {
            async let tasksRes: TaskListResponse = fetch("/api/tasks")
            async let settingsRes: SettingsResponse = fetch("/api/settings")
            let (tasksResponse, settingsResponse) = try await (tasksRes, settingsRes)
            await reschedule(tasks: tasksResponse.tasks, settings: settingsResponse)
            lastSyncAt = Date()
            return true
        } catch {
            return false
        }
    }

    private func fetch<T: Decodable>(_ path: String) async throws -> T {
        guard let url = URL(string: baseURL + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func reschedule(tasks: [TaskItem], settings: SettingsResponse) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let oldIds = pending
            .map { $0.identifier }
            .filter { $0.hasPrefix(taskPrefix) || $0 == summaryId }
        if !oldIds.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: oldIds)
        }

        let now = Date()
        let nowMs = now.timeIntervalSince1970 * 1000
        let horizonMs = nowMs + 30 * 86_400_000
        var planned: [Planned] = []

        for task in tasks where task.completed != true {
            guard let remindMs = task.remindAt, remindMs.isFinite else { continue }
            let title = (task.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { continue }

            let early = max(0, task.earlyMinutes ?? 0)
            let repeatMin = max(0, task.repeatMinutes ?? 0)

            // 提前提醒
            if early > 0 {
                let fireMs = remindMs - Double(early) * 60_000
                if fireMs > nowMs && fireMs <= horizonMs {
                    planned.append(Planned(date: Date(timeIntervalSince1970: fireMs / 1000), task: task, stage: .early))
                }
            }
            // 到点提醒
            if remindMs > nowMs && remindMs <= horizonMs {
                planned.append(Planned(date: Date(timeIntervalSince1970: remindMs / 1000), task: task, stage: .onTime))
            }
            // 重复提醒：每个任务最多排前 6 次，避免占满 iOS 的 64 条待发通知上限
            if repeatMin > 0 {
                let pMs = Double(repeatMin) * 60_000
                let limitMs = remindMs + 7 * 86_400_000
                var k = max(1, Int(floor((nowMs - remindMs) / pMs)) + 1)
                while remindMs + Double(k) * pMs <= nowMs { k += 1 }
                var added = 0
                while added < 6 {
                    let fireMs = remindMs + Double(k) * pMs
                    if fireMs > limitMs || fireMs > horizonMs { break }
                    if fireMs > nowMs {
                        planned.append(Planned(date: Date(timeIntervalSince1970: fireMs / 1000), task: task, stage: .repeatFire))
                        added += 1
                    }
                    k += 1
                }
            }
        }

        planned.sort { $0.date < $1.date }
        if planned.count > 55 { planned = Array(planned.prefix(55)) }

        for (idx, item) in planned.enumerated() {
            let content = makeContent(for: item.task, stage: item.stage, now: now)
            var comps = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: item.date
            )
            comps.second = 0
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let stamp = Int(item.date.timeIntervalSince1970)
            let identifier = "\(taskPrefix)\(item.task.id).\(stamp).\(idx)"
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            try? await center.add(request)
        }

        // 每日早间汇总：时间取自服务端设置（默认 07:00 或 08:30），本地定时提醒
        if settings.summaryEnabled != false,
           let timeText = settings.summaryTime,
           let hm = Self.parseHHMM(timeText) {
            let content = UNMutableNotificationContent()
            content.title = "今日计划"
            content.body = "点开看看今天要做的任务和最佳顺序"
            content.sound = .default
            content.threadIdentifier = "tm.summary"
            content.userInfo = ["url": "/?view=today"]
            var comps = DateComponents()
            comps.hour = hm.hour
            comps.minute = hm.minute
            if let offset = settings.timezoneOffsetMinutes,
               let tz = TimeZone(secondsFromGMT: offset * 60) {
                comps.timeZone = tz
            }
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let request = UNNotificationRequest(identifier: summaryId, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    // MARK: - 通知内容

    private func makeContent(for task: TaskItem, stage: Stage, now: Date) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.sound = .default
        let title = (task.title ?? "任务").trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = Self.clip(task.notes ?? "", 100)
        let remindMs = task.remindAt ?? 0
        let dueMs = task.dueAt

        switch stage {
        case .early:
            let leftMs = max(60_000, remindMs - now.timeIntervalSince1970 * 1000)
            content.title = "还有 \(Self.humanDuration(leftMs))：\(title)"
            var parts: [String] = []
            if !notes.isEmpty { parts.append(notes) }
            if let due = dueMs, due != remindMs {
                parts.append("截止 \(Self.fmtWhen(due))")
            } else {
                parts.append("提醒时间 \(Self.fmtWhen(remindMs))")
            }
            content.body = parts.joined(separator: " · ")

        case .onTime:
            content.title = "⏰ \(title)"
            var parts: [String] = []
            if !notes.isEmpty { parts.append(notes) }
            if let due = dueMs, due != remindMs {
                parts.append("截止 \(Self.fmtWhen(due))")
            }
            if parts.isEmpty {
                content.body = "到点了，记得完成"
            } else {
                content.body = parts.joined(separator: " · ")
            }

        case .repeatFire:
            content.title = "⏰ 还没完成：\(title)"
            content.body = notes.isEmpty ? "到点了，完成后请勾选" : "\(notes) · 完成后请勾选"
        }

        content.threadIdentifier = "tm.task.\(task.id)"
        content.userInfo = [
            "taskId": task.id,
            "url": "/?task=\(task.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? task.id)"
        ]
        return content
    }

    private static func clip(_ text: String, _ maxLen: Int) -> String {
        let s = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count <= maxLen { return s }
        return String(s.prefix(maxLen - 1)) + "…"
    }

    private static func humanDuration(_ ms: Double) -> String {
        let minutes = max(1, Int((ms / 60_000).rounded()))
        if minutes < 60 { return "\(minutes) 分钟" }
        let h = minutes / 60
        let m = minutes % 60
        if h < 24 { return m > 0 ? "\(h) 小时 \(m) 分钟" : "\(h) 小时" }
        let d = h / 24
        let rh = h % 24
        return rh > 0 ? "\(d) 天 \(rh) 小时" : "\(d) 天"
    }

    private static func fmtWhen(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(date) {
            f.dateFormat = "HH:mm"
            return "今天 " + f.string(from: date)
        }
        if cal.isDateInTomorrow(date) {
            f.dateFormat = "HH:mm"
            return "明天 " + f.string(from: date)
        }
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    private static func parseHHMM(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return (h, m)
    }
}
