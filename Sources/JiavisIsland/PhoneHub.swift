import AppKit
import Combine
import IslandCore

/// Main-queue lifecycle. No timer, discovery or remote connection before pairing.
final class PhoneHub: ObservableObject {
    @Published private(set) var invite: String?
    @Published private(set) var expires = Date.distantPast
    @Published private(set) var paired = false
    @Published private(set) var status = ""
    @Published private(set) var push = false
    @Published private(set) var revoking = false
    @Published var readMessages = false {
        didSet {
            if !readMessages { previewFiles = false; issueTasks = false; feed.stop(model) }
            saveAccess()
        }
    }
    @Published var previewFiles = false {
        didSet { if !previewFiles { feed.stop(model) }; saveAccess() }
    }
    @Published var issueTasks = false {
        didSet {
            if issueTasks && !oldValue { model?.runs.scan() }
            if !issueTasks { folders.removeAll() }
            saveAccess()
        }
    }
    private let feed = PhoneFeed()
    private var latestObservation = Date.distantPast
    private var closedLeases = [UUID:Date]()
    private var conversations = [String:UUID]()
    private var folders = [UUID:URL]()
    private var submitting = Set<String>()
    func changed(_ id: String) { feed.changed(id) }
    @Published var turnControl = false { didSet { saveAccess() } }
    @Published var openShortcuts = false { didSet { saveAccess() } }
    @Published var remember: Bool {
        didSet { defaults.set(remember,forKey:"rememberMobileAccess") }
    }
    private let defaults: UserDefaults
    private var grants: PhoneGrantStore?
    private var applyingAccess = false
    @Published private(set) var readingPair = false
    var hasRememberedPair: Bool { realProfile && defaults.bool(forKey:Self.recall) }
    private weak var model: IslandModel?
    private var loop: Task<Void,Never>?
    private var generation = UUID()
    private var client: RelayAPI?
    private var tasks = [UUID:AgentSession]()
    private var links = [UUID:LinkTarget]()
    private var seen = [UUID:Date]()
    private var replies = [RelayEnvelope]()
    private var previous: MobileFrame?
    private var activeTurns = Set<String>()
    private var quitting = false
    private static let recall = "rememberPhonePair"
    #if DEBUG
    var previewCommand: ((TurnCommand,AgentSession) -> TurnResult)?
    var previewOpen: ((LinkTarget) -> Bool)?
    #endif

    init(_ model: IslandModel, defaults: UserDefaults) {
        self.model = model
        self.defaults = defaults
        remember = defaults.object(forKey:"rememberMobileAccess") as? Bool ?? true
    }

    func applyAccess(_ value: PhoneAccess) {
        guard let model else { return }
        applyingAccess = true
        model.watch.includeProject = value.titles
        model.watch.replies = value.titles && value.replies && model.interactive
        model.watch.completionAlerts = value.completionAlerts
        model.watch.errorAlerts = value.errorAlerts
        readMessages = value.titles && value.messages
        previewFiles = readMessages && value.files
        issueTasks = readMessages && value.tasks
        turnControl = value.titles && value.control
        openShortcuts = value.shortcuts
        applyingAccess = false
        saveAccess()
    }

    func saveAccess() {
        guard !applyingAccess, let grants, let model else { return }
        let watch = model.watch
        let access = PhoneAccess(titles:watch.includeProject,messages:readMessages,
            files:previewFiles,tasks:issueTasks,replies:watch.replies,control:turnControl,
            shortcuts:openShortcuts,completionAlerts:watch.completionAlerts,errorAlerts:watch.errorAlerts)
        grants.save(access)
    }

    func watchAccessChanged() {
        guard !applyingAccess, let model else { return }
        if !model.watch.includeProject {
            readMessages = false
            turnControl = false
            if model.watch.replies { model.watch.replies = false }
        }
        saveAccess()
    }

    // Attach only to a verified pairing. Existing devices without saved rights
    // require a one-time decision, even if another phone was previously trusted.
    func attachGrants(_ key: Data, restoring: Bool) {
        let store = PhoneGrantStore(key:key,defaults:defaults)
        grants = store
        if restoring { applyAccess(store.load() ?? PhoneAccess()) }
        else { saveAccess() }
    }
    var profilePath: URL { (model?.library.root ?? LocalData.root).appendingPathComponent("Mobile/Relay.json") }
    var configured: Bool { FileManager.default.fileExists(atPath:profilePath.path) }
    private var realProfile: Bool { model?.library.root == LocalData.root }

    func install(_ source: URL) throws {
        let profile = try LocalData.read(RelayProfile.self,at:source)
        guard profile.valid, client == nil, !hasRememberedPair, !revoking, !readingPair else { throw RelayFailure.invalid }
        let path = profilePath
        try LocalData.ensure(path.deletingLastPathComponent())
        try LocalData.save(profile,at:path)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
        status = "已导入这台 Mac 的连接资料"
    }

    func restore() {
        guard hasRememberedPair, !readingPair, !revoking, client == nil, !quitting,
              let model, model.watch.link == .off, !model.hideProjects else { return }
        readingPair = true
        status = "正在读取原配对，请留意系统钥匙串提示"
        // An upgrade can require consent. Never block the island or launcher
        // while macOS waits for the user to return and unlock their Mac.
        Task { @MainActor [weak self] in
            let saved = await Task.detached(priority:.userInitiated) { MobileKeychain.load() }.value
            guard let self else { return }
            self.readingPair = false
            guard !self.quitting, self.hasRememberedPair, self.client == nil,
                  !model.hideProjects, model.watch.link == .off else { self.status = ""; return }
            guard let saved, saved.count == 32 else {
                self.status = "未读取到原配对。可重试，在钥匙串提示中点「允许」"
                return
            }
            self.remember = true
            self.start(saved:saved)
        }
    }

    func start(saved: Data? = nil, granting access: PhoneAccess? = nil) {
        guard let model, !model.hideProjects, model.watch.link == .off, client == nil, !revoking, !readingPair, !quitting else { return }
        guard saved != nil || !hasRememberedPair else { return }
        guard let profile = try? LocalData.read(RelayProfile.self,at:profilePath),
              let api = try? RelayAPI(profile) else { status = "请先导入有效的 Mac 连接资料"; return }
        if let saved { attachGrants(saved,restoring:true) }
        else if let access { applyAccess(access) }
        model.watch.startPhone()
        guard model.watch.link == .phone else { return }
        status = "正在连接中继…"
        client = api
        let current = generation
        let key = saved ?? RelayBox.makeKey()
        loop = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let box = try RelayBox(key)
                if saved == nil {
                    let response = try await api.call(.invite)
                    guard self.generation == current, let pass = response.credential else { return }
                    self.expires = Date() + 120
                    self.invite = try PhoneInvite(profile.replacing(pass),key:key,expires:self.expires).encoded()
                    self.status = "在 iPhone 上扫描下方二维码"
                }
                try await self.synchronize(api,box:box,key:key,restoring:saved != nil,current:current)
            } catch {
                guard self.generation == current else { return }
                model.watch.disconnect()
                self.status = (error as? RelayFailure)?.errorDescription ?? "连接中继失败，请检查网络或证书"
            }
        }
    }

    func prepareForQuit() { quitting = true }

    func revoke() {
        guard !quitting, !readingPair, !revoking, let model else { return }
        if model.watch.link == .phone { model.watch.disconnect(); return }
        guard model.watch.link == .off, hasRememberedPair else { return }
        // A user must still be able to replace a device if the Keychain
        // entry was deleted or macOS denied access to it.
        if let profile = try? LocalData.read(RelayProfile.self,at:profilePath) {
            client = try? RelayAPI(profile)
        }
        defaults.removeObject(forKey:PhoneGrantStore.name)
        status = "已移除本机配对，请在原手机上断开"
        close()
    }

    func close() {
        generation = UUID()
        loop?.cancel()
        loop = nil
        let api = client
        client = nil
        let keep = quitting && grants != nil && remember
        if !keep { grants?.clear() }
        grants = nil
        if realProfile && !keep && defaults.bool(forKey:Self.recall) {
            defaults.removeObject(forKey:Self.recall)
            MobileKeychain.clear()
        }
        paired = false
        push = false
        readMessages = false
        turnControl = false
        openShortcuts = false
        invite = nil
        previous = nil
        feed.stop(model)
        conversations.removeAll()
        latestObservation = .distantPast
        closedLeases.removeAll()
        submitting.removeAll()
        folders.removeAll()
        tasks.removeAll()
        links.removeAll()
        seen.removeAll()
        replies.removeAll()
        activeTurns.removeAll()
        guard let api, !keep else { return }
        revoking = true
        status = "正在撤销配对…"
        Task { @MainActor [weak self] in
            let revoked = (try? await api.call(.link)) != nil
            self?.revoking = false
            self?.status = revoked ? "已断开并清除中继中的配对数据" : "本机已断开，未收到中继撤销回执。旧快照会过期。"
        }
    }

    @MainActor private func synchronize(_ api: RelayAPI, box: RelayBox, key: Data, restoring: Bool, current: UUID) async throws {
        var delay = 1.0
        while generation == current && !Task.isCancelled {
            guard let model, !model.hideProjects, model.watch.link == .phone else { return }
            if !paired && !restoring && Date() >= expires { throw RelayFailure.invalid }
            var packet = RelayPacket()
            let next = paired ? snapshot(model) : nil
            if let next {
                packet.frame = try box.frame(next)
                let known = Set(previous?.events.map(\.id) ?? [])
                packet.alert = next.events.contains { $0.result == nil && !known.contains($0.id) }
            }
            let acknowledgements = Array(replies.prefix(8))
            packet.updates = acknowledgements
            do {
                let response = try await api.call(.sync,packet)
                guard current == generation else { return }
                if response.paired {
                    if push != response.push { push = response.push }
                    if !paired {
                        paired = true
                        invite = nil
                        if realProfile && remember && !restoring {
                            let saved = MobileKeychain.save(key)
                            defaults.set(saved,forKey:Self.recall)
                            remember = saved
                            if saved { attachGrants(key,restoring:false) }
                        }
                        status = "已连接 iPhone"
                        continue
                    }
                    replies.removeFirst(acknowledgements.count)
                    if let next { previous = next }
                    seen = seen.filter { $0.value > Date() }
                    for message in response.updates {
                        guard let action = try? box.action(message), seen[action.id] == nil else { continue }
                        seen[action.id] = action.created + 100
                        handle(action,model:model) { [weak self] result in
                            guard let self, self.generation == current, let item = try? box.receipt(result) else { return }
                            self.replies.append(item)
                        }
                    }
                    if status != "已连接 iPhone" { status = "已连接 iPhone" }
                } else if paired || restoring { throw RelayFailure.disconnected }
                // A task receipt is normally followed by opening the new
                // conversation. Do not make that first read wait an idle cycle.
                if !response.updates.isEmpty { delay = 0.20 }
                else if !acknowledgements.isEmpty { delay = 0.36 }
                else { delay = feed.following ? 0.58 : paired ? 1.6 : 1.0 }
            } catch RelayFailure.disconnected { throw RelayFailure.disconnected }
            catch {
                guard current == generation else { return }
                status = "中继暂时不可用，正在重连"
                delay = min(16,max(2,delay*2))
            }
            try await Task.sleep(nanoseconds:UInt64(delay * 1_000_000_000))
        }
    }

    /// Generate random per-connection references. Neither paths nor client thread
    /// identifiers are sent to the phone. New turns get new references.
    private func snapshot(_ model: IslandModel) -> MobileFrame? {
        var frame = MobileFrame()
        let named = model.watch.includeProject
        frame.canRead = named && readMessages
        frame.canPreview = frame.canRead && previewFiles
        frame.canAnswer = named && model.watch.replies && model.interactive
        frame.canLaunch = openShortcuts
        var next = [UUID:AgentSession]()
        let activity = model.activity
        var visible = Array(activity.prefix(30))
        if let focused = feed.key, !visible.contains(where:{ $0.id == focused }),
           let item = activity.first(where:{ $0.id == focused }) { visible.append(item) }
        var tracked = [String:UUID]()
        for item in visible {
            let ref = tasks.first { _,old in
                old.id == item.id && old.provider == item.provider && old.cwd == item.cwd &&
                old.turnID == item.turnID && old.startedAt == item.startedAt && old.isLive == item.isLive &&
                (item.isLive || old.updatedAt == item.updatedAt)
            }?.key ?? UUID()
            next[ref] = item
            let owned = model.runs.owns(item.id)
            let control = named && turnControl && item.isLive &&
                (owned ? model.runs.supportsSteering(item.id) : DesktopTurn.bundle(item) != nil)
            var task = MobileTask(ref,agent:String(item.provider.prefix(32)),
                title:named ? String((item.title ?? item.project).prefix(96)) : item.provider + " 会话",
                project:named ? String(item.project.prefix(52)) : "",state:item.state.rawValue,
                since:item.state == .working ? item.startedAt ?? item.observedAt ?? item.updatedAt : item.updatedAt,
                controllable:control)
            let thread = conversations[item.id] ?? UUID()
            task.conversation = thread
            tracked[item.id] = thread
            task.canContinue = frame.canRead && issueTasks && model.runs.continuation(item) != nil
            task.canStop = control || (owned && named && (turnControl || issueTasks))
            if named && item.origin == "iPhone" { task.status = String(item.detail.prefix(100)) }
            frame.tasks.append(task)
        }
        conversations = tracked
        tasks = next
        if frame.canRead && issueTasks {
            frame.agents = TaskAgent.allCases.filter { model.runs.clients[$0] != nil }
            var nextFolders = [UUID:URL]()
            var list = [MobileWorkspace]()
            func addFolder(_ url: URL, _ title: String) {
                guard list.count < 13, !nextFolders.values.contains(where:{ $0.path == url.path }) else { return }
                let ref = folders.first(where:{ $0.value.path == url.path })?.key ?? UUID()
                nextFolders[ref] = url
                let label = list.contains { $0.name == title } ? url.deletingLastPathComponent().lastPathComponent + " / " + title : title
                list.append(MobileWorkspace(ref,String(label.prefix(72))))
            }
            addFolder(model.runs.defaultFolder,"Jarvis Tasks")
            for item in visible where !["Hook","脚本","子任务"].contains(item.origin ?? "") {
                guard TaskAgent(rawValue:item.provider) != nil, let path = item.cwd, path.hasPrefix("/") else { continue }
                let folder = URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
                if PhoneDocument.workspace(folder,home:model.runs.home) { addFolder(folder,folder.lastPathComponent) }
            }
            folders = nextFolders
            frame.workspaces = list
        } else { folders.removeAll() }
        frame.quota = model.quotas.prefix(3).map { String($0.label.prefix(24)) + " · " + $0.remainingLabel }
        frame.events = WristEvent.visible(model.watch.events,at:Date()).map { event in
            // A card may pre-date a permission change. Redact it before resending.
            guard !named || (!frame.canAnswer && event.kind == .approval) else { return event }
            var item = WristEvent(id:event.id,kind:event.kind == .approval ? .attention : event.kind,
                agent:event.agent,project:named ? event.project : "",created:event.created,deadline:event.deadline)
            item.result = event.result
            return item
        }
        var nextLinks = [UUID:LinkTarget]()
        func add(_ target: LinkTarget, key: String) {
            let id = links.first(where:{ $0.value == target && nextLinks[$0.key] == nil })?.key ?? UUID()
            nextLinks[id] = target
            frame.shortcuts.append(MobileShortcut(id:id,key:key,title:String(target.title.prefix(52)),kind:target.kind.rawValue))
        }
        if openShortcuts {
            if model.launcherEnabled {
                for code in Keyboard.rows.joined() {
                    if let target = model.library.bindings[code], let key = Keyboard.keys[code] { add(target,key:key) }
                }
            }
            for item in model.shelf.prefix(20) { add(item.target,key:"") }
        }
        links = nextLinks
        feed.populate(&frame,model:model,files:previewFiles)
        if let previous, Date().timeIntervalSince(previous.sampled) < 22 {
            frame.sampled = previous.sampled
            if previous == frame { return nil }
            fit(&frame)
            if previous == frame { return nil }
            frame.sampled = Date()
        } else { fit(&frame) }
        return frame
    }

    // Keep the encrypted frame within the existing relay's limit even with
    // long Unicode titles, 47 bindings, a full page and a PDF preview.
    private func fit(_ frame: inout MobileFrame) {
        let encoder = JSONEncoder()
        func oversized(_ value: MobileFrame) -> Bool { ((try? encoder.encode(value).count) ?? .max) > 93300 }
        guard oversized(frame) else { return }
        frame.shortcuts = []
        if oversized(frame) { frame.events = Array(frame.events.prefix(10)) }
        if oversized(frame) { frame.detail = nil }
        if oversized(frame) { frame.preview = nil }
    }

    private func handle(_ action: MobileAction, model: IslandModel, done: @escaping (MobileReceipt) -> Void) {
        let id = action.id
        func finish(_ ok: Bool, _ text: String) { done(MobileReceipt(id,ok,text)) }
        guard model.watch.link == .phone, !model.hideProjects, action.valid() else { return finish(false,"请求过期") }
        if action.kind == .ping { return finish(true,"Mac 已回应") }
        guard let target = action.target else { return finish(false,"缺少目标") }
        switch action.kind {
        case .observe:
            guard readMessages, model.watch.includeProject,
                  action.created >= latestObservation, closedLeases[action.id] == nil,
                  let key = conversations.first(where:{ $0.value == target })?.key,
                  let current = model.activity.first(where:{ $0.id == key }) else { return finish(false,"会话不可用或没有读取权限") }
            latestObservation = action.created
            feed.start(action,item:current,files:previewFiles,model:model)
            finish(true,"已跟随会话")
        case .leave:
            // A rapid back gesture can race the preceding observe in transit.
            closedLeases = closedLeases.filter { $0.value > Date() }
            closedLeases[target] = Date()+65
            feed.stop(model,ifLease:target)
            finish(true,"已停止同步详情")
        case .preview:
            guard readMessages, model.watch.includeProject else { return finish(false,"未授权读取") }
            feed.fetch(action,reply:finish)
        case .start,.resume:
            guard issueTasks, readMessages, model.watch.includeProject else { return finish(false,"请先在 Mac 允许发起和继续任务") }
            let agent: TaskAgent
            let folder: URL
            let existing: AgentSession?
            if action.kind == .start, let selection = action.agent, let url = folders[target] {
                agent = selection; folder = url; existing = nil
            } else if action.kind == .resume, let item = tasks[target], !item.isLive, model.activity.contains(item),
                      let route = model.runs.continuation(item) {
                agent = route.0; folder = route.2; existing = item
            } else { return finish(false,"项目或会话已变化，请刷新后再试") }
            let key = existing?.id ?? agent.key + ":" + folder.path
            guard submitting.insert(key).inserted else { return finish(false,"正在提交，请勿重复发送") }
            let version = generation
            func submit(_ history: [SessionStep]) {
                guard self.generation == version else { return }
                defer { self.submitting.remove(key) }
                guard action.valid(), self.issueTasks, self.readMessages, model.watch.includeProject,
                      model.watch.link == .phone, !model.hideProjects, existing.map(model.activity.contains) ?? true
                else { return finish(false,"原会话或授权已变化，未执行") }
                do {
                    let item = try model.runs.start(agent:agent,folder:folder,existing:existing,prompt:action.text,history:history)
                    let ref = self.conversations[item.id] ?? UUID()
                    self.conversations[item.id] = ref
                    var result = MobileReceipt(action.id,true,"Mac 已启动 " + agent.rawValue)
                    result.conversation = ref
                    done(result)
                } catch { finish(false,"未能启动，请检查 Mac 上的客户端、目录或并发任务数") }
            }
            if let existing { model.mobileSteps(existing.id,submit) } else { submit([]) }
        case .approve, .deny:
            let choice = WristChoice(target,action.kind == .approve ? .once : .deny)
            model.watch.phoneChoice(choice) { result in
                let ok = result == .allowed || result == .denied
                finish(ok,result?.title ?? "已失效或需要在 Mac 上处理")
            }
        case .launch:
            guard openShortcuts, let link = links[target],
                  (model.launcherEnabled && model.library.bindings.values.contains(link)) ||
                  model.shelf.contains(where:{ $0.target == link }) else { return finish(false,"快捷方式已变更") }
            #if DEBUG
            if let previewOpen { return finish(previewOpen(link),"已验证快捷方式") }
            #endif
            guard let url = link.resolve() else { return finish(false,"引用已失效") }
            if link.kind == .file || link.kind == .folder {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return finish(true,"已请求在访达中显示")
            }
            guard (link.kind == .application && url.isFileURL && url.pathExtension == "app") ||
                  (link.kind == .website && ["https","http"].contains(url.scheme)) else { return finish(false,"不支持该目标") }
            let ok = NSWorkspace.shared.open(url)
            finish(ok,ok ? "已交给 Mac 打开" : "Mac 未能打开")
        case .transcript, .steer, .interrupt:
            guard model.watch.includeProject, let item = tasks[target],
                  let active = model.activity.first(where:{ $0.id == item.id && $0.provider == item.provider && $0.cwd == item.cwd })
            else { return finish(false,"目标会话已变更") }
            let version = generation
            if action.kind == .transcript {
                guard readMessages else { return finish(false,"未授权读取对话") }
                model.mobileSteps(active.id) { [weak self,weak model] rows in
                    guard let self, self.generation == version, self.readMessages,
                          let model, !model.hideProjects, model.watch.includeProject else { return }
                    let source = rows.isEmpty ? model.ephemeral[active.id] ?? [] : rows
                    var lines = source.filter { $0.kind == .user || $0.kind == .assistant }.suffix(10)
                        .map { MobileLine(String($0.text.prefix(640)),fromUser:$0.kind == .user) }
                    while !lines.isEmpty, ((try? JSONEncoder().encode(lines).count) ?? 9000) > 7900 { lines.removeFirst() }
                    done(MobileReceipt(id,true,lines.isEmpty ? "暂无对话片段" : "已读取最近对话",lines:lines))
                }
                return
            }
            if model.runs.owns(active.id) {
                guard turnControl || (issueTasks && action.kind == .interrupt), TurnRelay.sameTurn(item,active)
                else { return finish(false,"授权或轮次已变化") }
                let cmd: TurnCommand = action.kind == .interrupt ? .interrupt : .steer(action.text)
                return model.runs.send(cmd,item:active) { result in
                    finish(result == .sent || result == .stopping,result.message)
                }
            }
            guard turnControl, TurnRelay.sameTurn(item,active), DesktopTurn.bundle(active) != nil,
                  !activeTurns.contains(item.id), model.relay.sending[item.id] == nil else { return finish(false,"操作不可用或目标轮次已变化") }
            let command: TurnCommand = action.kind == .interrupt ? .interrupt : .steer(action.text)
            let route = TurnRelay.Route.available(active)
            let unique = model.activity.filter { $0.provider == active.provider && $0.title == active.title }.count == 1
            #if DEBUG
            if let previewCommand {
                let result = previewCommand(command,active)
                return finish(result == .sent || result == .stopping,result.message)
            }
            #endif
            activeTurns.insert(item.id)
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let result: TurnResult
                if route == .appServer, let channel = try? CodexSocket() {
                    result = CodexTurn.deliver(command,to:active,call:channel.call)
                } else if route == .desktop {
                    result = DesktopTurn.deliver(command,to:active,unique:unique)
                } else { result = .noConnection }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == version else { return }
                    self.activeTurns.remove(item.id)
                    finish([TurnResult.sent,.stopping,.submitted].contains(result),result.message)
                }
            }
        case .ping: break
        }
    }
}
