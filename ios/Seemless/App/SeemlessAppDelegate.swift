import UIKit
import BackgroundTasks
import UserNotifications

/// Registers the background check for new releases and opens Following from its notifications.
final class SeemlessAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // iOS wants background work to be registered before the app has finished starting
        BGTaskScheduler.shared.register(forTaskWithIdentifier: ReleaseMonitorService.taskId, using: .main) { task in
            guard let t = task as? BGAppRefreshTask, let r = AppModel.shared.releases else { task.setTaskCompleted(success: false); return }
            r.runInBackground(t)
        }
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// A tap on "New album from an artist you follow." opens Following.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if let s = response.notification.request.content.userInfo["url"] as? String, let u = URL(string: s) {
            // the window may only just be there
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NotificationCenter.default.post(name: .seemlessDeepLink, object: u) }
        }
        completionHandler()
    }
}
