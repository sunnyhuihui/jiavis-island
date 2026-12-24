import Foundation
import IslandCore

/// Resolve specific installed clients, never a binary in the current project.
struct AgentInstallation {
    let executable: URL
    var prefix = [String]()
    var environment = [String:String]()
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let manager = FileManager.default
    private static func latest(_ folder: String) -> [URL] {
        ((try? manager.contentsOfDirectory(at:home.appendingPathComponent(folder),includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.lastPathComponent.range(of:#"^v?\d+\.\d+\.\d+(-\d+)?$"#,options:.regularExpression) != nil }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent,options:.numeric) == .orderedDescending }
            .map { $0.appendingPathComponent("bin") }
    }

    static func discover() -> [TaskAgent:Self] {
        let system = ["/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin","/usr/sbin","/sbin"].map { URL(fileURLWithPath:$0) }
        let node = latest(".nvm/versions/node")
        let local = home.appendingPathComponent(".local/bin")
        var result = [TaskAgent:Self]()
        let bins = [local] + node + system
        let base = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin"
        let codex = [base,"/Applications/Codex.app/Contents/Resources"].map { URL(fileURLWithPath:$0) } + bins
        if let url = codex.map({ $0.appendingPathComponent("codex") }).first(where:{ manager.isExecutableFile(atPath:$0.path) }) {
            result[.codex] = Self(executable:url)
        }
        let buddy = URL(fileURLWithPath:"/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs")
        if manager.isReadableFile(atPath:buddy.path),
           let runtime = (latest(".workbuddy/binaries/node/versions") + bins).map({ $0.appendingPathComponent("node") })
            .first(where:{ manager.isExecutableFile(atPath:$0.path) }) {
            result[.workbuddy] = Self(executable:runtime,prefix:[buddy.path],
                                     environment:["CODEBUDDY_CONFIG_DIR":home.appendingPathComponent(".workbuddy").path])
        }
        if let url = ([home.appendingPathComponent(".gemini/bin")] + bins).map({ $0.appendingPathComponent("agy") })
            .first(where:{ manager.isExecutableFile(atPath:$0.path) }) {
            result[.antigravity] = Self(executable:url)
        }
        let path = bins.map(\.path).joined(separator:":")
        let clean = ProcessInfo.processInfo.environment.filter { ["HOME","USER","LOGNAME","LANG","SHELL","TMPDIR"].contains($0.key) }
        for key in Array(result.keys) {
            result[key]?.environment.merge(clean) { first,_ in first }
            result[key]?.environment["PATH"] = path
        }
        return result
    }

    static func arguments(_ agent: TaskAgent, resume: String?) -> [String] {
        switch agent {
        case .codex: return ["app-server","--listen","stdio://"]
        case .workbuddy:
            return ["--print","--output-format","stream-json","--verbose","--include-partial-messages",
                    "--permission-mode","default"] + (resume.map { ["--resume",$0] } ?? [])
        case .antigravity:
            return ["--input-format","stream-json","--output-format","stream-json","--disable-slash-commands","--sandbox"]
                + (resume.map { ["--conversation",$0] } ?? [])
        }
    }
}

/// One child per explicitly submitted task. Prompt text goes through stdin
/// only. No shell, terminal keystrokes, web listener or global process control.
final class AgentProcess {
    typealias Row = [String:Any]
    typealias Event = AgentWire.Output
    private let child = Process()
    private let input = Pipe(), output = Pipe()
    private let queue = DispatchQueue(label:"app.jiavis.island.agent",qos:.userInitiated)
    private let agent: TaskAgent
    private let prompt: String
    private let cwd: URL
    private let resume: String?
    private var wire: AgentWire
    private var finished = false
    private var stopping = false
    private var pending = [Int:(Bool)->Void]()
    private var order = 10
    private let receive: (Event) -> Void
    private var timeout: DispatchWorkItem?

    init(_ binary: AgentInstallation, agent: TaskAgent, cwd: URL, resume: String?, prompt: String,
         receive: @escaping (Event) -> Void) {
        self.agent = agent
        self.prompt = prompt
        self.cwd = cwd
        self.resume = resume
        self.receive = receive
        wire = AgentWire(agent)
        if let resume { wire.bind(resume) }
        child.executableURL = binary.executable
        child.environment = binary.environment
        child.currentDirectoryURL = cwd
        child.arguments = binary.prefix + AgentInstallation.arguments(agent,resume:resume)
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
    }

    func start() throws {
        guard resume.map(AgentWire.validID) ?? true else { throw RelayFailure.invalid }
        // A login error may close stdin before we send the first request.
        // Keep that failure local to this descriptor, not the whole Mac app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        try child.run()
        let timer = DispatchWorkItem { [weak self] in self?.finish(.failed("任务超过两小时，已停止本次进程")) }
        timeout = timer
        queue.asyncAfter(deadline:.now()+7200,execute:timer)
        queue.async { [self] in
            do {
                switch agent {
                case .codex:
                    try call(1,"initialize",["clientInfo":["name":"jiavis_island","version":"1.0"]])
                case .workbuddy:
                    try input.fileHandleForWriting.write(contentsOf:Data((prompt+"\n").utf8))
                    try input.fileHandleForWriting.close()
                case .antigravity:
                    try write(["event":"user","message":["content":prompt]])
                    try input.fileHandleForWriting.close()
                }
            } catch { finish(.failed("客户端没有接收指令")) }
        }
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            var buffer = Data()
            let file = output.fileHandleForReading
            while true {
                let bytes = file.availableData
                if bytes.isEmpty { break }
                buffer.append(bytes)
                while let end = buffer.firstIndex(of:10) {
                    let line = buffer[..<end]
                    queue.sync { consume(line) }
                    buffer.removeSubrange(...end)
                }
                if buffer.count > 16*1024*1024 {
                    queue.sync { finish(.failed("单条事件过大，已停止接收")) }
                    return
                }
            }
            queue.sync {
                if !buffer.isEmpty { consume(buffer) }
                finish(stopping ? .cancelled : .failed("未收到完成回执，请检查 \(agent.rawValue) 的登录和权限"))
            }
        }
    }

    private func write(_ value: Row) throws {
        try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:value)+Data([10]))
    }
    private func call(_ id: Int, _ method: String, _ params: Row) throws {
        try write(["id":id,"method":method,"params":params])
    }

    private func consume(_ data: Data) {
        guard !finished, let row = try? JSONSerialization.jsonObject(with:data) as? Row else { return }
        if agent == .codex, let id = row["id"] {
            do { try codex(id,row) }
            catch { finish(.failed("Codex 连接中断，请核对原会话")) }
            return
        }
        for event in wire.read(row) {
            switch event {
            case .completed,.cancelled,.failed: finish(stopping ? .cancelled : event)
            default: emit(event)
            }
        }
    }

    private func codex(_ id: Any, _ row: Row) throws {
        if let method = row["method"] as? String {
            // Never grant extra permissions or answer a question on behalf of the user.
            if ["item/commandExecution/requestApproval","item/fileChange/requestApproval"].contains(method) {
                try write(["id":id,"result":["decision":"decline"]])
            } else if method == "item/permissions/requestApproval" {
                try write(["id":id,"result":["permissions":Row(),"scope":"turn"]])
            } else {
                try write(["id":id,"error":["code":-32601,"message":"This request needs the desktop client."]])
            }
            emit(.progress("请求需要在原客户端确认"))
            return
        }
        guard let number = id as? Int else { return }
        let result = row["result"] as? Row
        if let reply = pending.removeValue(forKey:number) { reply(result != nil); return }
        guard let result else {
            finish(.failed(number == 2 && resume != nil ? "无法继续原会话，未另开任务" : "Codex 拒绝了请求，请检查本机配置"))
            return
        }
        switch number {
        case 1:
            try write(["method":"initialized"])
            var options: Row = ["cwd":cwd.path,"approvalPolicy":"on-request","sandbox":"workspace-write"]
            if let resume { options["threadId"] = resume; options["excludeTurns"] = true }
            try call(2,resume == nil ? "thread/start" : "thread/resume",options)
        case 2:
            guard let thread = result["thread"] as? Row, let key = thread["id"] as? String, AgentWire.validID(key),
                  resume == nil || key == resume else { return finish(.failed("会话不匹配，未发送")) }
            if let status = thread["status"] as? Row, status["type"] as? String == "active" {
                return finish(.failed("原会话仍在进行，未重复提交"))
            }
            wire.bind(key)
            emit(.session(key))
            try call(3,"turn/start",["threadId":key,"input":[["type":"text","text":prompt]]])
        case 3:
            if let turn = result["turn"] as? Row, let thread = wire.thread {
                for event in wire.read(["method":"turn/started","params":["threadId":thread,"turn":turn]]) { emit(event) }
            }
        default: break
        }
    }

    func control(_ command: TurnCommand, done: @escaping (TurnResult) -> Void) {
        queue.async { [self] in
            func reply(_ value: TurnResult) { DispatchQueue.main.async { done(value) } }
            guard !finished, !stopping, command.valid else { return reply(.changed) }
            if command == .interrupt && (agent != .codex || wire.turn == nil) {
                stopping = true
                finish(.cancelled)
                return reply(.stopping)
            }
            guard agent == .codex, let thread = wire.thread, let turn = wire.turn else { return reply(.noConnection) }
            order += 1
            let id = order
            pending[id] = { [weak self] ok in
                if ok && command == .interrupt { self?.stopping = true }
                reply(ok ? (command == .interrupt ? .stopping : .sent) : .changed)
            }
            do {
                switch command {
                case .interrupt: try call(id,"turn/interrupt",["threadId":thread,"turnId":turn])
                case .steer(let value):
                    try call(id,"turn/steer",["threadId":thread,"expectedTurnId":turn,"input":[["type":"text","text":value]]])
                }
            } catch { pending.removeValue(forKey:id)?(false) }
            queue.asyncAfter(deadline:.now()+4) { [weak self] in self?.pending.removeValue(forKey:id)?(false) }
        }
    }

    private func emit(_ value: Event) { DispatchQueue.main.async { [receive] in receive(value) } }

    private func finish(_ value: Event) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        timeout = nil
        for reply in pending.values { reply(false) }
        pending.removeAll()
        try? input.fileHandleForWriting.close()
        let child = child
        if child.isRunning {
            if value == .cancelled {
                child.terminate()
            } else {
                queue.asyncAfter(deadline:.now()+1) {
                    if child.isRunning { child.terminate() }
                }
            }
        }
        emit(value)
    }

    func shutdown() { queue.async { [self] in finish(.cancelled) } }
}
