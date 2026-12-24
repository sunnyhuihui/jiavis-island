#if DEBUG
import AppKit
import Vision
import IslandCore

private final class QAResult<T> { var value: Result<T,Error>? }

extension SelfCheck {
    /// No real user state, editor or launcher. Uses the production relay and a disposable account.
    static func phone(_ folder: URL, interactive: Bool) throws {
        let suite = "app.jiavis.phone-qa." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("mobile-" + UUID().uuidString.prefix(8))
        try LocalData.ensure(root)
        let model = IslandModel(library:Library(root:root),defaults:defaults)
        let hub = model.phone
        let share = folder.appendingPathComponent("pair.txt")
        defer {
            model.watch.disconnect()
            _ = wait(for:{ !hub.revoking },seconds:12)
            defaults.removePersistentDomain(forName:suite)
            try? FileManager.default.removeItem(at:root)
            try? FileManager.default.removeItem(at:share)
        }
        func network<T>(_ body: @escaping () async throws -> T) throws -> T {
            let output = QAResult<T>()
            Task { @MainActor in
                do { output.value = .success(try await body()) }
                catch { output.value = .failure(error) }
            }
            guard wait(for:{ output.value != nil },seconds:28), let result = output.value else { throw URLError(.timedOut) }
            return try result.get()
        }
        let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("jiavis")
        let server = PromptServer(root:root,helper:helper,received:{ model.accept($0) },finished:{ model.finish($0) })
        guard server.start() else { throw CocoaError(.fileWriteUnknown) }
        defer { server.stop() }
        let profile = folder.appendingPathComponent("profile.json")
        try hub.install(profile)
        model.interactive = true
        model.banners = false
        model.launcherEnabled = true
        model.reply = { response,done in server.respond(response,completion:done) }
        let workspace = root.appendingPathComponent("Island").standardizedFileURL
        try LocalData.ensure(workspace)
        try LocalData.ensure(root.appendingPathComponent("Documents"))
        try Data("synthetic preview".utf8).write(to:workspace.appendingPathComponent("result.md"))
        let png = try Data(contentsOf:Artwork.resources.appendingPathComponent("AgentIcons/codex.png"))
        model.mobileSteps = { _, done in
            done([SessionStep(.user,"检查深色模式下的状态显示"),SessionStep(.tool,"never-shared"),
                  SessionStep(.assistant,"已检查 **灵动岛** 和通知。接下来在模拟器上验证。",attachments:[
                    .bytes("示例图片",png),.link("验收报告","result.md",false)])])
        }
        var running = AgentSession(id:"codex:"+UUID().uuidString,provider:"Codex",project:"Island",detail:"never-shared",
            state:.working,updatedAt:Date(),cwd:workspace.path,quota:[Quota(label:"5 小时",usedPercent:28),Quota(label:"7 天",usedPercent:46)])
        running.title = "检查灵动岛深色显示"
        running.startedAt = Date()-184
        running.turnID = "one"
        model.sessions = [running, AgentSession(id:"example",provider:"WorkBuddy",project:"文档整理",detail:"",state:.completed,updatedAt:Date()-350)]
        try model.library.bind(18,target:LinkTarget(website:"https://example.org",title:"开发文档"))
        model.watch.includeProject = true
        model.watch.replies = true
        hub.turnControl = true
        hub.openShortcuts = true
        hub.readMessages = true
        hub.previewFiles = true
        hub.issueTasks = true
        model.runs.useFixtures([.workbuddy:simulatedBuddy(root)],home:root)
        var commands = 0
        hub.previewCommand = { cmd,_ in commands += 1; return cmd == .interrupt ? .stopping : .sent }
        hub.previewOpen = { $0.title == "开发文档" }
        hub.start()
        guard wait(for:{ hub.invite != nil || model.watch.link == .off },seconds:15), let raw = hub.invite else {
            print("Pairing failed",hub.status); throw URLError(.cannotConnectToHost)
        }
        guard let qr = PhonePage.qr(raw), let image = qr.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let verifyQR = VNDetectBarcodesRequest()
        verifyQR.symbologies = [.qr]
        try VNImageRequestHandler(cgImage:image).perform([verifyQR])
        guard verifyQR.results?.first?.payloadStringValue == raw else { throw CocoaError(.fileReadCorruptFile) }
        print("PASS one-time QR rendered and decoded locally")
        let card = try PhoneInvite.parse(raw)
        let box = try RelayBox(card.key)
        var client: RelayAPI?
        if interactive {
            try Data(raw.utf8).write(to:share,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:share.path)
            print("MOBILE_READY"); fflush(stdout)
        } else {
            client = try network {
                let signup = try RelayAPI(card.relay)
                guard let pass = try await signup.call(.claim).credential else { throw RelayFailure.invalid }
                return try RelayAPI(card.relay.replacing(pass))
            }
        }
        guard wait(for:{ hub.paired },seconds:interactive ? 115 : 12) else { throw URLError(.timedOut) }
        model.watch.test()
        func read(_ check: @escaping (MobileFrame)->Bool) throws -> MobileFrame {
            try network {
                guard let client else { throw RelayFailure.invalid }
                for _ in 0..<25 {
                    if let text = try await client.call(.snapshot).frame {
                        let frame = try box.frame(text)
                        if frame.fresh() && check(frame) { return frame }
                    }
                    try await Task.sleep(nanoseconds:550_000_000)
                }
                throw URLError(.timedOut)
            }
        }
        func send(_ action: MobileAction) throws -> MobileReceipt {
            try network {
                guard let client else { throw RelayFailure.invalid }
                var packet = RelayPacket()
                packet.updates = [try box.action(action)]
                _ = try await client.call(.action,packet)
                for _ in 0..<25 {
                    let response = try await client.call(.snapshot)
                    if let sealed = response.updates.first(where:{$0.id == action.id.uuidString.lowercased()}) {
                        return try box.receipt(sealed)
                    }
                    try await Task.sleep(nanoseconds:450_000_000)
                }
                throw URLError(.timedOut)
            }
        }
        if client != nil {
            let frame = try read { !$0.events.isEmpty }
            let visible = String(decoding:try JSONEncoder().encode(frame),as:UTF8.self)
            precondition(!visible.contains("never-shared") && !visible.contains(root.path) && !visible.contains("example.org"))
            let task = frame.tasks[0]
            let ping = try send(MobileAction(.ping))
            let transcript = try send(MobileAction(.transcript,target:task.id))
            let steer = try send(MobileAction(.steer,target:task.id,text:"只验证"))
            let interrupt = try send(MobileAction(.interrupt,target:task.id))
            let open = try send(MobileAction(.launch,target:frame.shortcuts[0].id))
            precondition(ping.ok && steer.ok && interrupt.ok && open.ok && transcript.lines.count == 2 && commands == 2)
            model.sessions[0].turnID = "next"
            let stale = try send(MobileAction(.interrupt,target:task.id))
            precondition(!stale.ok && commands == 2)
            print("PASS Swift encrypted sync, ping, transcript, simulated steer, stop and launch, stale turn rejected")
            let lease = MobileAction(.observe,target:task.conversation!)
            let followed = try send(lease)
            precondition(followed.ok)
            let content = try read { $0.detail?.lines.count == 2 }
            let assets = content.detail!.lines.last!.assets!
            precondition(assets.count == 2 && !content.detail!.lines.contains { $0.text.contains("never-shared") })
            for asset in assets {
                let result = try send(MobileAction(.preview,target:asset.id))
                precondition(result.ok)
                let page = try read { $0.preview?.id == asset.id }
                precondition(asset.kind == .image ? page.preview?.image != nil : page.preview?.text == "synthetic preview")
            }
            model.ephemeral[running.id] = [SessionStep(.assistant,"实时增量")]
            hub.changed(running.id)
            _ = try read { $0.detail?.lines.last?.text == "实时增量" }
            let obsolete = try send(MobileAction(.observe,target:task.conversation!,now:lease.created-1))
            precondition(!obsolete.ok)
            let abandoned = MobileAction(.observe,target:task.conversation!)
            _ = try send(MobileAction(.leave,target:abandoned.id))
            let lateRead = try send(abandoned)
            precondition(!lateRead.ok)
            _ = try read { $0.detail?.conversation == task.conversation }
            _ = try send(MobileAction(.leave,target:lease.id))
            _ = try read { $0.detail == nil && $0.preview == nil }
            let expired = try send(MobileAction(.preview,target:assets[0].id))
            precondition(!expired.ok)
            print("PASS encrypted live follow, text and picture preview, idle close and stale reference refusal")
            let workspace = frame.workspaces!.first!.id
            let start = try send(MobileAction(.start,target:workspace,text:"offline fixture",agent:.workbuddy))
            guard let conversation = start.conversation else { throw URLError(.cannotCreateFile) }
            let followNew = MobileAction(.observe,target:conversation)
            _ = try send(followNew)
            _ = try read { $0.detail?.lines.last?.text == "第一段" }
            let ended = try read { $0.detail?.lines.last?.text == "第一段 · 第二段" &&
                $0.tasks.contains { $0.conversation == conversation && $0.canContinue == true } }
            let old = ended.tasks.first { $0.conversation == conversation }!
            let next = try send(MobileAction(.resume,target:old.id,text:"continue the same thread"))
            precondition(next.ok && next.conversation == conversation)
            let live = try read { $0.tasks.contains { $0.conversation == conversation && $0.canStop == true } }
            let active = live.tasks.first { $0.conversation == conversation }!
            precondition(active.id != old.id)
            let late = try send(MobileAction(.resume,target:old.id,text:"stale continue"))
            precondition(!late.ok)
            let stop = try send(MobileAction(.interrupt,target:active.id))
            precondition(stop.ok)
            _ = try read { $0.tasks.contains { $0.conversation == conversation && $0.state == "idle" } }
            hub.issueTasks = false
            hub.readMessages = false
            _ = try read { !$0.canRead && $0.detail == nil && $0.agents == nil }
            let revoked = try send(MobileAction(.start,target:workspace,text:"forbidden",agent:.workbuddy))
            precondition(!revoked.ok)
            print("PASS project-scoped agent start, incremental subprocess, same-session follow-up, stale rejection and revocation")
            fflush(stdout)
        }
        let home = root.appendingPathComponent("Island")
        try LocalData.ensure(home)
        for allow in [true,false] {
            let input = Pipe(),output = Pipe()
            let hook = Process()
            hook.executableURL = helper
            hook.arguments = ["hook",allow ? "codex" : "claude","PermissionRequest"]
            hook.currentDirectoryURL = root
            hook.environment = ["JIAVIS_TEST_ROOT":root.path]
            hook.standardInput = input
            hook.standardOutput = output
            try hook.run()
            defer { if hook.isRunning { hook.terminate() } }
            let prompt: [String:Any] = ["session_id":UUID().uuidString,"hook_event_name":"PermissionRequest",
                "cwd":home.path,"tool_name":"Bash","tool_input":["command":allow ? "git status" : "ls -la"]]
            try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:prompt))
            try input.fileHandleForWriting.close()
            guard wait(for:{ !model.pending.isEmpty }), let request = model.pending.first else { throw URLError(.cannotParseResponse) }
            if client != nil {
                _ = try read { $0.events.contains { $0.id == request.id && $0.kind == .approval } }
                let result = try send(MobileAction(allow ? .approve : .deny,target:request.id))
                precondition(result.ok)
            }
            guard wait(for:{ !hook.isRunning && model.pending.isEmpty },seconds:interactive ? 88 : 10),
                  let json = try JSONSerialization.jsonObject(with:output.fileHandleForReading.readDataToEndOfFile()) as? [String:Any],
                  let reply = json["hookSpecificOutput"] as? [String:Any], let decision = reply["decision"] as? [String:Any],
                  decision["behavior"] as? String == (allow ? "allow" : "deny") else { throw URLError(.badServerResponse) }
            print(allow ? "PASS mobile → Mac Codex Hook allow" : "PASS mobile → Mac Claude Hook deny")
            fflush(stdout)
        }
        if interactive { _ = wait(for:{FileManager.default.fileExists(atPath:folder.appendingPathComponent("finish").path)},seconds:190) }
        model.hideProjects = true
        precondition(!hub.paired && model.watch.link == .off && !hub.readMessages && !hub.turnControl)
        print("PASS privacy disconnect")
    }
}
#endif
