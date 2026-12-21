import Foundation
import SwiftUI
import WatchKit
import CloudKit
import Security

@MainActor
final class WatchStore: ObservableObject {
    enum Mode: Equatable { case offline, demo, comparing, nearby, cloud }
    enum Page: Hashable { case connect, address, reminders }
    static let shared = WatchStore()
    @Published var path = [Page]()
    @Published private(set) var mode: Mode = .offline
    @Published private(set) var events = [WristEvent]()
    @Published private(set) var busy = false
    @Published private(set) var sending: UUID?
    @Published private(set) var cloudPending = Set<UUID>()
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var peer: NearbyWatch?
    @Published var note = ""
    @Published var address = "192.168."
    private var service: WristCloudStore?
    private var generation = UUID()
    private var fetching: UUID?
    private var revision: UUID?
    private var pairingDeadline = Date.distantPast
    @Published private(set) var failed = false
    private var connectingCloud = false
    private var focus: UUID?

    private init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--demo") { practice(); return }
        #if targetEnvironment(simulator)
        if args.contains("--loopback") {
            address = "127.0.0.1"
            path = [.address]
            return
        }
        #endif
        if args.contains("--offline") { return }
        #endif
        if UserDefaults.standard.bool(forKey:"wristCloud"), let store = WristCloudStore() {
            mode = .cloud
            service = store
        } else if let saved = PairKey.read() {
            guard saved.expires > Date() else { PairKey.remove(); return }
            mode = .nearby
            peer = saved
            address = saved.address
        }
    }

    var title: String {
        switch mode {
        case .offline: return "未连接"
        case .nearby: return failed ? "连接中断" : "同网"
        case .cloud: return failed ? "等待同步" : "iCloud"
        case .comparing: return "核对数字"
        case .demo: return "体验"
        }
    }

    func practice() {
        guard !busy, mode == .offline || mode == .demo else { return }
        mode = .demo
        path = []
        note = ""
        let now = Date()
        events = [
            .init(kind:.approval,agent:"Codex",project:"Island",summary:"git status",created:now,deadline:now+85),
            .init(kind:.completed,agent:"WorkBuddy",project:"Jarvis",created:now-120),
            .init(kind:.attention,agent:"Claude Code",project:"Reach",created:now-180),
            .init(kind:.failed,agent:"Gemini",project:"Notes",created:now-720)
        ]
    }

    func pair() async {
        guard !busy, mode == .offline, NearbyWatch.isPrivate(address) else { return }
        busy = true
        note = ""
        defer { busy = false }
        let version = generation
        do {
            let next = try await NearbyWatch.pair(address)
            guard version == generation else { return }
            peer = next
            mode = .comparing
            path = []
            pairingDeadline = Date()+120
            await refresh()
        } catch { note = "连不上 Mac。请核对地址、Wi-Fi 和配对时间。" }
    }

    func connectCloud() async {
        guard !busy, mode == .offline, let store = WristCloudStore() else { return }
        let version = generation
        connectingCloud = true
        busy = true
        note = ""
        defer { busy = false; connectingCloud = false }
        do {
            try await store.check()
            try await WatchAlerts.request()
            guard version == generation else { return }
            try await store.subscribe(true)
            guard generation == version else { return }
            service = store
            UserDefaults.standard.set(true,forKey:"wristCloud")
            mode = .cloud
            WKApplication.shared().registerForRemoteNotifications()
            path = []
            await refresh()
        } catch WatchAlerts.Failure.denied {
            note = "请在系统设置里允许 Jarvis 通知。"
        } catch { note = "请检查 iCloud、网络和应用签名，稍后重试。" }
    }

    func checkCloudAccountChange() {
        if mode == .cloud || connectingCloud {
            leaveCloudAccount()
        }
    }

    private func leaveCloudAccount() {
        WKApplication.shared().unregisterForRemoteNotifications()
        UserDefaults.standard.removeObject(forKey:"wristCloud")
        reset()
        note = "iCloud 账户已变动，请重新连接。"
    }

    func disconnect() async {
        guard !busy, sending == nil else { return }
        busy = true
        defer { busy = false }
        if let service {
            do { try await service.subscribe(false) }
            catch { note = "取消订阅失败，请联网后重试。"; return }
            leaveCloudAccount()
        } else {
            let current = peer
            if current != nil { PairKey.remove() }
            reset()
            if let current {
                Task { _ = try? await current.fetch(disconnect:true) }
            }
        }
        note = ""
    }

    private func reset() {
        generation = UUID()
        mode = .offline
        service = nil
        fetching = nil
        peer = nil
        revision = nil
        path = []
        events = []
        sending = nil
        cloudPending = []
        focus = nil
        failed = false
        lastUpdate = nil
    }

    func background() {
        if mode != .demo { events = []; lastUpdate = nil; revision = nil }
    }

    func foreground() async {
        var waitForChanges = false
        while !Task.isCancelled {
            await refresh(wait:waitForChanges)
            waitForChanges = true
            let interval: TimeInterval
            switch mode {
            case .offline: return
            case .demo:
                guard !events.isEmpty else { return }
                interval = 3600
            case .comparing: interval = 2
            case .nearby: interval = failed ? 10 : (revision == nil ? 5 : 0.35)
            case .cloud: interval = cloudPending.isEmpty ? 30 : 2
            }
            let expiry = events.map(\.expires).min()?.timeIntervalSinceNow ?? interval
            let seconds = max(0.1,min(interval,expiry))
            do { try await Task.sleep(nanoseconds:UInt64(seconds * 1_000_000_000)) } catch { return }
        }
    }

    func retry() async {
        guard failed, !busy else { return }
        busy = true
        defer { busy = false }
        await refresh()
    }

    func refresh(wait: Bool = false) async {
        guard (!wait || fetching == nil), sending == nil else { return }
        let version = generation
        let visible = WristEvent.visible(events,at:Date())
        if visible != events { events = visible }
        guard mode == .nearby || mode == .comparing || mode == .cloud else { return }
        if (mode == .comparing && Date() >= pairingDeadline) || peer.map({ $0.expires <= Date() }) == true {
            reset()
            PairKey.remove()
            note = "连接已到期，请重新配对。"
            return
        }
        let job = UUID()
        fetching = job
        defer { if fetching == job { fetching = nil } }
        do {
            if let peer {
                let snapshot = try await peer.fetch(since:wait && !failed ? revision : nil)
                guard fetching == job, version == generation, sending == nil, !Task.isCancelled else { return }
                switch snapshot.state {
                case .disconnected:
                    reset()
                    PairKey.remove()
                    note = "Mac 已断开，请重新配对。"
                case .comparing: note = ""
                case .connected:
                    if mode == .comparing {
                        note = ""
                        mode = .nearby
                        if peer.address != "127.0.0.1" && !PairKey.save(peer) { note = "仅本次连接有效，退出后需重新配对。" }
                    }
                    revision = snapshot.revision
                    apply(snapshot.events)
                }
            } else if let service {
                let snapshot = try await service.recent()
                guard fetching == job, version == generation, sending == nil, !Task.isCancelled else { return }
                apply(snapshot.compactMap(cloudEvent))
            }
        } catch {
            guard fetching == job, version == generation, !Task.isCancelled else { return }
            if mode == .comparing {
                note = "Mac 未响应，请检查配对是否已取消。"
            } else if mode == .nearby || mode == .cloud {
                failed = true
                events = []
                note = mode == .nearby ? "请确认手表和 Mac 在同一网络。" : "iCloud 暂不可用，请在 Mac 处理。"
            }
        }
    }

    private func cloudEvent(_ row: CKRecord) -> WristEvent? {
        guard let item = WristCloudStore.event(row) else { return nil }
        if WristCloudStore.awaitingReceipt(row,for:item) { cloudPending.insert(item.id) }
        return item
    }

    private func apply(_ rows: [WristEvent]) {
        var snapshot = WristEvent.visible(rows,at:Date())
        if let focus, let index = snapshot.firstIndex(where:{ $0.id == focus && $0.canRespond(at:Date()) }) {
            snapshot.insert(snapshot.remove(at:index),at:0)
        }
        if mode == .nearby, lastUpdate != nil, snapshot.contains(where:{ row in !events.contains(where:{ $0.id == row.id }) }) {
            WKInterfaceDevice.current().play(.notification)
        }
        if failed { note = "" }
        failed = false
        lastUpdate = Date()
        if snapshot != events { events = snapshot }
        for id in cloudPending {
            if let receipt = snapshot.first(where:{ $0.id == id })?.result {
                complete(receipt)
                cloudPending.remove(id)
            } else if !snapshot.contains(where:{ $0.id == id }) {
                cloudPending.remove(id)
                note = "未收到回执，请以 Mac 为准。"
            }
        }
    }

    func open(_ id: UUID, deny: Bool) async {
        guard mode == .cloud, let service else { return }
        let version = generation
        do {
            let rows = try await service.fetch([id])
            guard version == generation, let row = rows.first,
                  let event = cloudEvent(row), event.id == id, event.expires > Date() else {
                note = "这条提醒已过期。"
                return
            }
            focus = id
            apply([event]+events.filter { $0.id != id })
            if deny && !cloudPending.contains(id) && event.canRespond(at:Date()) { await send(event,.deny) }
        } catch { note = "请在 Mac 查看最新状态。" }
    }

    func send(_ event: WristEvent, _ action: WristChoice.Action) async {
        guard sending == nil, !cloudPending.contains(event.id), events.contains(event), event.canRespond(at:Date()) else {
            note = "这条请求已处理或过期。"; return
        }
        // Invalidate an earlier fetch that might return old state after the acknowledgement.
        generation = UUID()
        let version = generation
        sending = event.id
        note = ""
        defer { sending = nil }
        let choice = WristChoice(event.id,action)
        do {
            switch mode {
            case .demo:
                guard let index = events.firstIndex(of:event) else { return }
                let result: WristEvent.Result = action == .once ? .allowed : .denied
                events[index].result = result
                complete(result)
            case .nearby:
                guard let peer else { return }
                let snapshot = try await peer.fetch(choice:choice)
                guard version == generation else { return }
                revision = snapshot.revision
                apply(snapshot.events)
                guard snapshot.state == .connected, let outcome = snapshot.events.first(where:{ $0.id == event.id })?.result
                else { note = "未收到回执，请以 Mac 为准。"; return }
                complete(outcome)
            case .cloud:
                guard let service else { return }
                try await service.submit(choice,event:event)
                guard version == generation else { return }
                cloudPending.insert(event.id)
                note = "等待 Mac 回执…"
            default: break
            }
        } catch {
            guard generation == version else { return }
            events.removeAll { $0.id == event.id }
            note = "结果未确认，请回 Mac 核对。"
        }
    }

    private func complete(_ result: WristEvent.Result) {
        note = (mode == .demo ? "体验 · " : "Mac · ") + result.title
        let text = note, version = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:6_000_000_000)
            if self?.generation == version, self?.note == text { self?.note = "" }
        }
        WKInterfaceDevice.current().play(result == .closed ? .failure : .success)
    }
}

private enum PairKey {
    static var key: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"app.jiavis.wrist",
         kSecAttrAccount as String:"nearby-v1"]
    }
    static func save(_ value: NearbyWatch) -> Bool {
        guard let bytes = try? JSONEncoder().encode(value) else { return false }
        remove()
        var item = key
        item[kSecValueData as String] = bytes
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary,nil) == errSecSuccess
    }
    static func remove() { SecItemDelete(key as CFDictionary) }
    static func read() -> NearbyWatch? {
        var query = key
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&data) == errSecSuccess, let bytes = data as? Data else { return nil }
        return try? JSONDecoder().decode(NearbyWatch.self,from:bytes)
    }
}
