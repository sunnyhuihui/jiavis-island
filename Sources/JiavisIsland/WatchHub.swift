import Foundation
import Combine
import IslandCore

/// Main queue, one destination at a time. An event is a projection of a prompt, never authority.
final class WatchHub: ObservableObject {
    enum Link: Equatable {
        case off, starting, waiting, compare(String), nearby, cloud, phone
    }
    @Published private(set) var link: Link = .off
    @Published private(set) var status = ""
    @Published private(set) var address = ""
    @Published private(set) var expires = Date.distantPast
    @Published private(set) var events = [WristEvent]() {
        didSet { revision = UUID(); flush() }
    }
    #if DEBUG
    var isWaiting: Bool { waiter != nil }
    #endif
    private var revision = UUID()
    private var waiter: (() -> Void)?
    private var waitTimeout: DispatchWorkItem?
    @Published var replies = false { didSet { permissionsChanged() } }
    @Published var includeProject = false { didSet { permissionsChanged() } }
    @Published var completionAlerts = true { didSet { permissionsChanged() } }
    @Published var errorAlerts = true { didSet { permissionsChanged() } }
    private func permissionsChanged() {
        if link == .phone { model?.phone.watchAccessChanged() }
    }
    private weak var model: IslandModel?
    private var generation = UUID()
    private var listener: WatchListener?
    private var token: Data?
    private var timeout: DispatchWorkItem?
    private var processing = Set<UUID>()
    private var manual = [String:UUID]()
    private var cloud: WatchCloud?
    var active: Bool { link == .nearby || link == .cloud || link == .phone }
    var usingCloud: Bool { cloud != nil }

    init(_ model: IslandModel) { self.model = model }

    func startPhone() {
        guard model?.hideProjects == false, link == .off else { return }
        link = .phone
        model?.pending.forEach(accepted)
    }

    func phoneChoice(_ choice: WristChoice, done: @escaping (WristEvent.Result?) -> Void) {
        guard link == .phone else { done(nil); return }
        respond(choice) { [weak self] in
            done(self?.events.first(where:{ $0.id == choice.id })?.result)
        }
    }

    func disconnect(_ message: String = "") {
        if link == .phone { model?.phone.close() }
        generation = UUID()
        timeout?.cancel()
        timeout = nil
        listener?.stop()
        listener = nil
        token = nil
        cloud?.stop()
        cloud = nil
        processing.removeAll()
        events.removeAll()
        manual.removeAll()
        // Stop notifying the phone before resetting defaults for the next device.
        link = .off
        replies = false
        includeProject = false
        expires = .distantPast
        address = ""
        status = message
    }

    func startNearby(_ address: String) {
        guard model?.hideProjects == false, link == .off, NearbyWatch.isPrivate(address) else { return }
        link = .starting
        self.address = address
        status = ""
        let version = generation
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let server = try? WatchListener(address:address)
            DispatchQueue.main.async { [weak self] in
                guard let self, version == self.generation else { return }
                guard let server else { self.disconnect("无法建立临时加密连接，请检查系统版本。"); return }
                self.listener = server
                server.failed = { [weak self] in
                    guard let self, version == self.generation else { return }
                    self.disconnect("连接不可用，请确认局域网权限、所选网络和端口。")
                }
                server.ready = { [weak self] in
                    guard let self, version == self.generation, self.link == .starting else { return }
                    self.link = .waiting
                    self.endAfter(120,"配对已超时。请重新开始。")
                }
                server.request = { [weak self] request,send in
                    guard let self, version == self.generation else { send(.init(.disconnected)); return }
                    self.receive(request,send)
                }
                server.start()
            }
        }
    }

    private func endAfter(_ seconds: TimeInterval, _ message: String) {
        timeout?.cancel()
        expires = Date() + seconds
        let version = generation
        let work = DispatchWorkItem { [weak self] in
            guard self?.generation == version else { return }
            self?.disconnect(message)
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds,execute:work)
    }

    private func flush() {
        waitTimeout?.cancel()
        waitTimeout = nil
        let callback = waiter
        waiter = nil
        callback?()
    }

    private func receive(_ request: NearbyWatch.Request, _ send: @escaping (NearbyWatch.Response) -> Void) {
        guard Date() < expires, model?.hideProjects == false, request.token.count == 32,
              let listener else { send(.init(.disconnected)); return }
        if link == .waiting, request.pairing, request.choice == nil, !request.disconnect {
            token = request.token
            link = .compare(NearbyWatch.comparison(certificate:listener.certificate,token:request.token))
        }
        guard request.token == token else { send(.init(.disconnected)); return }
        if request.disconnect {
            token = nil
            send(.init(.disconnected))
            let version = generation
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
                if self?.generation == version { self?.disconnect("手表已断开。") }
            }
            return
        }
        if case .compare = link { send(.init(.comparing)); return }
        guard link == .nearby, !request.pairing else { send(.init(.disconnected)); return }
        let version = generation
        let update = { [weak self] in
            guard let self, self.generation == version, self.token == request.token, self.expires > Date(),
                  self.model?.hideProjects == false else { send(.init(.disconnected)); return }
            send(.init(.connected,events:WristEvent.visible(self.events,at:Date()),revision:self.revision))
        }
        if let choice = request.choice { respond(choice,done:update) }
        else if request.since == revision {
            // Keep a single long poll. Any new card or receipt wakes the Watch immediately.
            flush()
            waiter = update
            let timer = DispatchWorkItem { [weak self] in self?.flush() }
            waitTimeout = timer
            DispatchQueue.main.asyncAfter(deadline:.now()+NearbyWatch.wait,execute:timer)
        } else { update() }
    }

    func confirm() {
        guard case .compare = link, Date() < expires, token != nil, model?.hideProjects == false else { return }
        endAfter(8 * 3600,"这次连接已满 8 小时。")
        link = .nearby
        model?.pending.forEach(accepted)
    }

    func startCloud() {
        guard model?.hideProjects == false, link == .off, WatchCloud.available else { return }
        link = .starting
        let version = generation
        let sync = WatchCloud()
        cloud = sync
        sync.status = { [weak self] text in
            if self?.generation == version { self?.status = text }
        }
        sync.answer = { [weak self] choice in
            guard self?.generation == version else { return }
            self?.respond(choice,done:{})
        }
        sync.start { [weak self] ok in
            guard let self, self.generation == version else { return }
            if ok {
                self.link = .cloud
                self.model?.pending.forEach(self.accepted)
            } else { self.disconnect("请检查 iCloud 登录、签名和 CloudKit 环境。") }
        }
    }

    func test() {
        guard active else { return }
        publish(WristEvent(kind:.test,agent:"Jarvis",summary:"这是一条测试提醒，无需授权。",deadline:Date()+300))
        status = link == .nearby ? "已添加测试，抬腕打开 Jarvis 查看。" : "正在提交测试提醒…"
    }

    private func publish(_ item: WristEvent) {
        events = WristEvent.visible(events + [item],at:Date())
        // The local prompt server allows up to 32 connections. Do not evict pending approvals.
        if events.count > 48 { events.removeLast(events.count-48) }
        manual = manual.filter { _,id in events.contains { $0.id == id } }
        cloud?.publish(item)
    }

    func accepted(_ request: AgentRequest) {
        guard active, model?.hideProjects == false, Date() < request.deadline else { return }
        clearManual(request.session.id)
        let enabled = replies && model?.interactive == true && !SessionGrant.requiresPerson(request)
        publish(WristPolicy.request(request,allowReplies:enabled,showProject:includeProject))
    }

    func notice(_ item: AgentSession) {
        guard active, model?.hideProjects == false,
              item.state != .completed || completionAlerts, item.state != .failed || errorAlerts,
              let event = WristPolicy.notice(item,showProject:includeProject) else { return }
        clearManual(item.id)
        if event.kind == .attention {
            let version = generation
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { [weak self] in
                guard let self, version == self.generation, let model = self.model,
                      !model.pending.contains(where:{ $0.session.id == item.id }),
                      model.sessions.contains(where:{ $0.id == item.id && $0.state == .waiting }),
                      self.manual[item.id] == nil else { return }
                self.manual[item.id] = event.id
                self.publish(event)
            }
        } else { publish(event) }
    }

    func reconcile(_ sessions: [AgentSession]) {
        for key in manual.keys where !sessions.contains(where:{ $0.id == key && $0.state == .waiting }) {
            clearManual(key)
        }
    }

    private func clearManual(_ session: String) {
        if let id = manual.removeValue(forKey:session) { finish(id) }
    }

    func finish(_ id: UUID) {
        guard active, !processing.contains(id), let index = events.firstIndex(where:{ $0.id == id && $0.result == nil })
        else { return }
        events[index].result = .closed
        cloud?.resolve(id,.closed)
    }

    private func respond(_ choice: WristChoice, done: @escaping () -> Void) {
        let id = choice.id
        guard active, replies, includeProject, let model, !model.hideProjects, model.interactive,
              let request = model.pending.first(where:{ $0.id == id }), !SessionGrant.requiresPerson(request),
              let event = events.first(where:{ $0.id == id }), event.canRespond(at:Date()),
              processing.insert(id).inserted else { done(); return }
        let version = generation
        // A document digest may involve disk I/O. Check off the main queue, then test liveness again.
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let answer = WristPolicy.decision(choice,event:event,request:request)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == version else { done(); return }
                let complete = { [weak self] (sent: Bool) in
                    defer { done() }
                    guard let self, self.generation == version else { return }
                    self.processing.remove(id)
                    let outcome: WristEvent.Result = sent ? (choice.action == .once ? .allowed : .denied) : .closed
                    if let i = self.events.firstIndex(where:{ $0.id == id }) { self.events[i].result = outcome }
                    self.cloud?.resolve(id,outcome)
                    if sent { self.model?.report("Apple Watch · " + outcome.title) }
                }
                guard let answer, self.replies, self.includeProject, let model = self.model, model.interactive,
                      !model.hideProjects, model.pending.contains(request), request.accepts(answer)
                else { complete(false); return }
                model.reply(answer,complete)
            }
        }
    }
}
