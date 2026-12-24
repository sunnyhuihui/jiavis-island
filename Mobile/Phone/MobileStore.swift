import SwiftUI
import UserNotifications
import UIKit

@MainActor
final class MobileStore: ObservableObject {
    static let shared = MobileStore()
    enum Page: Hashable { case tasks, inbox, mac, settings }
    @Published var page: Page = .tasks
    @Published private(set) var paired = false
    @Published private(set) var demo = false
    @Published private(set) var frame: MobileFrame?
    @Published private(set) var offline = false
    private var refreshing = false
    @Published private(set) var connectedPush = false
    @Published private(set) var notifications = "未启用"
    @Published private(set) var running = Set<UUID>()
    @Published private(set) var banner = ""
    @Published var pairingError = ""
    @Published var live = UserDefaults.standard.object(forKey:"showIsland") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(live,forKey:"showIsland")
            Task { await updateIsland() }
        }
    }
    @Published var wantsPush = UserDefaults.standard.bool(forKey:"enableMobilePush") {
        didSet { UserDefaults.standard.set(wantsPush,forKey:"enableMobilePush") }
    }
    private struct Pair: Codable {
        let profile: RelayProfile
        let key: Data
        #if DEBUG && targetEnvironment(simulator)
        var testAccount: Bool?
        #endif
    }
    private var api: RelayAPI?
    private var box: RelayBox?
    private var tag: String?
    private var subscription: MobileAction?
    @Published private(set) var readingError = ""
    private var readInFlight = Set<UUID>()
    private var generation = UUID()
    private var bannerTimer: Task<Void,Never>?
    private var lastWatch: WatchPacket?
    private var wristIDs = [UUID:UUID]()
    private var offlineSince: Date?
    private var pairing = false
    private var deviceToken: String?
    private var pendingResults = [UUID:MobileReceipt]()
    private var lastAlert = Set<UUID>()
    #if LOCAL_SIGN_CHECK && !targetEnvironment(simulator)
    private var reportedLink: [Bool]?
    #endif
    var pushBuild: Bool { Bundle.main.object(forInfoDictionaryKey:"JarvisPush") as? String == "YES" }
    var online: Bool { demo || (!offline && frame?.fresh() == true) }
    private var watch: PhoneWatch { PhoneWatch.shared }

    private init() {
        #if DEBUG && targetEnvironment(simulator)
        if CommandLine.arguments.contains("--demo") { practice(); return }
        if CommandLine.arguments.contains("--reset-qa") { MobileKeychain.clear() }
        #endif
        if let data = MobileKeychain.load(), let pair = try? JSONDecoder().decode(Pair.self,from:data),
           let api = try? RelayAPI(pair.profile), let box = try? RelayBox(pair.key) {
            #if DEBUG && targetEnvironment(simulator)
            guard CommandLine.arguments.contains("--fixture") == (pair.testAccount == true) else { return }
            #endif
            self.api = api
            self.box = box
            paired = true
        }
    }

    func say(_ text: String) {
        banner = text
        bannerTimer?.cancel()
        bannerTimer = Task {
            try? await Task.sleep(nanoseconds:3_500_000_000)
            if !Task.isCancelled { banner = "" }
        }
    }

    func pair(_ raw: String) async {
        guard !paired, !pairing, !demo else { return }
        pairing = true
        pairingError = ""
        defer { pairing = false }
        do {
            let invite = try PhoneInvite.parse(raw.trimmingCharacters(in:.whitespacesAndNewlines))
            let signup = try RelayAPI(invite.relay)
            guard let pass = try await signup.call(.claim).credential else { throw RelayFailure.invalid }
            #if DEBUG && targetEnvironment(simulator)
            let pair = Pair(profile:invite.relay.replacing(pass),key:invite.key,testAccount:CommandLine.arguments.contains("--fixture"))
            #else
            let pair = Pair(profile:invite.relay.replacing(pass),key:invite.key)
            #endif
            let api = try RelayAPI(pair.profile)
            let box = try RelayBox(pair.key)
            guard MobileKeychain.save(try JSONEncoder().encode(pair)) else {
                _ = try? await api.call(.link)
                pairingError = "未能写入设备钥匙串，请解锁并在 Mac 上重新配对。"
                return
            }
            self.api = api
            self.box = box
            self.paired = true
            page = .tasks
            say("配对成功，正在同步 Mac")
        } catch {
            pairingError = (error as? RelayFailure)?.errorDescription ?? "中继连接失败，请检查手机网络或让 Mac 重新生成配对码。"
        }
    }

    func run() async {
        watch.activate()
        #if DEBUG && targetEnvironment(simulator)
        if !paired && !demo && CommandLine.arguments.contains("--fixture"),
           let value = try? String(contentsOf:Self.qaDirectory.appendingPathComponent("pair.txt"),encoding:.utf8) {
            try? FileManager.default.removeItem(at:Self.qaDirectory.appendingPathComponent("pair.txt"))
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.provisional])
            }
            await pair(value)
            return
        }
        let simulated = (paired || demo) && CommandLine.arguments.contains("--fixture") && SimulatorWire.enabled
        let receiver = Task {
            if simulated { await SimulatorWire.receiveOnPhone() }
        }
        defer { receiver.cancel() }
        #endif
        if demo {
            sendWatch()
            await updateIsland()
            #if DEBUG && targetEnvironment(simulator)
            if simulated { await receiver.value }
            #endif
            return
        }
        guard paired else { clearWatch(); await IslandController.show(nil,enabled:false); return }
        if wantsPush && pushBuild { UIApplication.shared.registerForRemoteNotifications() }
        while paired && !Task.isCancelled {
            // Pending actions already poll for a receipt. One reader is enough.
            if running.isEmpty && readInFlight.isEmpty { await refresh() }
            guard !Task.isCancelled else { return }
            let interval = offline && frame != nil ? 6.0 : (subscription != nil ? 0.72 : (frame == nil ? 1.3 : 3.0))
            try? await Task.sleep(nanoseconds:UInt64(interval*1_000_000_000))
        }
    }

    func unpair() async {
        let old = api
        clear()
        if let old {
            do { _ = try await old.call(.link); say("配对已撤销") }
            catch { say("已从 iPhone 移除，仍需在 Mac 上断开") }
        }
    }

    private func clear() {
        generation = UUID()
        if !demo {
            if !MobileKeychain.clear() { pairingError = "钥匙串清理失败，请在 Mac 撤销这台手机。" }
            UIApplication.shared.unregisterForRemoteNotifications()
            wantsPush = false
        }
        deviceToken = nil
        demo = false
        paired = false
        offline = false
        offlineSince = nil
        running.removeAll()
        pendingResults.removeAll()
        subscription = nil
        readInFlight.removeAll()
        readingError = ""
        lastAlert.removeAll()
        frame = nil
        box = nil
        api = nil
        tag = nil
        refreshing = false
        connectedPush = false
        notifications = "未启用"
        page = .tasks
        lastWatch = nil
        wristIDs.removeAll()
        watch.publish(.offline)
        Task { await IslandController.show(nil,enabled:false) }
    }

    func refresh() async {
        guard let api, let box, !refreshing, paired else { return }
        let version = generation
        let before = frame?.sampled
        let wasOffline = offline
        refreshing = true
        defer { if version == generation { refreshing = false } }
        do {
            let (change,etag) = try await api.snapshot(tag:tag)
            guard generation == version, !Task.isCancelled else { return }
            if let change {
                var update: MobileFrame?
                if let text = change.frame {
                    var next = try box.frame(text)
                    guard next.fresh(), next.sampled >= (frame?.sampled ?? .distantPast) else { throw RelayFailure.expired }
                    // A large preview may use the space normally reserved for messages.
                    if next.canRead, next.detail == nil, let preview = next.preview,
                       let detail = frame?.detail, detail.conversation == subscription?.target,
                       (detail.page ?? 0) == (subscription?.page ?? 0), next.canPreview == frame?.canPreview,
                       detail.lines.contains(where:{ $0.assets?.contains(where:{ $0.id == preview.id }) == true }) {
                        next.detail = detail
                    }
                    update = next
                }
                if update != frame { frame = update }
                for sealed in change.updates {
                    guard let reply = try? box.receipt(sealed), running.contains(reply.id) || readInFlight.contains(reply.id) else { continue }
                    pendingResults[reply.id] = reply
                }
                if connectedPush != change.push { connectedPush = change.push }
                tag = etag
            }
            let stale = frame?.fresh() != true
            if offline != stale { offline = stale }
            if !offline { offlineSince = nil }
        } catch RelayFailure.disconnected {
            if version == generation { clear(); pairingError = "Mac 已撤销配对。需要继续时，请重新扫码。" }
            return
        } catch {
            guard version == generation, !Task.isCancelled else { return }
            tag = nil
            if !offline { offline = true }
        }
        if offline {
            if offlineSince == nil { offlineSince = Date() }
            if frame?.fresh() == false { frame = nil }
        }
        sendWatch()
        if before != frame?.sampled || wasOffline != offline { await updateIsland() }
        #if LOCAL_SIGN_CHECK && !targetEnvironment(simulator)
        // Only for a wired installation check. Report changes of connectivity
        // and permissions, never a task, credential, identifier or endpoint.
        if CommandLine.arguments.contains("--check-companion"), paired && !demo {
            let flags = [online,frame?.canRead == true,frame?.canPreview == true,frame?.agents != nil]
            if flags != reportedLink {
                let file = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("relay-check.json")
                let status: [String:Any] = ["timestamp":Date().timeIntervalSince1970,"online":flags[0],
                    "read":flags[1],"preview":flags[2],"tasks":flags[3]]
                if let bytes = try? JSONSerialization.data(withJSONObject:status),
                   (try? bytes.write(to:file,options:[.atomic,.completeFileProtection])) != nil { reportedLink = flags }
            }
        }
        #endif
    }

    func updateIsland() async {
        await IslandController.show(online ? frame : nil,enabled:live && (paired || demo))
        #if DEBUG && targetEnvironment(simulator)
        QAState.record(self)
        #endif
    }

    // A read lease never blocks a stop, approval or prompt. It expires on Mac
    // if iOS suspends the app before it can send "leave".
    func follow(_ conversation: UUID, page: Int) async {
        var lease: UUID?
        defer {
            if let lease, subscription?.id == lease {
                subscription = nil
                if demo { frame?.detail = nil }
                else if let api, let box, let envelope = try? box.action(MobileAction(.leave,target:lease)) {
                    var packet = RelayPacket()
                    packet.updates = [envelope]
                    Task { _ = try? await api.call(.action,packet) }
                }
            }
        }
        while !Task.isCancelled && (paired || demo) && frame?.canRead == true {
            let request = MobileAction(.observe,target:conversation,page:page)
            subscription = request
            lease = request.id
            readingError = ""
            let result = await runAction(request,announce:false)
            guard !Task.isCancelled, subscription?.id == request.id else { break }
            if !result.ok { readingError = result.message }
            try? await Task.sleep(for:.seconds(result.ok ? 42 : 5))
            guard subscription?.id == request.id else { break }
        }
    }

    func runAction(_ input: MobileAction, announce: Bool = true) async -> MobileReceipt {
        let result = await deliver(input)
        if announce { say(result.message) }
        return result
    }

    private func deliver(_ input: MobileAction) async -> MobileReceipt {
        let id = input.id
        let reading = input.kind == .observe
        guard input.valid(), online, (reading || running.isEmpty) else { return MobileReceipt(id,false,"请先刷新，或等待上一次操作结束") }
        if demo { return simulate(input) }
        guard let api, let box, paired else { return MobileReceipt(id,false,"尚未连接 Mac") }
        let version = generation
        if reading { readInFlight.insert(id) } else { running.insert(id) }
        defer {
            if reading { readInFlight.remove(id) } else { running.remove(id) }
            pendingResults[id] = nil
        }
        do {
            var packet = RelayPacket()
            packet.updates = [try box.action(input)]
            _ = try await api.call(.action,packet)
            // Exactly one submission. Poll only for its receipt. Never retry an
            // action after a timeout, even if the connection came back.
            for _ in 0..<18 {
                try await Task.sleep(nanoseconds:500_000_000)
                guard generation == version else { break }
                await refresh()
                if let receipt = pendingResults[id] { return receipt }
            }
        } catch RelayFailure.expired { return MobileReceipt(id,false,"Mac 已离线，请刷新") }
        catch RelayFailure.throttled { return MobileReceipt(id,false,"请求过多，请稍后再试") }
        catch { }
        return MobileReceipt(id,false,"尚未收到 Mac 回执，请先核对，避免重复操作")
    }

    func enablePush(_ enabled: Bool) async {
        guard let api, paired, !demo else { return }
        let current = generation
        if !enabled {
            wantsPush = false
            UIApplication.shared.unregisterForRemoteNotifications()
            var packet = RelayPacket()
            packet.device = ""
            let cleared = (try? await api.call(.push,packet)) != nil
            guard current == generation else { return }
            if cleared { connectedPush = false }
            notifications = cleared ? "已关闭" : "本机已关闭，待清除中继登记"
            return
        }
        guard pushBuild else { notifications = "此签名不含推送权限"; return }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge])
            guard current == generation else { return }
            guard granted else { notifications = "请在系统设置允许通知"; return }
            wantsPush = true
            notifications = "正在登记…"
            UIApplication.shared.registerForRemoteNotifications()
        } catch { notifications = "无法申请通知权限" }
    }

    func registered(_ token: Data?) async {
        guard pushBuild, wantsPush, let api else { return }
        guard let token else { notifications = "系统登记失败，可在前台刷新"; return }
        let current = generation
        let hex = token.map { String(format:"%02x",$0) }.joined()
        if deviceToken == hex && connectedPush { return }
        var packet = RelayPacket()
        packet.device = hex
        do {
            _ = try await api.call(.push,packet)
            guard current == generation, wantsPush else { return }
            connectedPush = true
            deviceToken = hex
            notifications = "已登记"
        } catch {
            guard current == generation else { return }
            notifications = (error as? RelayFailure)?.errorDescription ?? "中继登记失败"
        }
    }

    private func wrist() -> WatchPacket {
        guard let frame, paired || demo, online else {
            if let lastWatch, !lastWatch.connected { return lastWatch }
            return .offline
        }
        var packet = WatchPacket(connected:true,events:Array(WristEvent.visible(frame.events,at:Date()).prefix(14)),
                                 sampled:demo ? Date() : frame.sampled,pushRegistered:connectedPush)
        var ids = [UUID:UUID]()
        // A stable order avoids jumping between rows when only progress changes.
        let live = frame.tasks.filter { $0.state == "working" || $0.state == "waiting" }
        let recent = frame.tasks.filter { $0.state != "working" && $0.state != "waiting" }.sorted { $0.since > $1.since }
        packet.tasks = (live + recent).prefix(30).map { item in
            let id = wristIDs[item.id] ?? UUID()
            ids[item.id] = id
            return WatchTask(id:id,agent:String(item.agent.prefix(32)),title:String(item.title.prefix(96)),
                             project:String(item.project.prefix(52)),state:item.state,since:item.since)
        }
        wristIDs = ids
        packet.practice = demo
        #if DEBUG && targetEnvironment(simulator)
        packet.fixture = CommandLine.arguments.contains("--fixture")
        #endif
        return packet
    }
    private func clearWatch() {
        if watch.publish(.offline) { lastWatch = nil }
    }

    func watchActivated() async {
        lastWatch = nil
        if paired { await refresh() }
        else if demo { sendWatch() }
        else { clearWatch() }
    }

    private func sendWatch() {
        let value = wrist()
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorWire.enabled && CommandLine.arguments.contains("--fixture") {
            SimulatorWire.publish(value)
        }
        #endif
        if value.needsDelivery(after:lastWatch) && watch.publish(value) { lastWatch = value }
    }

    func fromWatch(_ input: WatchRequest) async -> WatchPacket {
        if refreshing {
            // Use the in-flight snapshot on cold wake instead of replying
            // "offline" just because watchActivated() got there first.
            for _ in 0..<60 where refreshing {
                do { try await Task.sleep(nanoseconds:50_000_000) } catch { return .offline }
            }
        } else { await refresh() }
        guard let choice = input.choice else { return wrist() }
        guard frame?.canAnswer == true, wrist().events.contains(where:{ $0.id == choice.id && $0.canRespond(at:Date()) })
        else { var result = wrist(); result.status = "请求已失效，请回 Mac 处理"; return result }
        let response = await runAction(MobileAction(choice.action == .once ? .approve : .deny,target:choice.id),announce:false)
        var result = wrist()
        result.status = response.message
        return result
    }

    func practice() {
        guard !paired else { return }
        demo = true
        page = .tasks
        let now = Date()
        var preview = MobileFrame()
        preview.canRead = true
        preview.canLaunch = true
        preview.canAnswer = true
        preview.tasks = [
            MobileTask(UUID(),agent:"Claude Code",title:"核对发布清单",project:"Jarvis",state:"waiting",since:now - 31,controllable:false),
            MobileTask(UUID(),agent:"Codex",title:"适配灵动岛的深色外观",project:"Island",state:"working",since:now - 213,controllable:true),
            MobileTask(UUID(),agent:"WorkBuddy",title:"整理本周需求",project:"Notes",state:"working",since:now - 49,controllable:false),
            MobileTask(UUID(),agent:"Gemini CLI",title:"校对手表端文案",project:"Wrist",state:"completed",since:now - 800,controllable:false)
        ]
        for i in preview.tasks.indices { preview.tasks[i].conversation = UUID() }
        preview.tasks.append(MobileTask(UUID(),agent:"Antigravity",title:"检查图片与文档预览",project:"Island",state:"completed",since:now-920,controllable:false))
        preview.tasks[4].conversation = UUID()
        preview.tasks[4].canContinue = true
        preview.agents = TaskAgent.allCases
        preview.workspaces = [MobileWorkspace(UUID(),"Jarvis Tasks"),MobileWorkspace(UUID(),"Island")]
        preview.events = [WristEvent(kind:.approval,agent:"Claude Code",project:"Jarvis",summary:"git status",created:now - 31,deadline:now + 1800),
                          WristEvent(kind:.completed,agent:"Gemini CLI",project:"Wrist",created:now - 800)]
        preview.quota = ["5 小时 · 72%","7 天 · 54%"]
        preview.shortcuts = [MobileShortcut(id:UUID(),key:"1",title:"备忘录",kind:"应用"),
                             MobileShortcut(id:UUID(),key:"S",title:"Safari",kind:"应用"),
                             MobileShortcut(id:UUID(),key:"",title:"验收记录",kind:"文件")]
        frame = preview
    }
    private func simulate(_ action: MobileAction) -> MobileReceipt {
        if action.kind == .observe, let id = action.target, let item = frame?.tasks.first(where:{ $0.conversation == id }) {
            if frame?.detail?.conversation == id { return MobileReceipt(action.id,true,"已跟随") }
            let sample = item.agent == "Antigravity"
            var answer = MobileLine(sample ? "预览已生成，可以打开下面的文件查看。" : "已核对 **锁屏** 和灵动岛的对比度，正在验证手表上的提醒。",fromUser:false)
            if sample {
                answer.assets = [MobileAsset(UUID(),"Jarvis.png",.image),MobileAsset(UUID(),"验收记录.md",.text)]
            }
            let rows = [MobileLine(sample ? "帮我检查图片与文档" : "检查深色模式下的显示效果",fromUser:true),answer]
            frame?.detail = MobileDetail(id,lines:rows,hasEarlier:false,live:item.state == "working",files:true)
            return MobileReceipt(action.id,true,"演示会话")
        }
        if action.kind == .preview, let target = action.target,
           let asset = frame?.detail?.lines.flatMap({ $0.assets ?? [] }).first(where:{ $0.id == target }) {
            let picture = asset.kind == .image ? UIImage(named:"Jarvis01")?.pngData() : nil
            frame?.preview = MobilePreview(target,page:0,count:1,image:picture,text:picture == nil ? "验收记录 · 示例\n\n图片可放大，正文可复制。" : nil)
            return MobileReceipt(action.id,true,"演示附件")
        }
        if action.kind == .resume || action.kind == .start {
            let id = UUID()
            var next = MobileTask(id,agent:action.agent?.rawValue ?? "Antigravity",title:action.text,
                project:frame?.workspaces?.first(where:{ $0.id == action.target })?.name ?? "Island",state:"working",since:Date(),controllable:true)
            var rows = [MobileLine]()
            if let index = frame?.tasks.firstIndex(where:{ $0.id == action.target }), let prior = frame?.tasks[index] {
                next.agent = prior.agent
                next.title = prior.title
                next.project = prior.project
                next.conversation = prior.conversation
                rows = frame?.detail?.lines ?? []
                frame?.tasks.remove(at:index)
            } else { next.conversation = UUID() }
            frame?.tasks.insert(next,at:0)
            rows.append(MobileLine(action.text,fromUser:true))
            rows.append(MobileLine("演示流程已完成。没有向真实客户端发送任务。",fromUser:false))
            frame?.detail = MobileDetail(next.conversation!,lines:rows,hasEarlier:false,live:false,files:true)
            frame?.tasks[0].state = "completed"
            frame?.tasks[0].canContinue = true
            frame?.tasks[0].controllable = false
            var reply = MobileReceipt(action.id,true,"仅演示，未操作 Mac")
            reply.conversation = next.conversation
            return reply
        }
        if action.kind == .transcript {
            return MobileReceipt(action.id,true,"演示对话",lines:[
                MobileLine("检查深色模式下的显示效果",fromUser:true),
                MobileLine("已核对 **锁屏** 和灵动岛的对比度，正在验证手表上的提醒。",fromUser:false)])
        }
        if let i = frame?.events.firstIndex(where:{ $0.id == action.target }) {
            let event = frame!.events[i]
            frame?.events[i].result = action.kind == .approve ? .allowed : .denied
            if let j = frame?.tasks.firstIndex(where:{ $0.agent == event.agent && $0.project == event.project }) {
                frame?.tasks[j].state = "working"
            }
        }
        if action.kind == .interrupt, let i = frame?.tasks.firstIndex(where:{ $0.id == action.target }) {
            frame?.tasks[i].state = "idle"
        }
        frame?.sampled = Date()
        sendWatch()
        Task { await updateIsland() }
        return MobileReceipt(action.id,true,"仅演示，未操作 Mac")
    }

    #if DEBUG && targetEnvironment(simulator)
    static var qaDirectory: URL { FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0] }
    #endif
}
