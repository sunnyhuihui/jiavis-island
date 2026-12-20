#if DEBUG
import AppKit
import IslandCore

extension SelfCheck {
    private static func checkAnimation() {
        let scene = FaceView(frame:NSRect(x:0,y:0,width:28,height:28))
        scene.update(image:nil,warm:true,animate:true,waiting:false)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:28,height:28),styleMask:.borderless,
                              backing:.buffered,defer:false)
        window.contentView = scene
        scene.layoutSubtreeIfNeeded()
        let eyes = scene.subviews.compactMap(\.layer).first { $0.animation(forKey:"blink") != nil }
        precondition(eyes?.anchorPoint == CGPoint(x:0.5,y:0.5),"blink must stay centered on the face")
        precondition(eyes?.frame == scene.bounds,"no shift at rest")
        scene.update(image:nil,warm:true,animate:false,waiting:false)
        precondition(eyes?.animation(forKey:"blink") == nil,"idle companions must stop animating")
        window.contentView = nil
    }

    static func checkModel(_ base: URL, _ defaults: UserDefaults) throws {
        let root = base.appendingPathComponent("presentation").resolvingSymlinksInPath()
        try LocalData.ensure(root)
        let model = IslandModel(library:Library(root:root),defaults:defaults)
        checkAnimation()
        let sample = root.appendingPathComponent("avatar-sample.png")
        let picture = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:800,pixelsHigh:400,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        try picture.representation(using:.png,properties:[:])!.write(to:sample)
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
        model.mascotStyle = .duo
        precondition(IslandModel(library:Library(root:root),defaults:defaults).mascotStyle == .duo)
        model.mascotStyle = oldMode
        print("✓ 10 个 Agent 图标、自定义图像缩放与重载、错误输入、默认恢复和头像模式")

        var answers = [AgentDecision.Action]()
        model.reply = { answer,finish in answers.append(answer.action); finish(true) }
        let row = ["session_id":"sample","cwd":root.path]
        let request = AgentRequest.question(provider:"deepseek",row:row,data:Data(#"{"question":"Help?"}"#.utf8))!
        precondition(!model.interactive)
        model.accept(request)
        precondition(model.pending.isEmpty && answers == [.handoff],"off by default")
        model.interactive = true
        model.expanded = true
        model.accept(request)
        precondition(model.waiting == 1 && model.visible.first?.id == "deepseek:sample")
        var late: (([SessionStep]) -> Void)?
        model.inspect = { id,_,result in if id != nil { late = result } }
        model.openSession(request.session)
        late?([SessionStep(.assistant,"text")])
        precondition(model.transcript.count == 1 && model.locked)
        let entry = AgentRequest.entry(provider:"deepseek",row:row,kind:.user,text:"local")!
        for _ in 0..<50 { model.accept(entry) }
        precondition(model.ephemeral[request.session.id]?.count == 40,"bounded script messages")
        model.hideProjects = true
        late?([SessionStep(.assistant,"stale")])
        model.accept(entry)
        precondition(model.ephemeral.isEmpty && model.transcript.isEmpty && model.pending.isEmpty &&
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
