import SwiftUI
import WatchKit

@main
struct JarvisApp: App {
    @WKApplicationDelegateAdaptor(WatchAlerts.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = WatchStore.shared

    private struct UpdateKey: Equatable {
        let phase: ScenePhase
        let mode: WatchStore.Mode
        let awaitingMac: Bool
        let nextExpiry: Date?
    }
    var body: some Scene {
        WindowGroup {
            NavigationStack(path:$store.path) {
                InboxView(store:store)
                    .navigationDestination(for:WatchStore.Page.self) { page in
                        ConnectView(store:store,page:page)
                    }
            }
            .tint(.mint)
            .task(id:UpdateKey(phase:phase,mode:store.mode,awaitingMac:!store.cloudPending.isEmpty,
                               nextExpiry:store.events.map(\.expires).min())) {
                if phase == .active { await store.foreground() }
            }
            .onChange(of:phase) { _,phase in
                if phase == .background { store.background() }
            }
        }
    }
}
