import SwiftUI
import UserNotifications
import BackgroundTasks
import WidgetKit

@main
struct TaskApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                // 回到前台时顺便和服务器对一下任务，重排本地提醒并刷新小组件与实时活动
                WidgetCenter.shared.reloadAllTimelines()
                Task { await NotificationManager.shared.syncFromServer(force: false) }
                Task { await TaskLiveActivityManager.shared.syncFromServer(force: false) }
            case .background:
                appDelegate.scheduleAppRefresh()
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshTaskId = "com.shengyulan.taskreminder.refresh"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskId, using: nil) { task in
            self.handleAppRefresh(task as! BGAppRefreshTask)
        }
        NotificationManager.shared.bootstrap()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        scheduleAppRefresh()
    }

    func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 模拟器或不支持后台刷新的环境里提交失败，不影响前台使用
        }
    }

    private func handleAppRefresh(_ task: BGAppRefreshTask) {
        scheduleAppRefresh()
        let work = Task {
            let ok = await NotificationManager.shared.syncFromServer(force: true)
            await TaskLiveActivityManager.shared.syncFromServer(force: true)
            if ok {
                WidgetCenter.shared.reloadAllTimelines()
            }
            task.setTaskCompleted(success: ok)
        }
        task.expirationHandler = {
            work.cancel()
        }
    }

    // App 在前台时也正常显示横幅和声音
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    // 点通知后让网页跳到对应任务或「今天」标签页
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        var path: String?
        if let url = info["url"] as? String, !url.isEmpty {
            path = url
        } else if let taskId = info["taskId"] as? String, !taskId.isEmpty {
            path = "/?task=\(taskId)"
        }
        if let path = path {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .tmOpenURL, object: nil, userInfo: ["url": path])
            }
        }
        completionHandler()
    }
}

extension Notification.Name {
    static let tmOpenURL = Notification.Name("tmOpenURL")
}