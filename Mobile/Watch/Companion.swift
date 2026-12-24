import SwiftUI
import WatchConnectivity
import UserNotifications

private final class Companion: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = Companion()
    @Published private(set) var packet = WatchPacket.offline
    @Published private(set) var busy = false
    @Published private(set) var hint = "在 iPhone 上打开 Jarvis"
    @Published var alerts = UserDefaults.standard.bool(forKey:"wristAlerts")
    private var request: UUID?
    private var alertIDs = Set<UUID>()

    @MainActor func activate() {
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorWire.enabled { fetch(); return }
        #endif
        guard WCSession.isSupported() else { hint = "此手表不支持手机连接"; return }
        // Reuse an existing system grant but never override an explicit opt-out.
        if UserDefaults.standard.object(forKey:"wristAlerts") == nil {
            Task { @MainActor in
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                if status == .authorized, UserDefaults.standard.object(forKey:"wristAlerts") == nil {
                    alerts = true
                    UserDefaults.standard.set(true,forKey:"wristAlerts")
                }
            }
        }
        let session = WCSession.default
        session.delegate = self
        if session.activationState != .activated { session.activate() }
        else { fetch() }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor func observePackets() async {
        while !Task.isCancelled {
            if let next = SimulatorWire.context(), packet != next {
                accept(next,notify:true)
            }
            do { try await Task.sleep(nanoseconds:300_000_000) } catch { return }
        }
    }
    #endif

    @MainActor func setAlerts(_ enabled: Bool) async {
        let granted = enabled ? (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true : false
        alerts = granted
        UserDefaults.standard.set(granted,forKey:"wristAlerts")
        if enabled && !granted { hint = "请允许随行通知" }
    }

    @MainActor func fetch(_ action: WristChoice? = nil) {
        guard !busy else { return }
        let session = WCSession.default
        #if DEBUG && targetEnvironment(simulator)
        let ready = SimulatorWire.enabled || (session.activationState == .activated && session.isReachable)
        #else
        let ready = session.activationState == .activated && session.isReachable
        #endif
        guard ready else {
            hint = "等待 iPhone，请在手机上打开 Jarvis"
            return
        }
        if let action {
            guard packet.current, packet.events.contains(where:{ $0.id == action.id && $0.canRespond(at:Date()) }) else {
                hint = "请求已过期"
                return
            }
        }
        let id = UUID()
        let command = WatchRequest(choice:action,
                                   appVersion:Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,
                                   appBuild:Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String)
        guard let data = try? JSONEncoder().encode(command) else { return }
        request = id
        busy = true
        if action != nil { hint = "等 Mac 回执" }
        else if !packet.current { hint = "正在同步" }
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorWire.enabled {
            Task { @MainActor in self.finish(id,await SimulatorWire.sendOnWatch(data)) }
            return
        }
        #endif
        session.sendMessageData(data) { [weak self] result in
            Task { @MainActor in self?.finish(id,result) }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in self?.finish(id,nil) }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:15_000_000_000)
            self?.finish(id,nil)
        }
    }

    @MainActor private func finish(_ id: UUID, _ data: Data?) {
        guard request == id else { return }
        busy = false
        request = nil
        guard let data, data.count < 60_000, let result = try? JSONDecoder().decode(WatchPacket.self,from:data) else {
            hint = "未收到回执，请在手机上核对"
            return
        }
        accept(result,notify:false)
        hint = !result.status.isEmpty ? result.status : (packet.current ? "" : "请在 iPhone 上连接 Mac 或体验 Jarvis")
    }

    @MainActor private func accept(_ incoming: WatchPacket, notify: Bool) {
        guard incoming.supersedes(packet), incoming != packet else { return }
        packet = incoming
        if incoming.current && !busy { hint = "" }
        let newEvents = incoming.events.filter { !alertIDs.contains($0.id) && $0.result == nil && $0.expires > Date() }
        alertIDs = Set(incoming.events.map(\.id))
        guard alerts, notify, incoming.current, incoming.practice != true, !incoming.pushRegistered, !newEvents.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "Jarvis"
        content.body = newEvents.contains { $0.canRespond(at:Date()) } ? "有一项操作等待确认" : "Mac 上有新的任务进展"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"jarvis.companion",content:content,trigger:nil))
    }

    func session(_ session: WCSession,activationDidCompleteWith state: WCSessionActivationState,error: Error?) {
        guard state == .activated else { return }
        self.session(session,didReceiveApplicationContext:session.receivedApplicationContext)
        Task { @MainActor in self.fetch() }
    }
    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { Task { @MainActor in self.fetch() } }
    }
    func session(_ session: WCSession,didReceiveApplicationContext context: [String:Any]) {
        guard let data = context["cards"] as? Data else { return }
        receive(data)
    }
    func session(_ session: WCSession,didReceiveMessageData data: Data) { receive(data) }
    private func receive(_ data: Data) {
        guard data.count < 60_000, let packet = try? JSONDecoder().decode(WatchPacket.self,from:data) else { return }
        Task { @MainActor in self.accept(packet,notify:true) }
    }
}

@main
struct CompanionApp: App {
    @StateObject private var service = Companion.shared
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            CompanionView(service:service)
                .task(id:phase) {
                    guard phase == .active else { return }
                    service.activate()
                    #if DEBUG && targetEnvironment(simulator)
                    if SimulatorWire.enabled { await service.observePackets(); return }
                    #endif
                    while !Task.isCancelled {
                        let live = service.packet.current && !service.packet.active.isEmpty
                        do { try await Task.sleep(nanoseconds:live ? 5_000_000_000 : 15_000_000_000) } catch { break }
                        if !service.busy { service.fetch() }
                    }
                }
                .privacySensitive()
        }
    }
}

private struct CompanionView: View {
    @ObservedObject var service: Companion
    @State private var confirming: WristEvent?
    @State private var historyChoice: Bool?
    private var showingHistory: Bool {
        historyChoice ?? (service.packet.active.isEmpty && !service.packet.history.isEmpty)
    }
    @State private var expanded: UUID?
    var body: some View {
        TimelineView(.periodic(from:.now,by:5)) { context in
            ScrollView {
                VStack(spacing:8) {
                    HStack(spacing:5) {
                        Image("Duo").resizable().scaledToFit().frame(width:28)
                        VStack(alignment:.leading,spacing:0) {
                            Text("Jarvis").font(.headline)
                            if service.packet.current && service.packet.tasks != nil {
                                Text(service.packet.sampled.formatted(date:.omitted,time:.standard))
                                    .font(.system(size:11,design:.rounded).monospacedDigit())
                                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                                    .accessibilityLabel("最后同步 " + service.packet.sampled.formatted(date:.omitted,time:.standard))
                                    .accessibilityIdentifier("watchSample")
                            }
                        }
                        Spacer(minLength:0)
                        Button { service.fetch() } label: {
                            Image(systemName:"arrow.clockwise")
                                .foregroundStyle(service.packet.current ? Color.mint : Color.secondary)
                                .frame(width:32,height:32).background(.white.opacity(0.12),in:Circle())
                        }.buttonStyle(.plain).disabled(service.busy)
                            .accessibilityLabel("刷新").accessibilityIdentifier("watchRefresh")
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    if service.packet.current && service.packet.fixture {
                        Text("模拟验收").font(.caption2).accessibilityIdentifier("watchFixture")
                    }
                    #endif
                    if service.packet.practice == true && service.packet.current {
                        Text("体验中 · 不会操作 Mac").font(.caption2).foregroundStyle(.mint)
                    }
                    if !service.hint.isEmpty {
                        Text(service.hint).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("watchHint")
                    }
                    if service.packet.current {
                        let events = WristEvent.visible(service.packet.events,at:context.date)
                        let active = service.packet.active
                        let history = service.packet.history
                        if service.packet.tasks != nil {
                            HStack(spacing:5) {
                                filter(false,active.count)
                                filter(true,history.count)
                            }
                        }
                        let actionable = events.filter { $0.canRespond(at:context.date) }
                        ForEach(actionable) { event in card(event,now:context.date) }
                        if service.packet.tasks != nil {
                            let tasks = showingHistory ? history : active
                            if tasks.isEmpty && actionable.isEmpty {
                                Text(showingHistory ? "暂无历史任务" : "当前没有运行中的任务")
                                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical,6)
                            }
                            ForEach(tasks) { task in row(task) }
                        } else if events.isEmpty {
                            Text("更新 iPhone 版可同步任务列表").font(.footnote).foregroundStyle(.secondary)
                        }
                        let notices = events.filter { !$0.canRespond(at:context.date) }
                        if !notices.isEmpty {
                            Text("最近提醒").font(.footnote.bold()).frame(maxWidth:.infinity,alignment:.leading)
                            ForEach(notices) { event in card(event,now:context.date) }
                        }
                    } else if service.hint.isEmpty {
                        Text("等待手机刷新").font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("随行提醒",isOn:Binding(get:{ service.alerts },set:{ flag in Task { await service.setAlerts(flag) } }))
                        .font(.footnote).tint(.mint)
                    Text("通过已配对的 iPhone 同步").font(.caption2).foregroundStyle(.secondary)
                }.padding(.horizontal,4)
            }
        }
        .confirmationDialog("允许本次请求？",isPresented:Binding(get:{ confirming != nil },set:{ if !$0 { confirming = nil } }),
                            presenting:confirming) { event in
            Button("确认允许") { service.fetch(WristChoice(event.id,.once)) }.accessibilityIdentifier("confirmOnce")
            Button("取消",role:.cancel) {}
        } message: { event in Text(event.project + " · " + event.summary) }
    }

    private func filter(_ history: Bool, _ count: Int) -> some View {
        let selected = showingHistory == history
        return Button {
            historyChoice = history
            expanded = nil
        } label: {
            Text((history ? "历史 " : "进行中 ") + String(count))
                .font(.caption.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(selected ? Color.black : Color.white)
                .frame(maxWidth:.infinity,minHeight:33)
                .background(selected ? Color.mint : Color.white.opacity(0.13),in:Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(history ? "watchHistory" : "watchActive")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ task: WatchTask) -> some View {
        let open = expanded == task.id
        let tint: Color = task.state == "waiting" ? .orange : task.state == "failed" ? .red : task.live ? .mint : .cyan
        return Button {
            expanded = open ? nil : task.id
        } label: {
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text(task.label).foregroundStyle(tint).font(.caption2.bold())
                    Spacer(minLength:2)
                    if task.live {
                        Text(task.since,style:.timer).monospacedDigit().multilineTextAlignment(.trailing)
                    } else {
                        Text(task.since,style:.relative).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }.font(.caption2).foregroundStyle(.secondary)
                Text(task.title).font(.footnote.weight(.medium)).lineLimit(open ? nil : 2)
                Text([task.agent,task.project].filter { !$0.isEmpty }.joined(separator:" · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(open ? nil : 1)
                if open {
                    Text(task.since.formatted(date:.abbreviated,time:.standard))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }.multilineTextAlignment(.leading).padding(9).frame(maxWidth:.infinity,alignment:.leading)
                .background(.white.opacity(0.10),in:RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain).accessibilityLabel(task.label + "，" + task.title + "，" + task.agent)
            .accessibilityIdentifier("watchTask-" + task.state)
    }

    private func card(_ event: WristEvent,now: Date) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(event.result?.title ?? event.kind.title).font(.caption.bold())
                .foregroundStyle(event.canRespond(at:now) ? Color.orange : Color.mint)
            Text([event.agent,event.project].filter{!$0.isEmpty}.joined(separator:" · ")).font(.footnote.bold())
            if !event.summary.isEmpty { Text(event.summary).font(.system(.caption2,design:.monospaced)) }
            if event.canRespond(at:now) {
                Button("允许一次") { confirming = event }.buttonStyle(.borderedProminent)
                    .tint(.mint).foregroundStyle(.black).accessibilityIdentifier("watchAllow")
                Button("拒绝",role:.destructive) { service.fetch(WristChoice(event.id,.deny)) }
                    .accessibilityIdentifier("watchDeny")
            }
        }.disabled(service.busy).padding(9).frame(maxWidth:.infinity,alignment:.leading)
            .background(.white.opacity(0.10),in:RoundedRectangle(cornerRadius:14))
    }
}
