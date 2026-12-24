#if DEBUG
import AppKit
import IslandCore

extension SelfCheck {
    private static func checkAnimation() {
        for buddy in [false,true] {
            let day = MascotArt.body(buddy:buddy,night:false)
            let night = MascotArt.body(buddy:buddy,night:true)
            precondition(day != nil && night != nil && day !== night)
            for expression in MascotArt.Expression.allCases {
                let face = MascotArt.face(buddy:buddy,expression:expression)
                precondition(face?.representations.first?.pixelsWide == 192)
            }
        }
        precondition(MascotArt.menuIcon.size == NSSize(width:19,height:19))
        let scene = FaceView(frame:NSRect(x:0,y:0,width:28,height:28))
        scene.update(image:nil,buddy:true,night:false,animate:true,expression:.work)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:28,height:28),styleMask:.borderless,
                              backing:.buffered,defer:false)
        window.contentView = scene
        scene.layoutSubtreeIfNeeded()
        let eyes = scene.subviews.compactMap(\.layer).first { $0.animation(forKey:"blink") != nil }
        precondition(eyes?.anchorPoint == CGPoint(x:0.5,y:0.5),"blink must stay centered on the face")
        precondition(eyes?.frame == scene.bounds,"no shift at rest")
        let layers = scene.subviews.compactMap { $0 as? NSImageView }
        precondition(layers.count == 2 && layers[1].image === MascotArt.face(buddy:true,expression:.work))
        scene.update(image:nil,buddy:false,night:true,animate:false,expression:.wait)
        precondition(layers[0].image === MascotArt.body(buddy:false,night:true))
        precondition(layers[1].image === MascotArt.face(buddy:false,expression:.wait))
        precondition(eyes?.animation(forKey:"blink") == nil,"disabled motion must stay still")
        scene.update(image:nil,buddy:false,night:true,animate:true,expression:.sleep)
        precondition(layers[1].image === MascotArt.face(buddy:false,expression:.sleep))
        precondition(layers.allSatisfy { $0.layer?.animationKeys()?.isEmpty != false },"idle companions must stop animating")
        let custom = NSImage(size:NSSize(width:24,height:24))
        scene.update(image:custom,buddy:false,night:false,animate:true,expression:.work)
        precondition(layers[0].image === custom && layers[1].image == nil,"never draw eyes over a custom avatar")
        print("✓ Jarvis 01 · 昼夜分层、三种表情、节能静止、自定义头像和菜单栏图标")
        window.contentView = nil
    }

    private static func checkTurnControls(_ model: IslandModel) {
        let id = UUID().uuidString.lowercased()
        var row = AgentSession(id:"codex:" + id,provider:"Codex",project:"Test",detail:"",state:.working,updatedAt:Date())
        row.turnID = "fixture"
        row.title = "Test thread"
        precondition(DesktopTurn.matches(row,document:URL(string:"codex://threads/"+id),title:"",unique:false))
        precondition(!DesktopTurn.matches(row,document:URL(string:"codex://threads/other"),title:"Test thread",unique:true))
        precondition(!DesktopTurn.matches(row,document:URL(string:"https://example.org/threads/"+id),title:"Test thread",unique:true))
        precondition(!DesktopTurn.matches(row,document:nil,title:"Test thread",unique:false))
        precondition(!DesktopTurn.matches(row,document:nil,title:"Test",unique:true))
        precondition(DesktopTurn.matches(row,document:nil,title:"Test  thread",unique:true))
        precondition(DesktopTurn.emptyEditor("\u{feff}\n",provider:"WorkBuddy"))
        precondition(!DesktopTurn.emptyEditor("草稿",provider:"WorkBuddy") && !DesktopTurn.emptyEditor(" ",provider:"Codex"))
        let long = String(repeating:"x",count:8193)
        model.relay.edit(row.id,long)
        precondition(model.relay.drafts[row.id] == long && !TurnCommand.steer(long).valid)
        precondition(!TurnCommand.steer(" \n").valid && !TurnCommand.steer(String(repeating:"字",count:2800)).valid)

        var calls = [String]()
        func respond(_ name: String, _ args: [String:Any]) throws -> [String:Any] {
            calls.append(name)
            if name == "thread/loaded/list" {
                if args["cursor"] == nil { return ["data":["other"],"nextCursor":"next"] }
                return ["data":[id]]
            }
            precondition(args["threadId"] as? String == id)
            if name == "turn/steer" {
                precondition(args["expectedTurnId"] as? String == "fixture")
                precondition(args["input"] as? [[String:String]] == [["type":"text","text":"请先检查"]])
                return ["turnId":"fixture"]
            }
            precondition(name == "turn/interrupt" && args["turnId"] as? String == "fixture")
            return [:]
        }
        precondition(CodexTurn.deliver(.steer("请先检查"),to:row,call:respond) == .sent)
        precondition(CodexTurn.deliver(.interrupt,to:row,call:respond) == .stopping && calls.count == 6)
        let fail = CodexTurn.deliver(.interrupt,to:row) { name,_ in
            calls.append(name)
            if name == "thread/loaded/list" { return ["data":[id]] }
            throw CodexSocket.Failure.disconnected
        }
        precondition(fail == .uncertain && calls.count == 8,"no second interrupt after an ambiguous response")
        let missing = CodexTurn.deliver(.interrupt,to:row) { name,_ in
            precondition(name == "thread/loaded/list")
            return ["data":["other"]]
        }
        precondition(missing == .noConnection)
        var other = row
        other.turnID = "different"
        precondition(!TurnRelay.sameTurn(row,other))
        model.sessions = [other]
        model.selected = row
        model.relay.dispatch(.interrupt,item:row,route:.appServer,model:model)
        precondition(model.relay.sending.isEmpty)
        other.origin = "脚本"
        precondition(!CodexTurn.eligible(other) && DesktopTurn.bundle(other) == nil)
        other = row
        other.state = .completed
        precondition(CodexTurn.deliver(.interrupt,to:other,call:respond) == .changed && calls.count == 8)
        model.sessions = []
        model.selected = nil
        model.relay.clear()
        print("✓ 指引校验线程和轮次、已有草稿与重名保护，回执不明时不重试")
    }

    private static func checkTrust(root: URL) throws {
        let suite = "app.jiavis.trust.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let model = IslandModel(library:Library(root:root), defaults:defaults)
        model.interactive = true
        model.banners = false
        model.sound = false
        model.systemAlerts = false
        var sent = [AgentDecision]()
        model.reply = { answer,done in sent.append(answer); done(true) }
        func request(_ id:String, _ cmd:String = "swift test", _ path:String? = nil,
                     provider:String = "codex") -> AgentRequest {
            AgentRequest.hook(provider:provider,event:"PermissionRequest",row:[
                "hook_event_name":"PermissionRequest","tool_name":"Bash","session_id":id,
                "cwd":path ?? root.path,"tool_input":["command":cmd]])!
        }
        let first = request("1")
        model.sessions = [first.session]
        model.accept(first)
        precondition(sent.isEmpty && model.pending == [first],"manual by default")
        model.enableTrust(first.session)
        precondition(sent.first?.action == .once && sent.first?.id == first.id && model.pending.isEmpty)
        let same = request("1","swift build")
        model.accept(same)
        precondition(sent.last?.id == same.id && sent.count == 2 && model.trustCount(first.session) == 2)
        for other in [request("2"),request("1","pwd","/tmp/other"),request("1",provider:"claude"),
                      request("1","sudo echo test"),request("1","security find-generic-password"),
                      request("1","登录确认"),request("1","sign in")] {
            model.accept(other)
            precondition(model.pending.contains(other),"identity, directory or credentials cannot match")
            model.finish(other.id)
        }
        let claude = request("s",provider:"claude")
        model.enableTrust(claude.session)
        let q: [String:Any] = ["cwd":root.path,"session_id":"s","tool_name":"AskUserQuestion",
            "hook_event_name":"PreToolUse","tool_input":["questions":[["question":"Which?"]]]]
        let ask = AgentRequest.hook(provider:"claude",event:"PreToolUse",row:q)!
        model.accept(ask)
        precondition(model.pending == [ask] && sent.count == 2,"no fabricated answers")
        model.finish(ask.id)
        model.endTrust(first.session)
        model.accept(request("1"))
        precondition(sent.count == 2 && model.pending.count == 1,"revoke immediately")
        model.relay.edit(first.session.id,"draft")
        model.hideProjects = true
        precondition(model.relay.drafts.isEmpty)
        precondition(model.trusted.isEmpty && model.pending.isEmpty)
        precondition(IslandModel(library:model.library,defaults:defaults).trusted.isEmpty,"never persist trust")
        print("✓ Session trust is explicit, isolated, revocable and never answers questions")
    }

    static func checkModel(_ base: URL, _ defaults: UserDefaults) throws {
        let root = base.appendingPathComponent("presentation").resolvingSymlinksInPath()
        try LocalData.ensure(root)
        let model = IslandModel(library:Library(root:root),defaults:defaults)
        checkAnimation()
        precondition(model.showFaces && !model.hidePanel)
        model.crownVisibility = .active
        model.hideIdleIsland = true
        let restarted = IslandModel(library:model.library,defaults:defaults)
        precondition(restarted.hidePanel && !restarted.showFaces)
        var resizes = 0
        restarted.resize = { resizes += 1 }
        let job = AgentSession(id:"test",provider:"Codex",project:"Example",detail:"",state:.working,updatedAt:Date())
        restarted.sessions = [job]
        precondition(restarted.showFaces && !restarted.hidePanel && resizes == 1)
        restarted.crownVisibility = .hidden
        precondition(!restarted.showFaces && restarted.working == 1 && !restarted.hidePanel)
        restarted.sessions[0].state = .waiting
        precondition(restarted.waiting == 1 && !restarted.hidePanel)
        restarted.sessions[0].state = .completed
        precondition(restarted.hidePanel)
        restarted.toast = job
        precondition(!restarted.hidePanel)
        restarted.toast = nil
        restarted.expanded = true
        precondition(!restarted.hidePanel)
        model.crownVisibility = .always
        model.hideIdleIsland = false
        print("✓ 刘海头像、空闲隐藏、重启恢复、提醒与待确认")
        checkTurnControls(model)
        let sample = root.appendingPathComponent("avatar-sample.png")
        let picture = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:800,pixelsHigh:400,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        try picture.representation(using:.png,properties:[:])!.write(to:sample)
        precondition(InlinePicture.Source.file(sample).load()?.width == 800)
        precondition(InlinePicture.Source.mayPreview(root.appendingPathComponent(".codex/attachments/one/image.png"),home:root))
        precondition(!InlinePicture.Source.mayPreview(root.appendingPathComponent(".codex/auth/image.png"),home:root))
        precondition(!InlinePicture.Source.mayPreview(root.appendingPathComponent(".codex/attachments/.private/image.png"),home:root))
        precondition(!InlinePicture.Source.mayPreview(URL(fileURLWithPath:"/Volumes/Share/item.png")))
        let alias = root.appendingPathComponent("shortcut.png")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:sample)
        precondition(InlinePicture.Source.file(alias).load() == nil)
        for name in Bridge.providers.keys where name != "custom" {
            precondition(model.artwork.icon(name) != nil,"missing packaged icon for \(name)")
        }
        try model.artwork.set(sample,for:"jarvis")
        try model.artwork.set(sample,for:"claude")
        let restored = Artwork(root:root)
        precondition(restored.personal["jarvis"]?.size == NSSize(width:256,height:128))
        precondition(restored.personal["claude"] != nil && restored.personal["buddy"] == nil)
        try Data("invalid".utf8).write(to:sample)
        do { try restored.set(sample,for:"jarvis"); preconditionFailure("bad raster") } catch {}
        do { try restored.set(nil,for:"../jarvis"); preconditionFailure("bad avatar path") } catch {}
        let handle = try FileHandle(forWritingTo:sample)
        try handle.truncate(atOffset:16*1024*1024+1)
        try handle.close()
        do { try restored.set(sample,for:"jarvis"); preconditionFailure("oversized raster") } catch {}
        precondition(Artwork(root:root).personal["jarvis"] != nil)
        try restored.set(nil,for:"jarvis")
        precondition(Artwork(root:root).personal["jarvis"] == nil)
        try restored.set(nil,for:"claude")
        precondition(Artwork(root:root).icon("claude") != nil)
        let oldMode = model.mascotStyle
        precondition(oldMode == .duo)
        model.mascotStyle = .automatic
        precondition(IslandModel(library:Library(root:root),defaults:defaults).mascotStyle == .automatic)
        model.mascotStyle = oldMode
        print("✓ 10 个 Agent 图标、自定义图像缩放与重载、错误输入、默认恢复和头像模式")

        var answers = [AgentDecision.Action]()
        model.reply = { answer,finish in answers.append(answer.action); finish(true) }
        try checkTrust(root:model.library.root)
        let row = ["session_id":"sample","cwd":root.path]
        let request = AgentRequest.question(provider:"deepseek",row:row,data:Data(#"{"question":"Help?"}"#.utf8))!
        precondition(!model.interactive)
        model.accept(request)
        precondition(model.pending.isEmpty && answers == [.handoff],"off by default")
        model.interactive = true
        model.expanded = true
        model.accept(request)
        precondition(model.waiting == 1 && model.visible.first?.id == "deepseek:sample")
        var late: (([SessionStep],Bool) -> Void)?
        model.inspect = { id,_,_,result in if id != nil { late = result } }
        model.openSession(request.session)
        late?([SessionStep(.assistant,"text")],true)
        precondition(model.transcript.count == 1 && model.locked && model.hasEarlier)
        let entry = AgentRequest.entry(provider:"deepseek",row:row,kind:.user,text:"local")!
        for _ in 0..<50 { model.accept(entry) }
        precondition(model.ephemeral[request.session.id]?.count == 40,"bounded script messages")
        model.hideProjects = true
        late?([SessionStep(.assistant,"stale")],true)
        model.accept(entry)
        precondition(model.ephemeral.isEmpty && model.transcript.isEmpty && !model.hasEarlier && model.pending.isEmpty &&
                     model.selected == nil && answers.dropLast().last == .handoff,"privacy cancels and discards")
        model.hideProjects = false
        model.interactive = false
        print("✓ 默认关闭回复、详情按需加载、隐私模式清除请求与拦截迟到消息")
    }

    /// Real helper + socket, synthetic prompts only, no agent or user configuration.
    static func checkReplies(_ base: URL) throws {
        let root = base.appendingPathComponent("interactive").resolvingSymlinksInPath()
        try LocalData.ensure(root)
        let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("jiavis")
        var pending = [String:AgentRequest]()
        var finished = Set<UUID>()
        let server = PromptServer(root:root,helper:helper,received:{ pending[$0.session.id] = $0 },
                                  finished:{ finished.insert($0) })
        precondition(server.start(),"socket bind")
        defer { server.stop() }
        let second = PromptServer(root:root,helper:helper,received:{ _ in },finished:{ _ in })
        precondition(!second.start(),"leave a live socket alone")
        typealias Row = [String:Any]
        func start(_ args: [String], _ row: Row) throws -> (Process,Pipe) {
            let task = Process()
            task.executableURL = helper
            task.currentDirectoryURL = root
            task.environment = ["JIAVIS_TEST_ROOT":root.path]
            task.arguments = args
            let input = Pipe(), output = Pipe()
            task.standardInput = input
            task.standardOutput = output
            try task.run()
            try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:row))
            try input.fileHandleForWriting.close()
            return (task,output)
        }
        func result(_ process: (Process,Pipe)) throws -> Row {
            precondition(wait { !process.0.isRunning } && process.0.terminationStatus == 0,"helper did not return")
            let value = try JSONSerialization.jsonObject(with:process.1.fileHandleForReading.readDataToEndOfFile()) as! Row
            return value["hookSpecificOutput"] as? Row ?? value
        }

        let tool: Row = ["session_id":"one","hook_event_name":"PermissionRequest","cwd":root.path,"tool_name":"Bash",
                         "tool_input":["command":"echo private-command"]]
        let question: Row = ["question":"private-question","options":[["label":"One"],["label":"Two"]],"multiSelect":false]
        let ask: Row = ["session_id":"two","hook_event_name":"PreToolUse","cwd":root.path,"tool_name":"AskUserQuestion",
                        "tool_input":["questions":[question],"metadata":["key":"value"]]]
        let command = try start(["hook","codex","PermissionRequest"],tool)
        let answer = try start(["hook","claude","PreToolUse"],ask)
        let custom = try start(["ask","deepseek","three"],question)
        precondition(wait { pending.count == 3 },"expected three independent prompt connections")
        let one = pending["codex:one"]!, two = pending["claude:two"]!, three = pending["deepseek:three"]!
        precondition(one.input.contains("private-command") && one.document == nil && two.questions[0].options?.count == 2)
        server.respond(AgentDecision(three.id,.answer,answers:["private-question":"Two"]))
        server.respond(AgentDecision(two.id,.answer,answers:["private-question":"private-custom"]))
        server.respond(AgentDecision(one.id,.deny,reason:"private-reason"))
        let denied = try result(command)["decision"] as? [String:String]
        precondition(denied == ["behavior":"deny","message":"private-reason"])
        let row = try result(answer)
        let updated = row["updatedInput"] as? Row
        precondition(row["permissionDecision"] as? String == "allow" && updated?["metadata"] != nil &&
            (updated?["answers"] as? [String:String])?["private-question"] == "private-custom")
        let output = try result(custom)
        precondition(output["answer"] as? String == "Two")
        var replayed: Bool?
        server.respond(AgentDecision(one.id,.once)) { replayed = $0 }
        precondition(wait { replayed == false && finished.count == 3 },"one decision per request")
        let allow = try start(["hook","codex","PermissionRequest"],tool)
        precondition(wait { pending["codex:one"]?.id != one.id })
        server.respond(AgentDecision(pending["codex:one"]!.id,.once))
        let yes = try result(allow)["decision"] as? [String:String]
        precondition(yes == ["behavior":"allow"])
        let suite = "app.jiavis.server.test." + UUID().uuidString
        let local = UserDefaults(suiteName:suite)!
        defer { local.removePersistentDomain(forName:suite) }
        let model = IslandModel(library:Library(root:root),defaults:local)
        model.interactive = true
        model.systemAlerts = false
        model.sound = false
        model.banners = false
        model.reply = { server.respond($0,completion:$1) }
        model.sessions = [one.session]
        model.enableTrust(one.session)
        let previous = pending["codex:one"]!.id
        let automatic = try start(["hook","codex","PermissionRequest"],tool)
        precondition(wait { pending["codex:one"]?.id != previous })
        model.accept(pending["codex:one"]!)
        let allowed = try result(automatic)["decision"] as? [String:String]
        precondition(allowed == ["behavior":"allow"] && model.trustCount(one.session) == 1 && model.pending.isEmpty)
        var interactive = tool
        interactive["tool_input"] = ["command":"sudo -v"]
        let requiresPerson = try start(["hook","codex","PermissionRequest"],interactive)
        precondition(wait { pending["codex:one"]?.input.contains("sudo -v") == true })
        model.accept(pending["codex:one"]!)
        precondition(model.pending.count == 1 && requiresPerson.0.isRunning)
        model.handoffAll()
        let manual = try result(requiresPerson)
        precondition(manual.isEmpty && model.trusted.isEmpty)
        let handoff = try start(["hook","claude","PreToolUse"],ask)
        precondition(wait { pending["claude:two"]?.id != two.id })
        server.respond(AgentDecision(pending["claude:two"]!.id,.handoff))
        let fallback = try result(handoff)
        precondition(fallback.isEmpty)
        let step = try start(["step","huggingface","four","assistant"],["content":"private-step"])
        precondition(wait { pending["huggingface:four"]?.step == .assistant })
        server.respond(AgentDecision(pending["huggingface:four"]!.id,.received))
        precondition(wait { !step.0.isRunning } && step.0.terminationStatus == 0)
        let cancelled = try start(["ask","gemini","five"],question)
        precondition(wait { pending["gemini:five"] != nil })
        cancelled.0.terminate()
        precondition(wait { finished.contains(pending["gemini:five"]!.id) },"closed peer left a live prompt")
        for file in try FileManager.default.contentsOfDirectory(at:Bridge(root:root).events,includingPropertiesForKeys:nil) {
            let saved = try String(contentsOf:file)
            precondition(!saved.contains("private-"),"no private interaction fields in the status cache")
        }
        server.stop()
        let offline = try start(["hook","claude","PreToolUse"],ask)
        let reply = try result(offline)
        precondition(reply.isEmpty,"offline never grants")
        print("✓ 并发审批与问题、拒绝反馈、允许一次、脚本回传、断连、过期回复与无正文落盘")
    }
}
#endif
