import SwiftUI
import UserNotifications
import ActivityKit

final class PhoneDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        PhoneWatch.shared.activate()
        return true
    }
    func application(_ application: UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Task { await MobileStore.shared.registered(token) }
    }
    func application(_ application: UIApplication,didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { await MobileStore.shared.registered(nil) }
    }
    func application(_ application: UIApplication,didReceiveRemoteNotification info: [AnyHashable:Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Task { @MainActor in
            let before = MobileStore.shared.frame
            await MobileStore.shared.refresh()
            completionHandler(before == MobileStore.shared.frame ? .noData : .newData)
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter,willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in
            #if DEBUG && targetEnvironment(simulator)
            QAState.simulatedNotifications += 1
            QAState.record(MobileStore.shared)
            #endif
            let active = MobileStore.shared.paired && MobileStore.shared.wantsPush
            completion(active ? [.banner,.sound] : [])
            await MobileStore.shared.refresh()
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter,didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        Task { @MainActor in
            MobileStore.shared.page = .inbox
            await MobileStore.shared.refresh()
            completion()
        }
    }
}

@main
struct JarvisMobile: App {
    @UIApplicationDelegateAdaptor(PhoneDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = MobileStore.shared
    private struct RefreshID: Equatable {
        let phase: ScenePhase
        let paired: Bool
        let demo: Bool
    }
    var body: some Scene {
        WindowGroup {
            ZStack {
                if store.paired || store.demo { Workbench(store:store) }
                else { PairScreen(store:store) }
                if phase != .active {
                    Color(uiColor:.systemBackground).ignoresSafeArea()
                    Image("Jarvis01").resizable().scaledToFit().frame(width:94)
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .overlay(alignment:.top) {
                if CommandLine.arguments.contains("--fixture") && store.paired && store.online {
                    Text("模拟验收").font(.caption2).accessibilityIdentifier("phoneFixture").allowsHitTesting(false)
                }
            }
            #endif
            .tint(.jarvis)
            .overlay(alignment:.bottom) {
                if !store.banner.isEmpty && phase == .active {
                    Text(store.banner).padding(.horizontal,18).padding(.vertical,12)
                        .font(.subheadline.weight(.medium)).background(.regularMaterial,in:Capsule())
                        .padding(.bottom,90).padding(.horizontal,15).allowsHitTesting(false)
                }
            }
            .task(id:RefreshID(phase:phase,paired:store.paired,demo:store.demo)) {
                if phase == .active { await store.run() }
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor enum QAState {
    static var simulatedNotifications = 0
    static func record(_ store: MobileStore) {
        guard CommandLine.arguments.contains("--fixture") || CommandLine.arguments.contains("--demo") else { return }
        let data: [String:Int] = ["paired":store.paired ? 1 : 0,"live":Activity<IslandAttributes>.activities.count,
            "tasks":store.frame?.tasks.count ?? 0,"notifications":simulatedNotifications,
            "allowed":store.frame?.events.filter{$0.result == .allowed}.count ?? 0,
            "denied":store.frame?.events.filter{$0.result == .denied}.count ?? 0]
        try? JSONEncoder().encode(data).write(to:MobileStore.qaDirectory.appendingPathComponent("qa.json"),options:.atomic)
    }
}
#endif
