import Foundation
import IslandCore

/// In-memory overlays for turns launched here. When the desktop client starts
/// a later turn it reclaims the row. No duplicate copy of a transcript on disk.
final class PhoneRuns {
    private final class Run {
        var item: AgentSession
        let agent: TaskAgent
        var native: String?
        var child: AgentProcess?
        var prior: [SessionStep]
        var messages = [(id:String,text:String,date:Date)]()
        var cached = [SessionStep]()
        var flushing = false
        init(_ item: AgentSession, agent: TaskAgent, native: String?, prior: [SessionStep]) {
            self.item = item
            self.agent = agent
            self.native = native
            self.prior = prior
        }
        var original: String? { native.map { agent.key + ":" + $0 } }
        var rendered: [SessionStep] {
            // Redact the changing message once per display update. Completed
            // rows are shared across the local detail and the phone feed.
            while cached.count < messages.count {
                let part = messages[cached.count]
                cached.append(SessionStep(.assistant,part.text,date:part.date))
            }
            return prior + cached
        }
    }

    private weak var model: IslandModel?
    private var runs = [String:Run]()
    private(set) var clients = [TaskAgent:AgentInstallation]()
    private(set) var home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    var defaultFolder: URL { home.appendingPathComponent("Documents/Jarvis Tasks") }
    init(_ model: IslandModel) { self.model = model }

    func scan() { clients = AgentInstallation.discover() }
    #if DEBUG
    func useFixtures(_ values: [TaskAgent:AgentInstallation], home: URL) { clients = values; self.home = home.standardizedFileURL }
    #endif

    func stopAll() {
        for run in runs.values { run.child?.shutdown() }
        runs.removeAll()
        updateVisibility()
    }

    func owns(_ id: String) -> Bool { runs[id]?.child != nil }
    func supportsSteering(_ id: String) -> Bool { runs[id]?.agent == .codex && runs[id]?.item.turnID != nil }
    func isLocal(_ id: String) -> Bool { runs.values.contains { $0.original == id } }
    func rows(_ id: String, fallback: [SessionStep]) -> [SessionStep] { runs[id]?.rendered ?? fallback }

    func overlay(_ sessions: [AgentSession]) -> [AgentSession] {
        guard !runs.isEmpty else { return sessions }
        let hidden = Set(runs.values.compactMap(\.original))
        return (sessions.filter { !hidden.contains($0.id) && runs[$0.id] == nil } + runs.values.map(\.item))
            .sorted(by:AgentState.ordered)
    }

    func reconcile(_ sessions: [AgentSession]) {
        for (id,run) in runs where run.child == nil {
            let age = Date().timeIntervalSince(run.item.updatedAt)
            if age > 86400 || sessions.contains(where:{ item in
                item.id == run.original && (item.startedAt ?? .distantPast) > run.item.updatedAt
            }) { runs[id] = nil }
        }
    }

    private func nativeID(_ item: AgentSession, _ agent: TaskAgent) -> String? {
        if let run = runs[item.id] { return run.native }
        guard item.id.hasPrefix(agent.key + ":"), AgentWire.validID(item.sessionID),
              !["子任务","脚本","Hook"].contains(item.origin ?? ""),
              agent != .antigravity || item.origin == "Antigravity CLI" else { return nil }
        return item.sessionID
    }

    func continuation(_ item: AgentSession) -> (TaskAgent,String,URL)? {
        guard !item.isLive, item.state == .completed || item.state == .failed || item.detail == "已中断",
              let agent = TaskAgent(rawValue:item.provider), clients[agent] != nil,
              let native = nativeID(item,agent) else { return nil }
        if let path = item.cwd, path.hasPrefix("/") {
            let folder = URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
            if PhoneDocument.workspace(folder,home:home) { return (agent,native,folder) }
        }
        // Never substitute a different working directory when resuming.
        return nil
    }

    func send(_ command: TurnCommand, item: AgentSession, done: @escaping (TurnResult) -> Void) {
        guard let run = runs[item.id], TurnRelay.sameTurn(item,run.item), let child = run.child else { return done(.changed) }
        child.control(command) { [weak self,weak run] result in
            if case .steer(let text) = command, result == .sent, let run {
                run.prior = Array(run.rendered.suffix(39)) + [SessionStep(.user,text,date:Date())]
                run.messages.removeAll()
                run.cached.removeAll()
                self?.publish(run)
            }
            done(result)
        }
    }

    func start(agent: TaskAgent, folder: URL, existing: AgentSession?, prompt: String,
               history: [SessionStep]) throws -> AgentSession {
        guard let binary = clients[agent], runs.values.filter({ $0.child != nil }).count < 3,
              PhoneDocument.workspace(folder,home:home), folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.path,
              !prompt.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("/") || agent != .workbuddy
        else { throw RelayFailure.invalid }
        let native = existing.flatMap { continuation($0)?.1 }
        guard existing == nil || native != nil else { throw RelayFailure.invalid }
        if folder.path == defaultFolder.path && !FileManager.default.fileExists(atPath:folder.path) {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        let props = try folder.resourceValues(forKeys:[.isDirectoryKey,.volumeIsLocalKey,.isSymbolicLinkKey])
        guard props.isDirectory == true, props.volumeIsLocal == true, props.isSymbolicLink != true,
              folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.path else { throw RelayFailure.invalid }
        let id = existing?.id ?? "phone:" + UUID().uuidString
        let history = runs[id]?.rendered ?? history
        let question = SessionStep(.user,prompt,date:Date())
        var item = AgentSession(id:id,provider:agent.rawValue,project:folder.lastPathComponent,
                                detail:"正在连接客户端",state:.working,updatedAt:Date(),cwd:folder.path,origin:"iPhone")
        item.title = existing?.title ?? String(question.text.split(whereSeparator:\.isWhitespace).joined(separator:" ").prefix(80))
        item.startedAt = item.updatedAt
        let prior = Array(history.filter { $0.kind == .user || $0.kind == .assistant }.suffix(39))
        let run = Run(item,agent:agent,native:native,prior:prior + [question])
        let process = AgentProcess(binary,agent:agent,cwd:folder,resume:native,prompt:prompt) { [weak self,weak run] change in
            guard let self, let run, self.runs[id] === run else { return }
            self.apply(change,to:run)
        }
        try process.start()
        run.child = process
        if runs.count >= 12, let oldest = runs.values.filter({ $0.child == nil }).min(by:{ $0.item.updatedAt < $1.item.updatedAt }) {
            runs[oldest.item.id] = nil
        }
        runs[id] = run
        publish(run)
        return item
    }

    private func apply(_ event: AgentWire.Output, to run: Run) {
        guard run.child != nil else { return }
        switch event {
        case .session(let id): run.native = id; run.item.detail = "正在处理"
        case .turn(let id): run.item.turnID = id; run.item.detail = "正在处理"
        case .progress(let status): run.item.detail = status
        case .delta(let part,let text),.message(let part,let text):
            if run.messages.last?.id != part { run.messages.append((part,"",Date())) }
            if run.messages.count > 40 {
                run.messages.removeFirst()
                if !run.cached.isEmpty { run.cached.removeFirst() }
            }
            let index = run.messages.count - 1
            if run.cached.count > index { run.cached.removeLast() }
            if case .message = event { run.messages[index].text = "" }
            run.messages[index].text += text
            if run.messages[index].text.utf8.count > 384000 {
                run.messages[index].text = "…\n" + String(run.messages[index].text.suffix(94000))
            }
            run.item.detail = "正在输出"
        case .failed(let why): run.item.detail = why; run.item.state = .failed
        case .cancelled: run.item.detail = "已中断"; run.item.state = .idle
        case .completed: run.item.detail = "本轮结束"; run.item.state = .completed
        }
        run.item.updatedAt = Date()
        if !run.item.isLive {
            run.child = nil
            publish(run)
            model?.notify([run.item])
        } else if !run.flushing {
            run.flushing = true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.09) { [weak self,weak run] in
                guard let self, let run, self.runs[run.item.id] === run else { return }
                run.flushing = false
                if run.item.isLive { self.publish(run) }
            }
        }
    }

    private var showingRun = false
    private func updateVisibility() {
        let live = runs.values.contains { $0.item.isLive }
        guard live != showingRun else { return }
        showingRun = live
        if let model, model.hideIdleIsland || model.crownVisibility == .active { model.resize() }
    }

    private func publish(_ run: Run) {
        updateVisibility()
        model?.objectWillChange.send()
        model?.phone.changed(run.item.id)
    }
}
