import WatchKit
import CloudKit
import UserNotifications

extension Notification.Name {
    static let refreshReminder = Notification.Name("JarvisReminderDelivered")
}

final class WatchAlerts: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let reminder = "jarvis.watch.follow-up"
    private static let deny = "JARVIS_DENY_ONCE"
    private static let review = "JARVIS_REVIEW"

    func applicationDidFinishLaunching() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let open = UNNotificationAction(identifier:Self.review,title:"查看并确认",options:[.foreground,.authenticationRequired])
        let deny = UNNotificationAction(identifier:Self.deny,title:"拒绝本次",options:[.foreground,.authenticationRequired,.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier:WristCloudStore.category,
            actions:[open,deny],intentIdentifiers:[],options:[])])
        if WristCloudStore.configured && UserDefaults.standard.bool(forKey:"wristCloud") {
            WKApplication.shared().registerForRemoteNotifications()
        }
        NotificationCenter.default.addObserver(self,selector:#selector(accountChanged),name:.CKAccountChanged,object:nil)
    }

    @objc private func accountChanged() {
        Task { @MainActor in
            WatchStore.shared.checkCloudAccountChange()
        }
    }

    func didFailToRegisterForRemoteNotificationsWithError(_ error: Error) {
        Task { @MainActor in
            if WatchStore.shared.mode == .cloud { WatchStore.shared.note = "系统推送未连接，请打开 App 刷新。" }
        }
    }

    static func request() async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options:[.alert,.sound]) else { throw Failure.denied }
    }

    enum Failure: Error { case denied }

    static func remind(in seconds: TimeInterval) async throws {
        try await request()
        let content = UNMutableNotificationContent()
        content.title = "Jarvis"
        content.body = seconds < 60 ? "测试提醒已送达。" : "该看看 Mac 上的任务进展了。"
        content.sound = .default
        // Keep the original due time when the view reopens midway through a countdown.
        content.userInfo = ["dueAt":Date().addingTimeInterval(seconds)]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval:seconds,repeats:false)
        try await UNUserNotificationCenter.current().add(.init(identifier:reminder,content:content,trigger:trigger))
    }

    static func scheduled() async -> Date? {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard let reminder = requests.first(where:{ $0.identifier == reminder }) else { return nil }
        return reminder.content.userInfo["dueAt"] as? Date
            ?? (reminder.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
    }

    static func cancelReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:[reminder])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        let cloud = notification.request.trigger is UNPushNotificationTrigger
        Task { @MainActor in
            let store = WatchStore.shared
            if cloud && store.mode != .cloud { completion([]); return }
            completion([.banner,.sound])
            if cloud { await store.refresh() }
            else { NotificationCenter.default.post(name:.refreshReminder,object:nil) }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        let notification = response.notification.request
        let action = response.actionIdentifier
        Task { @MainActor in
            defer { completion() }
            let store = WatchStore.shared
            store.path = []
            guard notification.trigger is UNPushNotificationTrigger, store.mode == .cloud,
                  let notice = CKNotification(fromRemoteNotificationDictionary:notification.content.userInfo) as? CKQueryNotification,
                  let name = notice.recordID?.recordName, let id = UUID(uuidString:name) else {
                await store.refresh()
                return
            }
            // The notification is only a locator. Always fetch the original private record before answering.
            await store.open(id,deny:action == Self.deny && notice.subscriptionID == WristCloudStore.subscription(.approval).subscriptionID)
        }
    }
}
