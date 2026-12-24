import Foundation
import SQLite3
import IslandCore

var count = 0
func check(_ condition: @autoclosure () throws -> Bool, _ label: String, line: Int = #line) rethrows {
    guard try condition() else {
        fputs("FAIL \(line): \(label)\n", stderr)
        exit(1)
    }
    count += 1
}

func rejects(_ label: String, _ block: () throws -> Void) {
    do { try block(); fputs("FAIL accepted \(label)\n", stderr); exit(1) }
    catch { count += 1 }
}

func fixture(_ name: String, body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("jiavis-" + UUID().uuidString)
    try LocalData.ensure(root)
    defer { try? FileManager.default.removeItem(at: root) }
    let start = count
    try body(root)
    print("✓ \(name) (\(count - start))")
}

let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
let format = ISO8601DateFormatter()
func record(_ type: String, _ fields: [String: Any], at t: Double = 0) throws -> Data {
    var row: [String: Any] = ["type": type, "timestamp": format.string(from: now.addingTimeInterval(t))]
    row.merge(fields, uniquingKeysWith: { _, second in second })
    return try JSONSerialization.data(withJSONObject: row) + Data([10])
}
func event(_ kind: String, at t: Double = 0) throws -> Data {
    try record("event_msg", ["payload": ["type": kind]], at: t)
}
func append(_ data: Data, to url: URL) throws {
    let f = try FileHandle(forWritingTo: url)
    defer { try? f.close() }
    try f.seekToEnd()
    try f.write(contentsOf: data)
}
try fixture("Context and subscription are independent") { root in
    let reader = ActivityReader(home: root)
    let folder = reader.locations[0]
    try LocalData.ensure(folder)
    let file = folder.appendingPathComponent("rollout-context.jsonl")
    func snapshot(_ size: Int, _ used: Int) throws -> Data {
        try record("event_msg", ["payload": ["type":"token_count","info":[
            "model_context_window":size, "last_token_usage":["total_tokens":used],
            "total_token_usage":["total_tokens":4_100_000]]]])
    }
    try (event("task_started") + snapshot(200_000, 123_456)).write(to:file)
    let session = reader.poll(now:now).first!
    check(session.contextRemaining == 76_544 && session.quota.isEmpty, "count only the last context")
    let hook = AgentSession(id:session.id, provider:"Codex",project:"App",detail:"Review",state:.waiting,updatedAt:now+1)
    check(AgentSession.merge([session,hook],now:now+1).first?.contextRemaining == 76_544, "retain context across hooks")
    try append(event("context_compacted"),to:file)
    check(reader.poll(now:now,changed:[file]).first?.contextRemaining == nil, "drop stale context after compaction")
    try append(snapshot(10,12),to:file)
    check(reader.poll(now:now,changed:[file]).first?.contextRemaining == 0, "no negative balance")
    try append(snapshot(10,-1),to:file)
    check(reader.poll(now:now,changed:[file]).first?.contextRemaining == nil, "invalid usage has no estimate")
}
try fixture("Codex incremental reader") { root in
    let reader = ActivityReader(home: root)
    let folder = reader.locations[0].appendingPathComponent("nested")
    try LocalData.ensure(folder)
    let file = folder.appendingPathComponent("rollout-test.jsonl")
    let meta = try record("session_meta", ["payload": ["cwd": "/Projects/build", "id": "session-1"]])
    let limits: [String: Any] = ["primary": ["window_minutes": 300, "used_percent": 17.5, "resets_at": now.timeIntervalSince1970 + 45],
                                 "secondary": ["window_minutes": 10080, "used_percent": 32]]
    let quota = try record("event_msg", ["payload": ["type":"token_count", "rate_limits": limits]])
    try (meta + event("task_started") + quota).write(to: file)
    let first = reader.poll(now: now)
    check(first.count == 1, "discovery")
    check(first.first?.id == "codex:session-1" && first.first?.project == "build", "metadata")
    check(first.first?.state == .working, "started")
    check(first.first?.quota.map(\.label) == ["5 小时", "7 天"], "quota windows")
    check(first.first?.quota.first?.usedPercent == 17.5, "quota fraction")
    check(first.first?.quota.first?.remainingPercent == 82.5, "quota complement")
    check(Quota(label:"7 天",usedPercent:66).remainingLabel == "34%", "use remaining, not consumed")
    check(Quota(label:"7 天",usedPercent:99.8).remainingLabel == "<1%", "nonzero balance")
    check(Quota(label:"7 天",usedPercent:120).remainingLabel == "0%", "cap overflow")
    check(Quota(label:"7 天",usedPercent:-5).remainingLabel == "100%", "cap underflow")
    let old = reader.bytesRead
    _ = reader.poll(now: now, changed: [file])
    check(old == reader.bytesRead, "no idle reads")
    let half = try event("exec_approval_request", at: 1)
    try append(Data(half.prefix(15)), to: file)
    check(reader.poll(now: now + 1, changed: [file]).first?.state == .working, "incomplete line")
    let partialBytes = reader.bytesRead
    _ = reader.poll(now: now + 1, rescan: true)
    check(partialBytes == reader.bytesRead, "an incomplete line waits for a write, not a timer")
    try append(Data(half.dropFirst(15)), to: file)
    check(reader.poll(now: now + 2, changed: [file]).first?.state == .waiting, "partial recovered")
    try append(Data("broken\n".utf8) + event("task_complete", at: 3), to: file)
    check(reader.poll(now: now + 4, changed: [file]).first?.state == .completed, "explicit completion only")
    check(reader.poll(now: now + 46).first?.quota.count == 1, "discard expired quota")
    try (meta + event("turn_aborted", at: 5)).write(to: file, options: .atomic)
    check(reader.poll(now: now + 6, changed: [file]).first?.state == .idle, "file replaced")
    let filler = Data(repeating: 120, count: 4 * 1024 * 1024)
    try (meta + filler + Data([10]) + event("task_started", at: 8)).write(to: file, options: .atomic)
    let before = reader.bytesRead
    check(reader.poll(now: now + 9, changed: [file]).first?.state == .working, "tail recovery")
    check(reader.bytesRead - before <= 640 * 1024, "bounded read")
    check(reader.poll(now: now + 920).first?.state == .idle, "stale activity decays")
    try FileManager.default.removeItem(at: file)
    check(reader.poll(now: now, changed: [file]).isEmpty, "deleted log")
}
try fixture("Claude Code and alerts") { root in
    let reader = ActivityReader(home: root)
    try LocalData.ensure(reader.locations[1])
    let file = reader.locations[1].appendingPathComponent("test.jsonl")
    try record("user", ["sessionId": "ab", "cwd": "/Projects/example"]).write(to: file)
    var notices = Notices()
    let first = reader.poll(now: now)
    check(first.first?.state == .working, "user turn")
    check(notices.update(first, now: now).isEmpty, "no startup notices")
    try append(record("assistant", ["message": ["content": [["type":"tool_use","name":"AskUserQuestion"]]]], at: 2), to: file)
    let waiting = reader.poll(now: now + 2, changed: [file])
    check(notices.update(waiting, now: now + 2).first?.state == .waiting, "question")
    check(notices.update(waiting, now: now + 2).isEmpty, "dedup")
    try append(record("assistant", ["message": ["stop_reason":"end_turn"]], at: 3), to: file)
    let complete = reader.poll(now: now + 3, changed: [file])
    check(notices.update(complete, now: now + 3).first?.state == .completed, "completed")
    check(AgentSession.merge(complete + waiting, now: now + 4) == complete, "latest event wins")
    check(AgentSession.merge(first, now: now + 86401).isEmpty, "retention")
}
try fixture("Parallel Claude tasks and merged subagent hooks") { root in
    let reader = ActivityReader(home: root)
    let parent = reader.locations[1].appendingPathComponent("project")
    let nested = parent.appendingPathComponent("session/subagents")
    try LocalData.ensure(nested)
    let main = parent.appendingPathComponent("session.jsonl")
    let child = nested.appendingPathComponent("agent-one.jsonl")
    let other = nested.appendingPathComponent("agent-two.jsonl")
    try record("user", ["sessionId":"session", "cwd":"/demo"]).write(to: main)
    try record("assistant", ["sessionId":"session","isSidechain":true,
                             "message":["stop_reason":"end_turn"]], at: 1).write(to: child)
    try record("user", ["sessionId":"session","isSidechain":true], at: 2).write(to: other)
    let logs = reader.poll(now: now + 2)
    check(logs.count == 3, "subtasks must not overwrite the parent or each other")
    check(logs.filter { $0.origin == "子任务" }.count == 2, "two distinct subtasks")
    check(logs.first { $0.id == "claude:session" }?.state == .working, "parent still active")
    let bridge = Bridge(root: root)
    let hook: [String:Any] = ["session_id":"session", "agent_id":"agent-two", "cwd":"/demo"]
    _ = try bridge.process(hook, provider:"claude", event:"SubagentStart", now:now + 3)
    _ = try bridge.process(hook, provider:"claude", event:"PermissionRequest", now:now + 4)
    let waiting = AgentSession.merge(logs + bridge.sessions(now:now + 4), now:now + 4)
    check(waiting.count == 3 && waiting.first?.state == .waiting, "task hook and transcript match")
    check(waiting.first?.origin == "子任务" && waiting.first?.id == "claude:session:two", "subtask waiting")
    check(waiting.first?.sessionID == "session", "return parent session id for the clipboard")
    _ = try bridge.process(hook, provider:"claude", event:"SubagentStop", now:now + 5)
    let done = AgentSession.merge(logs + bridge.sessions(now:now + 5), now:now + 5)
    check(done.filter { $0.state == .completed }.count == 2 && done.first?.state == .working, "independent endings")
    rejects("unidentified child cannot complete parent") {
        _ = try bridge.process(["session_id":"session"], provider:"claude", event:"SubagentStop")
    }
    try FileManager.default.removeItem(at: other)
    check(reader.poll(now:now + 6, rescan:true).count == 2, "full rescan repairs missed deletion")
}
try fixture("Hook adapters and explicit Read rules") { root in
    let bridge = Bridge(root: root)
    let doc = root.appendingPathComponent("sample.md")
    try Data("example".utf8).write(to: doc)
    var row: [String: Any] = ["cwd":root.path, "session_id":"../../escape", "hook_event_name":"PermissionRequest",
                              "tool_name":"Read", "tool_input":["file_path":doc.path], "prompt":"never persist"]
    try check(!bridge.process(row, provider:"claude", now: now), "disabled default")
    var policy = ApprovalPolicy()
    policy.rules = [try ReadRule(project: root, file: doc)]
    policy.enabled = true
    try LocalData.save(policy, at: bridge.policy)
    try check(bridge.process(row, provider:"claude", now: now), "exact project, file and digest")
    try check(!bridge.process(row, provider:"gemini", now: now), "other provider")
    row["tool_name"] = "Bash"
    try check(!bridge.process(row, provider:"claude", now: now), "never approve shell")
    row["tool_name"] = "Read"
    row["cwd"] = "/"
    try check(!bridge.process(row, provider:"claude", now: now), "project mismatch")
    row["cwd"] = root.path
    try Data("changed".utf8).write(to: doc)
    try check(!bridge.process(row, provider:"claude", now: now), "content changed")
    let link = root.appendingPathComponent("link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: doc)
    rejects("symlink") { _ = try ReadRule(project: root, file: link) }
    _ = try bridge.process(["conversation_id":"cursor-1"], provider:"cursor", event:"beforeSubmitPrompt", now:now)
    _ = try bridge.process(["session_id":"gemini-1"], provider:"gemini", event:"AfterAgent", now:now)
    let result = bridge.sessions(now: now)
    check(result.count == 4, "provider scopes")
    check(result.first(where: { $0.provider == "Cursor" })?.state == .working, "Cursor start")
    check(result.first(where: { $0.provider == "Gemini CLI" && $0.id.hasSuffix("-1") })?.state == .completed, "Gemini stop")
    for f in try FileManager.default.contentsOfDirectory(at: bridge.events, includingPropertiesForKeys: nil) {
        try check(!String(contentsOf: f).contains("never persist"), "private content")
    }
    rejects("unknown event") { _ = try bridge.process(row, provider: "custom", event: "other") }
}
try fixture("On-demand activity reads and private content filtering") { root in
    let reader = ActivityReader(home:root)
    for dir in reader.locations { try LocalData.ensure(dir) }
    let codex = reader.locations[0].appendingPathComponent("rollout-detail.jsonl")
    let claude = reader.locations[1].appendingPathComponent("cl.jsonl")
    let buddy = reader.locations[2].appendingPathComponent("wb.jsonl")
    var data = try record("session_meta",["payload":["id":"test","cwd":root.path]])
    for event: [String:Any] in [
        ["type":"user_message","message":"Check the tests"],
        ["type":"reasoning","content":"never show"],
        ["type":"agent_message","channel":"analysis","message":"never show"],
        ["type":"agent_message","phase":"reasoning","message":"never show"],
        ["type":"function_call","name":"exec_command","arguments":#"{"cmd":"swift test"}"#],
        ["type":"function_call_output","output":"never show"],
        ["type":"agent_message","message":"Done"],
        ["type":"task_complete"]
    ] { data.append(try record("event_msg",["payload":event])) }
    try data.write(to:codex)
    var clData = try record("user",["message":["content":"document"]])
    clData.append(try record("assistant",["message":["content":[
        ["type":"thinking","thinking":"never show"],["type":"text","text":"Ready"],
        ["type":"tool_use","name":"Read","input":["file_path":"notes.md"]]
    ]]]))
    try clData.write(to:claude)
    let blob = root.appendingPathComponent(".workbuddy/blobs/aa/" + String(repeating:"a",count:64) + ".png").path
    var wbData = Data()
    for row: [String:Any] in [
        ["role":"user","type":"message","content":[["type":"text","text":"Task"],
            ["type":"image_blob_ref","blob_path":blob,"original_filename":"图.png"],
            ["type":"image_blob_ref","blob_path":"/etc/passwd"]]],
        ["type":"reasoning","text":"never show"],
        ["type":"function_call","name":"Read","arguments":#"{"file_path":"notes.md"}"#],
        ["role":"assistant","type":"message","content":[["type":"output_text","text":"Complete"]]]
    ] {
        var obj = row
        obj["timestamp"] = now.timeIntervalSince1970 * 1000
        wbData.append(try JSONSerialization.data(withJSONObject:obj)+Data([10]))
    }
    try wbData.write(to:buddy)
    let all = reader.poll(now:now)
    let snapshot = try JSONEncoder().encode(all)
    check(!String(decoding:snapshot,as:UTF8.self).contains("Check the tests"), "status never contains conversation")
    let codexSteps = reader.steps(for:"codex:test")
    check(codexSteps.map(\.kind) == [.user,.tool,.result,.assistant], "visible user, tool and reply")
    check(codexSteps[1].text.contains("swift test"), "command overview")
    check(reader.steps(for:"codex:test",limit:2,includeTools:false).map(\.kind) == [.user,.assistant],
          "tool steps cannot crowd out messages before paging")
    let clSteps = reader.steps(for:"claude:cl")
    check(clSteps.map(\.kind) == [.user,.assistant,.tool], "Claude content blocks")
    let wbSteps = reader.steps(for:"workbuddy:wb")
    check(wbSteps.map(\.kind) == [.user,.tool,.assistant], "WorkBuddy text and calls")
    check(wbSteps.first?.attachments == [.link("图.png",blob,true)],"only genuine WorkBuddy blob references")
    check(!(codexSteps + clSteps + wbSteps).contains { $0.text.contains("never show") }, "no hidden reasoning or tool bodies")
    check(reader.steps(for:"codex:other").isEmpty, "unknown session")
    try append(try record("event_msg",["payload":["type":"agent_message","message":"Second"]]),to:codex)
    _ = reader.poll(now:now,changed:[codex])
    check(reader.steps(for:"codex:test").last?.text == "Second", "new messages refresh")
    try FileManager.default.removeItem(at:codex)
    try FileManager.default.createSymbolicLink(at:codex,withDestinationURL:claude)
    check(reader.steps(for:"codex:test").isEmpty, "do not read swapped transcripts")
    let token = "sk-" + String(repeating:"a",count:30)
    check(!SessionStep(.assistant,token).text.contains(token), "mask common token shapes")
}

try fixture("Prompt scope, approval policy and protocol constraints") { root in
    let project = root.appendingPathComponent("project")
    try LocalData.ensure(project)
    let file = project.appendingPathComponent("README.md")
    try Data("sample".utf8).write(to:file)
    var row: [String:Any] = ["cwd":project.path,"session_id":"session","agent_id":"agent-child","tool_name":"Read",
                             "hook_event_name":"PermissionRequest","tool_input":["file_path":file.path]]
    func parse(_ agent: String = "claude", _ event: String = "PermissionRequest") -> AgentRequest? {
        AgentRequest.hook(provider:agent,event:event,row:row)
    }
    let read = parse()!
    check(read.session.id == "claude:session:child","permission is bound to the active child")
    try check(read.document == ReadRule(project:project,file:file),"only an immutable document can be remembered")
    check(read.accepts(AgentDecision(read.id,.remember)),"remember exact document")
    if project.path.hasPrefix("/var/") || project.path.hasPrefix("/private/var/") {
        let alias = project.path.hasPrefix("/private/") ? project.path : "/private" + project.path
        var alternate = row
        alternate["cwd"] = alias
        alternate["tool_input"] = ["file_path":alias + "/README.md"]
        check(ReadRule.permits(alternate,rules:[read.document!]),"system alias matches the chosen document")
        alternate["tool_input"] = ["file_path":alias + "/sub/../README.md"]
        check(!ReadRule.permits(alternate,rules:[read.document!]),"never normalize arbitrary traversal")
    }
    check(!read.accepts(AgentDecision(UUID(),.once)),"different request id")
    check(!read.accepts(AgentDecision(read.id,.once),now:read.deadline),"expired responses never succeed")
    check(!read.accepts(AgentDecision(read.id,.answer)),"no answer in place of a permission")
    check(!read.accepts(AgentDecision(read.id,.deny,reason:String(repeating:"z",count:4097))),"bound denial text")
    check(parse("gemini") == nil && parse("claude","Stop") == nil,"read-only providers and mismatches")
    check(parse("codex")?.document == nil,"Codex has no persistent permissions")
    row["tool_input"] = ["file_path":file.path,"unexpected":true] as [String:Any]
    check(parse()?.document == nil,"extra input fields suppress remember")
    row["tool_name"] = "Bash"
    row["tool_input"] = ["command":"pwd"]
    let shell = parse("codex")!
    check(!shell.accepts(AgentDecision(shell.id,.remember)),"never remember commands")
    check(shell.hookOutput(AgentDecision(shell.id,.handoff),row:row) == nil,"defer to the client")
    row["tool_input"] = ["command":String(repeating:"z",count:16400)]
    check(parse("codex") == nil,"never approve a clipped input")
    row["tool_input"] = ["command":"abc\u{202E}xyz"]
    check(parse("codex") == nil,"handoff on directional formatting in a command")
    row["tool_name"] = "AskUserQuestion"
    row["hook_event_name"] = "PreToolUse"
    let q: [String:Any] = ["question":"A?", "multiSelect":true, "options":[["label":"a"],["label":"b"]]]
    row["tool_input"] = ["questions":[q,q]]
    check(parse("claude","PreToolUse") == nil,"no ambiguous duplicate questions")
    row["tool_input"] = ["questions":[q,["question":"B?"]]]
    let ask = parse("claude","PreToolUse")!
    check(parse("codex","PreToolUse") == nil, "Claude-only format")
    check(ask.questions[0].multiSelect == true && ask.questions.count == 2, "multi-question and multiple choice")
    check(!ask.accepts(AgentDecision(ask.id,.answer,answers:["A?":"a"])),"partial replies disallowed")
    check(!ask.accepts(AgentDecision(ask.id,.answer,answers:["A?":"a","B?":" "])),"blank replies disallowed")
    let reply = AgentDecision(ask.id,.answer,answers:["A?":"a, b","B?":"Custom"])
    check(ask.accepts(reply) && ask.hookOutput(reply,row:row) != nil,"complete multi-select reply")
    let denial = ask.hookOutput(AgentDecision(ask.id,.deny,reason:"test"),row:row)?["hookSpecificOutput"] as? [String:Any]
    check(denial?["permissionDecision"] as? String == "deny" && denial?["updatedInput"] == nil,"deny never sends an answer")
    let bridge = Bridge(root:root)
    _ = try bridge.process(row,provider:"claude",event:"completed",now:ask.session.updatedAt+1)
    bridge.resolved(ask)
    check(bridge.sessions(now:ask.session.updatedAt+2).first?.state == .completed,"late reply cannot revive a finished turn")
}

try fixture("Gemini transcript formats and overlapping notifications") { root in
    let reader = ActivityReader(home:root,includeTitles:true)
    let dir = reader.locations[3].appendingPathComponent("demo/chats")
    try LocalData.ensure(dir)
    let new = dir.appendingPathComponent("session-2026-demo.jsonl")
    let old = dir.appendingPathComponent("session-2025-test.json")
    let msg = try record("user",["content":[["text":"A public question"]]])
    let reply = try record("gemini",["content":"Answer","thoughts":[["text":"private"]]],at:2)
    let header = try JSONSerialization.data(withJSONObject:["sessionId":"g1","projectHash":"h","directories":[root.path]]) + Data([10])
    try (header + msg + reply).write(to:new)
    try JSONSerialization.data(withJSONObject:["sessionId":"g2","messages":[JSONSerialization.jsonObject(with:msg)]]).write(to:old)
    try msg.write(to:dir.appendingPathComponent("other.jsonl"))
    let items = reader.poll(now:now+4)
    check(items.count == 2 && items.first?.provider == "Gemini CLI", "both formats only under chats")
    check(items.first { $0.id == "gemini:g1" }?.state == .completed,"Gemini final")
    check(items.first { $0.id == "gemini:g2" }?.state == .working,"Gemini JSON user")
    check(reader.steps(for:"gemini:g1").map(\.text) == ["A public question","Answer"], "Gemini JSONL text")
    check(reader.steps(for:"gemini:g2").map(\.text) == ["A public question"],"Gemini legacy detail")
    let bytes = reader.bytesRead
    _ = reader.poll(now:now+5,rescan:true)
    check(reader.bytesRead == bytes,"Gemini idle cache")
    let call = try record("gemini",["toolCalls":[["name":"read_file","status":"awaiting_approval"]]],at:5)
    try append(call,to:new)
    check(reader.poll(now:now+6,changed:[new]).first?.state == .waiting,"Gemini tool permission")
}

try fixture("Recent references, expiry and privacy") { root in
    let library = Library(root:root)
    let path = root.appendingPathComponent("草稿.md")
    try Data("private-file-body".utf8).write(to:path)
    let doc = try LinkTarget(file:path)
    let web = try LinkTarget(website:"https://example.org/design",title:"private-label")
    try library.add([doc,web,doc])
    try library.update([])
    let again = Library(root:root)
    let recent = again.history
    check(recent.count == 2 && Set(recent.map(\.location)) == [path,web.location], "history retains unique references after clear")
    let store = root.appendingPathComponent("History.json")
    let data = try String(contentsOf:store)
    check(!data.contains("private-") && !data.contains("bookmark"), "only addresses and timestamps")
    try FileManager.default.removeItem(at:path)
    check(recent.filter(\.available).map(\.location) == [web.location], "unavailable file omitted, no network probe")
    let link = try recent.first(where: { !$0.location.isFileURL })!.target()
    try again.add([link])
    try again.forget(link.location)
    check(again.history.count == 1 && again.shelf.count == 1, "forget never removes active item")
    try again.forget(nil)
    check(Library(root:root).history.isEmpty, "clear persists")
    try LocalData.save([ShelfReference(location:path, date:now-30*86400),
                        ShelfReference(location:web.location,date:now-29*86400)], at:store)
    let clean = Library(root:root)
    check(clean.history.map(\.location) == [web.location], "automatic 30-day retention on launch")
    try clean.pruneHistory(now:now+86400)
    check(clean.history.isEmpty, "30 days is an exclusive boundary")
    try Data("corrupt".utf8).write(to:store)
    let damaged = Library(root:root)
    try damaged.add([web])
    try check(damaged.historyError && String(contentsOf:store) == "corrupt", "invalid archive never blocks active shelf")
    try damaged.forget(nil)
    check(!damaged.historyError, "explicit clear repairs corrupt archive")
}
try fixture("Key bindings and shelf") { root in
    var resolutions = 0
    func defaults() -> [UInt16: LinkTarget] { resolutions += 1; return [:] }
    let library = Library(root: root, defaults: defaults())
    check(library.shelf.isEmpty && resolutions == 0, "using the shelf does not resolve launcher defaults")
    let file = root.appendingPathComponent("work notes.txt")
    try Data("safe".utf8).write(to: file)
    let doc = try LinkTarget(file: file)
    let site = try LinkTarget(website: "example.com/path?q=1", title: "Example")
    check(site.location.scheme == "https", "upgrades bare host")
    for text in ["", "file:///etc/passwd", "javascript:alert(1)", "https://a:b@c", "data:text/html,hello", "https://a b.com"] {
        rejects(text) { _ = try LinkTarget(website: text) }
    }
    check(Keyboard.keys.count == 47 && Keyboard.keys[0] == "A" && Keyboard.keys[38] == "J", "physical rows")
    try library.bind(0, target: site)
    try library.bind(38, target: doc)
    try library.bind(0, target: doc, swapFrom: 38)
    check(resolutions == 1, "resolve default applications only once")
    let reload = Library(root: root, defaults: defaults())
    check(reload.bindings[0] == doc && reload.bindings[38] == site, "atomic swap")
    check(resolutions == 1, "saved bindings skip default application discovery")
    try reload.bind(38, target: nil)
    check(Library(root: root).bindings[38] == nil, "unbind")
    try library.add([doc, doc, site])
    check(library.shelf.count == 2, "dedup")
    var items = library.shelf
    items[1].pinned = true
    try library.update(items)
    check(Library(root: root).shelf.first?.target == site, "pin order")
    try library.update([])
    try check(String(contentsOf: file) == "safe", "remove reference only")
    try FileManager.default.removeItem(at: file)
    check(doc.resolve() == nil, "missing target")
    try Data("broken".utf8).write(to: root.appendingPathComponent("Bindings.json"))
    rejects("corrupt file overwrite") { try Library(root: root).bind(0, target: site) }
}
try fixture("Antigravity app, IDE and CLI public conversations") { root in
    let reader = ActivityReader(home:root,includeTitles:true)
    for directory in ["antigravity","antigravity-ide","antigravity-cli"] {
        let id = UUID().uuidString.lowercased()
        let folder = root.appendingPathComponent(".gemini/\(directory)/brain/\(id)/.system_generated/logs")
        try LocalData.ensure(folder)
        let file = folder.appendingPathComponent("transcript.jsonl")
        let start = try record("USER_INPUT",["created_at":format.string(from:now-4),
            "content":"<USER_REQUEST>What changed?</USER_REQUEST><additional_metadata>private</additional_metadata>"])
        try start.write(to:file)
        let key = "antigravity:" + id
        let first = reader.poll(now:now,rescan:true).first { $0.id == key }
        check(first?.state == .working && first?.title == "What changed?", "Antigravity hidden log directory")
        check((first?.origin == "Antigravity CLI") == (directory == "antigravity-cli"),"only native agy history can resume in agy")
        try append(record("SYSTEM_MESSAGE",["content":"internal context","created_at":format.string(from:now-3)]),to:file)
        try append(record("PLANNER_RESPONSE",["content":"Public answer","thinking":"private","status":"DONE",
            "created_at":format.string(from:now-1)]),to:file)
        check(reader.poll(now:now,changed:[file]).first { $0.id == key }?.state == .completed, "agent response closes turn")
        check(reader.steps(for:key).map(\.text) == ["What changed?","Public answer"],"no internal fields")
        let dbURL = root.appendingPathComponent(".gemini/\(directory)/conversation_summaries.db")
        var db: OpaquePointer?
        check(sqlite3_open(dbURL.path,&db) == SQLITE_OK,"isolated agy summaries")
        let ddl = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT, title TEXT, status TEXT, last_modified_time TEXT);
        INSERT INTO conversation_summaries VALUES ('\(id)','["file:///project%20one"]','Public title','CASCADE_RUN_STATUS_IDLE','2026-01-03 01:02:03.000123+00:00');
        """
        check(sqlite3_exec(db,ddl,nil,nil,nil) == SQLITE_OK,"native agy metadata schema")
        sqlite3_close(db)
        let enriched = reader.poll(now:now,changed:[dbURL]).first { $0.id == key }
        check(enriched?.cwd == "/project one" && enriched?.title == "Public title","resolve native workspace, including spaces")
        let bridge = Bridge(root:root)
        _ = try bridge.process(["conversationId":id,"hookEventName":"PreInvocation","workspacePaths":[root.path]],
                                provider:"antigravity",now:now)
        check(bridge.sessions(now:now).contains { $0.id == key && $0.cwd == root.path && $0.isLive },"native camelCase hook")
    }
}
try fixture("Non-destructive agent configuration") { root in
    let helper = root.appendingPathComponent("我的工具's app/jiavis")
    let installer = HookInstaller(home: root, executable: helper)
    for client in HookInstaller.Client.allCases {
        let file = root.appendingPathComponent(client.file)
        let original = Data(#"{"unrelated":42,"hooks":{"Stop":[{"hooks":[{"command":"other","type":"command"}]}]}}"#.utf8)
        try LocalData.ensure(file.deletingLastPathComponent())
        try original.write(to: file)
        let backup = try installer.set(client, enabled:true)
        try check(backup != nil && Data(contentsOf: backup!) == original, "byte exact original backup")
        check(installer.installed(client), "detection")
        try check(installer.set(client, enabled:true) == nil, "repeated installation is a no-op")
        let new = try String(contentsOf: file)
        check(new.contains("other") && new.contains("unrelated"), "preserve third party")
        try installer.set(client, enabled:false)
        let removed = try String(contentsOf: file)
        check(!installer.installed(client) && !removed.contains("jiavis-island:v1"), "only remove managed entries")
        check(removed.contains("other") && removed.contains("42"), "preserve prior hooks")
        let broken = Data("this is not JSON".utf8)
        try broken.write(to: file)
        rejects("invalid client JSON") { try installer.set(client, enabled:true) }
        try check(Data(contentsOf:file) == broken, "broken config untouched")
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("new"))
        rejects("symlinked config") { try installer.set(client, enabled:true) }
    }
}
if let binary = ProcessInfo.processInfo.environment["JIAVIS_CHECK_HELPER"] {
    try fixture("Hook commands through the packaged CLI") { root in
        let helper = root.appendingPathComponent("Helper's 测试/jiavis")
        try LocalData.ensure(helper.deletingLastPathComponent())
        try FileManager.default.copyItem(at: URL(fileURLWithPath: binary), to: helper)
        let installer = HookInstaller(home:root, executable:helper)
        let bridge = Bridge(root: root)
        func dispatch(_ client: HookInstaller.Client, _ event: String, _ row: [String: Any]) throws -> String {
            let cfg = try Data(contentsOf: root.appendingPathComponent(client.file))
            let config = try JSONSerialization.jsonObject(with: cfg) as! [String:Any]
            let hooks = config[client == .antigravity ? "jiavis-island" : "hooks"] as! [String:[[String:Any]]]
            let entry = hooks[event]!.last!
            let command = (entry["command"] as? String) ?? (entry["hooks"] as! [[String:Any]])[0]["command"] as! String
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = ["JIAVIS_TEST_ROOT": root.path]
            let stdin = Pipe(), stdout = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            try process.run()
            stdin.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: row))
            try stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            check(process.terminationStatus == 0, "hook command exits cleanly")
            return String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as:UTF8.self)
        }
        for client in HookInstaller.Client.allCases { try installer.set(client, enabled:true) }
        let document = root.appendingPathComponent("read.md")
        try Data("allow this revision only".utf8).write(to: document)
        var input: [String:Any] = ["session_id":"fixture", "cwd":root.path, "tool_input":["file_path":document.path],
                                   "tool_name":"Read", "hook_event_name":"PermissionRequest", "prompt":"private fixture"]
        try check(try dispatch(.claude, "PermissionRequest", input) == "{}\n", "no implicit permission")
        var allow = ApprovalPolicy()
        allow.enabled = true
        allow.rules = [try ReadRule(project:root, file:document)]
        try LocalData.save(allow, at:bridge.policy)
        try check(try dispatch(.claude, "PermissionRequest", input).contains("\"behavior\":\"allow\""), "exact allow shape")
        try check(try dispatch(.codex, "PermissionRequest", input) == "{}\n", "Codex never grants permissions")
        input["tool_name"] = "Bash"
        try check(try dispatch(.claude, "PermissionRequest", input) == "{}\n", "never approve commands")
        try check(try dispatch(.codebuddy,"Stop",input) == "{}\n", "CodeBuddy stop")
        try check(try dispatch(.workbuddy,"UserPromptSubmit",input) == "{}\n","WorkBuddy own hook")
        for kind in ["PreInvocation","PreToolUse","PostToolUse","Stop"] {
            try check(try dispatch(.antigravity,kind,["conversationId":"ag-fixture","cwd":root.path]) == "{}\n","Antigravity event")
        }
        try check(try dispatch(.gemini,"BeforeAgent",input) == "{}\n", "Gemini start")
        try check(try dispatch(.cursor,"beforeSubmitPrompt",["conversation_id":"cursor-id"]).contains("\"continue\":true"), "Cursor prompt")
        check(bridge.sessions().count == 7, "one isolated event per client")
        check(bridge.sessions().filter { $0.state == .waiting }.count == 2, "pending requests")
        check(bridge.sessions().first { $0.provider == "CodeBuddy" }?.state == .completed, "client completion")
        let copilot = ["sessionId":"cop", "cwd":root.path]
        try check(try dispatch(.copilot,"userPromptSubmitted",copilot) == "{}\n","Copilot began")
        check(bridge.sessions().first { $0.id == "copilot:cop" }?.state == .working, "Copilot status")
        try check(try dispatch(.copilot,"agentStop",copilot) == "{}\n","Copilot ended")
        check(bridge.sessions().first { $0.id == "copilot:cop" }?.state == .completed, "Copilot completion")
        let request: [String:Any] = ["session_id":"fixture", "notification_type":"ToolPermission"]
        try check(try dispatch(.gemini,"Notification",request) == "{}\n", "Gemini only observes permissions")
        check(bridge.sessions().first { $0.provider == "Gemini CLI" }?.state == .waiting, "Gemini permission pending")
        try check(try dispatch(.gemini,"AfterTool",input) == "{}\n", "Gemini after tool")
        check(bridge.sessions().first { $0.provider == "Gemini CLI" }?.state == .working, "Gemini resumed")
        let child: [String:Any] = ["session_id":"fixture","agent_id":"abc"]
        try check(try dispatch(.claude, "SubagentStart", child) == "{}\n", "Claude subagent started")
        try check(try dispatch(.claude, "SubagentStop", child) == "{}\n", "Claude subagent stopped")
        check(bridge.sessions().first { $0.id == "claude:fixture:abc" }?.state == .completed, "subagent completed")
        check(bridge.sessions().first { $0.id == "claude:fixture" }?.state == .waiting, "main request retained")
    }
}
try fixture("Title lookup, paired sources and deduplicated alerts") { root in
    let reader = ActivityReader(home: root, includeTitles: true)
    try LocalData.ensure(reader.locations[0])
    let file = reader.locations[0].appendingPathComponent("rollout-01.jsonl")
    let index = root.appendingPathComponent(".codex/session_index.jsonl")
    try Data(#"{"id":"01","thread_name":"会话  标题"}"#.utf8).write(to: index)
    let metadata = try record("session_meta", ["payload": ["id":"01","cwd":"/demo"]])
    try (metadata + event("task_started")).write(to: file)
    var item = reader.poll(now: now)[0]
    check(item.title == "会话 标题", "name index")
    check(ActivityReader(home: root).poll(now: now)[0].title == nil, "title lookup off by default for CLI")
    item.quota = [Quota(label:"5 小时", usedPercent:48, sampledAt: now)]
    let hook = AgentSession(id:item.id, provider:"Codex", project:"demo", detail:"等待确认", state:.waiting, updatedAt:now + 1)
    let merged = AgentSession.merge([item, hook], now:now + 1)
    check(merged == AgentSession.merge([hook, item], now: now + 1), "merge order")
    check(merged.count == 1 && merged.first?.state == .waiting, "no duplicated session")
    check(merged.first?.quota == item.quota && merged.first?.title == item.title, "preserve metadata")
    var finished = hook
    finished.origin = "Hook"
    finished.state = .completed
    finished.cwd = "/wrong-root"
    let sourced = AgentSession.merge([finished,item],now:now + 2).first
    check(sourced?.origin == item.origin && sourced?.cwd == item.cwd && sourced?.state == .completed,
          "hook updates state, not the provider or workspace used for continuation")
    var notices = Notices()
    check(notices.update([item], now:now).isEmpty, "cold start")
    check(notices.update(merged, now:now + 1).count == 1, "first notice")
    var duplicate = hook
    duplicate.updatedAt = now + 2
    check(notices.update([duplicate], now:now + 2).isEmpty, "second reporting source suppressed")
    item.updatedAt = now + 3
    _ = notices.update([item], now:now + 3)
    duplicate.updatedAt = now + 4
    check(notices.update([duplicate], now:now + 4).count == 1, "new action after work resumes")
}
try fixture("Turn clocks survive tools, restart and idle polling") { root in
    let reader = ActivityReader(home:root)
    try LocalData.ensure(reader.locations[0])
    let log = reader.locations[0].appendingPathComponent("rollout-clock.jsonl")
    let start = try record("event_msg", ["payload":["type":"task_started","started_at":now.timeIntervalSince1970-68]], at:-68)
    let command = try record("response_item", ["payload":["type":"function_call","name":"read"]], at:-2)
    let bulk = Data(repeating:97,count:960*1024) + Data([10])
    try (start + bulk + command).write(to:log)
    let running = reader.poll(now:now)[0]
    check(running.startedAt == now-68, "recover start outside the tail")
    check(running.clockText(at:now) == "已用 01:08", "elapsed time")
    check(running.clockText(at:now+12) == "已用 01:20", "ticks without I/O")
    let bytes = reader.bytesRead
    _ = reader.poll(now:now+12, rescan:true)
    check(bytes == reader.bytesRead, "no repeated scans of unchanged turns")
    try append(event("exec_approval_request", at:15), to:log)
    let wait = reader.poll(now:now+16, changed:[log])[0]
    check(wait.clockText(at:now+20) == "等待 00:05" && wait.startedAt == now-68, "pause shows waiting time")
    try append(record("event_msg", ["payload":["type":"task_complete","duration_ms":92123]], at:25), to:log)
    let finished = reader.poll(now:now+26, changed:[log])[0]
    check(finished.clockText(at:now+300) == "用时 01:32", "completion uses authoritative duration and freezes")
    try append(event("task_started", at:30), to:log)
    try append(event("user_message", at:31), to:log)
    let next = reader.poll(now:now+32, changed:[log])[0]
    check(next.clockText(at:now+32) == "已用 00:02", "fresh turn and no duplicate reset")
    check(next.clockText(at:now+3631) == "已用 1:00:01", "long clock")
    try command.write(to:log, options:.atomic)
    let missing = reader.poll(now:now, changed:[log])[0]
    check(missing.startedAt == nil && missing.clockText(at:now) == "至少 00:02", "unknown start labelled")
    let bridge = Bridge(root: root)
    for (kind,t) in [("BeforeAgent",0),("BeforeTool",3),("AfterTool",8),("AfterAgent",14)] {
        _ = try bridge.process(["session_id":"a"],provider:"gemini",event:kind,now:now+Double(t))
    }
    check(bridge.sessions(now:now+50).first?.clockText(at:now+500) == "用时 00:14", "independent hook processes share clock")
    let claude = reader.locations[1].appendingPathComponent("turn.jsonl")
    try LocalData.ensure(claude.deletingLastPathComponent())
    try (record("user", ["sessionId":"a"], at:-49) +
         record("user", ["message":["content":[["type":"tool_result"]]]], at:-15) +
         record("assistant", ["message":["stop_reason":"end_turn"]])).write(to:claude)
    let result = reader.poll(now:now,changed:[claude]).first { $0.id == "claude:a" }
    check(result?.clockText(at:now+5) == "用时 00:49", "tool results do not restart Claude clock")
}
try fixture("Long-running Codex turn with a distant start") { root in
    let reader = ActivityReader(home:root)
    let folder = reader.locations[0]
    try LocalData.ensure(folder)
    let log = folder.appendingPathComponent("rollout-long.jsonl")
    func message(_ kind: String, _ id: String, at offset: Double) throws -> Data {
        try record("event_msg", ["payload":["type":kind,"turn_id":id,
                   "item":["type":"Reasoning"]]],at:offset)
    }
    let start = try message("task_started","active",at:-5400)
    let note = try message("item_completed","active",at:-1)
    let block = Data(repeating:97,count:8192) + Data([10]) + note
    var data = try message("task_started","old",at:-9000) + start
    for _ in 0..<2304 { data.append(block) }
    try data.write(to:log)
    let active = reader.poll(now:now)[0]
    check(active.turnID == "active","carry the active turn ID for targeted controls")
    check(active.clockText(at:now) == "已用 1:30:00", "recover the active start beyond 16 MiB")
    check(reader.bytesRead < 4 * 1024 * 1024, "skip the middle of the same turn")
    let before = reader.bytesRead
    _ = reader.poll(now:now + 1,rescan:true)
    check(reader.bytesRead == before, "long turn idle reads")
    let next = try message("turn_started","next",at:4)
    try append(next + Data(repeating:97,count:600*1024) + Data([10]) + message("item_completed","next",at:6),to:log)
    let advanced = reader.poll(now:now+7, changed:[log])[0]
    check(advanced.turnID == "next","a previous turn ID is never reused")
    check(advanced.startedAt == now+4, "a write burst can contain a new start")
    try (message("task_started","old",at:-5400) + Data(repeating:97,count:600*1024) + Data([10]) + note)
        .write(to:log, options:.atomic)
    check(reader.poll(now:now,changed:[log])[0].startedAt == nil, "never borrow a different turn's start")
}
try fixture("WorkBuddy database, transcript, configuration and cached reads") { root in
    let normal = AgentSources()
    let dir = normal.directory(.workbuddy,home:root)
    try LocalData.ensure(dir)
    let dbURL = dir.deletingLastPathComponent().appendingPathComponent("workbuddy.db")
    var db: OpaquePointer?
    check(sqlite3_open(dbURL.path,&db) == SQLITE_OK, "create isolated database")
    let ms = Int(now.timeIntervalSince1970 * 1000)
    let ddl = """
        CREATE TABLE sessions (id TEXT, title TEXT, custom_title TEXT, cwd TEXT, status TEXT,
            updated_at INTEGER, last_activity_at INTEGER, deleted_at INTEGER);
        INSERT INTO sessions VALUES ('alpha','short','Chosen title','/Project','completed',\(ms),\(ms-80000),NULL);
        INSERT INTO sessions VALUES ('beta','removed',NULL,'/Project','active',\(ms),\(ms),\(ms));
        INSERT INTO sessions VALUES ('other','other',NULL,'/Folder','error',\(ms),NULL,NULL);
        INSERT INTO sessions VALUES ('idle','old',NULL,'/Folder','active',\(ms-1000000),NULL,NULL);
        """
    check(sqlite3_exec(db, ddl, nil,nil,nil) == SQLITE_OK, "db fixture schema")
    sqlite3_close(db)
    func wb(_ kind:String,_ key:String,_ value:String,_ time:Int) throws -> Data {
        try JSONSerialization.data(withJSONObject:["timestamp":ms+time, "type":kind, key:value, "cwd":"/Project"]) + Data([10])
    }
    let request = try wb("message","role","user",-30000)
    let file = dir.appendingPathComponent("alpha.jsonl")
    try (request + wb("reasoning","status","ok",-22000) + wb("message","role","assistant",-3000)).write(to:file)
    try request.write(to:dir.appendingPathComponent("beta.jsonl"))
    let reader = ActivityReader(home:root,includeTitles:true)
    let original = try Data(contentsOf:dbURL)
    let first = reader.poll(now:now)
    check(first.count == 3 && first.allSatisfy { $0.provider == "WorkBuddy" }, "dedup and deletion")
    check(first.first { $0.id == "workbuddy:idle" }?.state == .idle, "decay stale active rows")
    check(first.first { $0.id == "workbuddy:other" }?.state == .failed, "DB error state")
    let item = first.first { $0.id == "workbuddy:alpha" }
    check(item?.title == "Chosen title" && item?.state == .completed, "custom title and authoritative completion")
    check(item?.clockText(at:now) == "用时 00:27", "use reply, not metadata sync as end time")
    let bytes = reader.bytesRead
    _ = reader.poll(now:now+2,rescan:true)
    check(reader.workBuddyQueries == 1 && reader.bytesRead == bytes, "unchanged WorkBuddy db and transcripts do not reload")
    try check(Data(contentsOf:dbURL) == original, "database stays byte-identical")
    check(ActivityReader(home:root).poll(now:now).allSatisfy { $0.title == nil }, "default CLI omits titles")
    try append(wb("message","role","user",3000) + wb("function_call","name","AskUserQuestion",4000),to:file)
    check(reader.poll(now:now+5,changed:[file]).first?.state == .waiting, "question beats older metadata")
    try append(wb("function_call_result","status","completed",7000),to:file)
    check(reader.poll(now:now+8,changed:[file]).first?.state == .working, "tool result is not completion")
    try append(wb("acp-terminal-state","stopReason","end_turn",9000),to:file)
    check(reader.poll(now:now+9,changed:[file]).first?.clockText(at:now+12) == "用时 00:06", "explicit completion")
    try FileManager.default.removeItem(at: dbURL)
    check(reader.poll(now:now+10).contains { $0.id == "workbuddy:alpha" }, "log-only fallback")
    var settings = AgentSources()
    settings.disabled.insert(.workbuddy)
    try settings.save(root:root)
    let muted = ActivityReader(home:root, sources:.load(root:root))
    check(muted.poll(now:now).isEmpty && muted.workBuddyQueries == 0, "disabled source stays unread")
    settings.disabled = Set(LocalAgent.allCases.filter { $0 != .workbuddy })
    settings.select(.workbuddy,folder:dir.deletingLastPathComponent())
    let custom = ActivityReader(home:root.appendingPathComponent("elsewhere"),sources:settings)
    check(custom.locations == [dir] && custom.poll(now:now).count == 2, "configured provider home")
    settings.select(.workbuddy,folder:nil)
    check(settings.directory(.workbuddy,home:root) == dir, "restore defaults")
}
try fixture("OpenCode installation and local changes") { root in
    let resources = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("integrations/opencode")
    let installer = OpenCodeInstaller(home: root, resources:resources, executable:URL(fileURLWithPath:"/usr/bin/true"))
    for version in OpenCodeInstaller.Version.allCases {
        try installer.install(version)
        check(installer.installed == version, "detect installed version")
        let source = try String(contentsOf:installer.destination)
        check(source.contains("function reporter") && !source.contains("./adapter.mjs"), "single-file plugin")
        rejects("no in-place override") { try installer.install(version) }
        try installer.remove()
        check(!FileManager.default.fileExists(atPath:installer.destination.path), "remove managed plugin")
    }
    try installer.install(.v2)
    try append(Data("// user edits".utf8), to:installer.destination)
    rejects("preserve local edits") { try installer.remove() }
}
var tap = ModifierTap()
for (code,modifier) in [(58, SoloModifier.option),(61,.option),(59,.control),(62,.control),
                        (55,.command),(54,.command),(56,.shift),(60,.shift),(63,.fn)] {
    let key = UInt16(code)
    check(tap.handle(code:key,down:true,mixed:false,time:0) == nil, "press alone never triggers")
    check(tap.handle(code:key,down:false,mixed:false,time:0.12) == modifier, "solo modifier \(code)")
    _ = tap.handle(code:key,down:true,mixed:false,time:1)
    check(tap.handle(code:key,down:false,mixed:false,time:1.56) == nil, "ignore hold")
    _ = tap.handle(code:key,down:true,mixed:false,time:2)
    check(tap.handle(code:key,down:false,mixed:false,time:2.1,activity:1) == nil, "ignore input during modifier")
    _ = tap.handle(code:key,down:true,mixed:false,time:3)
    tap.cancel()
    check(tap.handle(code:key,down:false,mixed:false,time:3.1) == nil, "ignore gesture cancellation")
}
_ = tap.handle(code:58,down:true,mixed:false,time:4)
_ = tap.handle(code:56,down:true,mixed:true,time:4.1)
check(tap.handle(code:58,down:false,mixed:false,time:4.2) == nil, "mixed modifier ignored")
_ = tap.handle(code:58,down:true,mixed:false,time:5)
check(tap.handle(code:61,down:false,mixed:false,time:5.1) == nil, "left/right mismatch")
for code: UInt16 in [58, 61] {
    var gesture = ModifierTap()
    _ = gesture.handle(code:code,down:true,mixed:false,time:10,activity:2)
    check(gesture.pendingOption, "arm only when Option is alone")
    check(!gesture.beginHold(time:10.06,activity:2), "do not peek on a quick chord")
    check(gesture.beginHold(time:10.24,activity:2), "show keyboard without waiting for release")
    check(gesture.isHolding && !gesture.beginHold(time:10.5,activity:2), "only one preview per press")
    check(gesture.handle(code:code,down:false,mixed:false,time:14,activity:2) == .option, "commit a hold on release")
    check(!gesture.isHolding && !gesture.pendingOption, "a committed hold cannot retrigger")
    _ = gesture.handle(code:code,down:true,mixed:false,time:15)
    gesture.cancel()
    check(!gesture.beginHold(time:15.3,activity:0), "quick chord invalidates scheduled preview")
    check(gesture.handle(code:code,down:false,mixed:false,time:15.31) == nil, "cancelled chord consumes release")
    _ = gesture.handle(code:code,down:true,mixed:false,time:16)
    check(!gesture.beginHold(time:16.24,activity:1), "other apps keep unbound Option input")
    _ = gesture.handle(code:code,down:false,mixed:false,time:16.25,activity:1)
    _ = gesture.handle(code:code,down:true,mixed:false,time:17)
    check(gesture.beginHold(time:17.24,activity:0), "next hold works after other input")
    check(gesture.handle(code:code,down:false,mixed:false,time:18,activity:1) == nil, "cancel preview after unobserved input")
    _ = gesture.handle(code:code,down:true,mixed:false,time:19)
    _ = gesture.handle(code:55,down:true,mixed:true,time:19.03)
    check(!gesture.beginHold(time:19.3,activity:0), "mixed modifiers do not peek")
}
_ = tap.handle(code:59,down:true,mixed:false,time:20)
check(!tap.pendingOption && !tap.beginHold(time:20.3,activity:0), "Ctrl does not opt into Option preview")
let keys: Set<UInt16> = [18, 1, 50, 500]
let actions = OptionAction.map(keys, direct:true, windows:true)
check(actions == [18:.target(18), 1:.target(1), 50:.windows], "registered bindings only, tilde is reserved")
check(actions[19] == nil, "no interception of unbound keys")
check(OptionAction.map([18],direct:false,windows:true) == [50:.windows], "independent App Exposé")
check(OptionAction.map(keys,direct:true,windows:false)[50] == .target(50), "restore custom grave binding")
check(OptionAction.map(keys,direct:false,windows:false).isEmpty, "all shortcuts can be released")
try fixture("Rich conversation and attachment parsing") { root in
    let file = root.appendingPathComponent("report 计划.html")
    let body = """
    # 本次提交

    请看 **说明** 和 [链接](https://example.org)
    [验收报告](\(root.path)/report%20计划.html) · [目录](\(root.path)/文件 (2))
    ![进度](./chart.png)
    <p>已完成 <strong>测试</strong></p><script>forbidden()</script>
    <a href="https://example.org/ok">在线说明</a>
    <oai-mem-citation>
    <citation_entries>private trace</citation_entries>
    </oai-mem-citation>
    """
    let step = SessionStep(.assistant,body)
    let blocks = MessageDocument(step,cwd:root.path).blocks
    check(!step.text.contains("private trace"),"no internal citation envelopes")
    check(blocks.contains(.heading(1,"本次提交")),"title structure")
    check(blocks.contains(.resource("验收报告",file,false)),"local file with CJK and escaped space")
    check(blocks.contains(.resource("目录",root.appendingPathComponent("文件 (2)"),false)),"balanced paths")
    check(blocks.contains(.resource("进度",root.appendingPathComponent("chart.png"),true)),"relative image")
    check(!String(describing:blocks).contains("forbidden"),"script excluded")
    check(String(describing:blocks).contains("**测试**"),"HTML emphasis")
    check(MessageDocument.url("file://server.share/secret",cwd:root.path) == nil,"no remote file scheme")
    check(MessageDocument.url("javascript:alert(1)",cwd:root.path) == nil,"no active URLs")
    check(MessageDocument.url("https://example.com/guide",cwd:nil)?.host == "example.com","web link")
    check(MessageDocument.url("https://user:pass@example.com",cwd:nil) == nil,"disallow inline credentials")
    let code = MessageDocument(SessionStep(.assistant,"```swift\n[a](./unchanged.swift)\n```"),cwd:root.path).blocks
    check(code == [.code("swift","[a](./unchanged.swift)")],"code stays literal")
    let table = MessageDocument(SessionStep(.assistant,"|任务|结果|\n|---|---|\n|检查|成功|"),cwd:nil)
    check(table.blocks == [.table([["任务","结果"],["检查","成功"]])],"Markdown table")
    let snippet = String(repeating:"好",count:5400)
    check(SessionStep(.assistant,snippet).text == snippet, "long answer survives")
    check(!SessionStep(.assistant,"<oai-mem-citation>\nprivate").text.contains("private"),"partial citation envelope")
}

try fixture("Current Codex and WorkBuddy message envelopes") { root in
    let reader = ActivityReader(home:root)
    for dir in reader.locations { try LocalData.ensure(dir) }
    let log = reader.locations[0].appendingPathComponent("rollout-desktop.jsonl")
    let buddy = reader.locations[2].appendingPathComponent("desktop.jsonl")
    func completed(_ kind: String, _ parts: [[String:Any]], phase: String = "final_answer") throws -> Data {
        let item: [String:Any] = ["type":kind,"content":parts,"phase":phase]
        return try record("event_msg",["payload":["type":"item_completed","turn_id":"turn-1","item":item]])
    }
    var d = try record("session_meta",["payload":["id":"desktop","cwd":root.path]])
    let input = "# Files mentioned by the user:\n## test.png: /tmp/test.png\n\n## My request:\n检查这份报告。"
    d.append(try completed("UserMessage",[["type":"text","text":input],["type":"local_image","path":"/tmp/test.png"]]))
    d.append(try record("response_item",["payload":["type":"message","role":"user","content":[["type":"input_text","text":"never show"]]]]))
    d.append(try completed("Reasoning",[["type":"Text","text":"never show"]]))
    d.append(try completed("AgentMessage",[["type":"Text","text":"never show"]],phase:"analysis"))
    d.append(try completed("AgentMessage",[["type":"Text","text":"处理中"]], phase:"commentary"))
    let tool = try record("response_item",["payload":["type":"function_call_output","output":String(repeating:"x",count:5000)]])
    for _ in 0..<450 { d.append(tool) }
    d.append(try completed("AgentMessage",[["type":"Text","text":"结果已就绪"]]))
    d.append(try record("response_item",["payload":["type":"message","role":"assistant","content":[["type":"output_text","text":"结果已就绪"]]]]))
    try d.write(to:log)
    let content: [[String:Any]] = [["type":"file","filename":"报告","path":"./report.html"],["type":"image_url","image_url":["url":"data:image/png;base64,QUJD"]]]
    try record("message",["role":"assistant","content":content]).write(to:buddy)
    _ = reader.poll(now:now)
    let steps = reader.steps(for:"codex:desktop",includeTools:false)
    check(steps.map(\.text) == ["检查这份报告。","处理中","结果已就绪"],"completed messages, no duplicate envelope, long hidden tool burst")
    check(steps.first?.attachments == [.link("","/tmp/test.png",true)],"structured local image")
    let wb = reader.steps(for:"workbuddy:desktop",includeTools:false)
    check(wb.first?.kind == .assistant && wb.first?.text.isEmpty == true,"attachment-only assistant event")
    try append(try record("message",["role":"assistant","content":"ok","message":["usage":["input_tokens":1]],"status":"completed",
                                    "timestamp":Int(now.timeIntervalSince1970*1000)]),to:buddy)
    check(reader.poll(now:now,changed:[buddy]).first(where:{$0.id == "workbuddy:desktop"})?.state == .completed,"headless WorkBuddy message terminal")
    check(wb.first?.attachments == [.link("报告","./report.html",false),.bytes("",Data("ABC".utf8))],"typed file and image")
    check(reader.steps(for:"codex:desktop",limit:2,includeTools:true).map(\.kind) == [.result,.assistant],"optional tools remain available")
    let page = TranscriptPage()
    check(reader.steps(for:"codex:desktop",includeTools:false,page:page) == steps,"initial page")
    let before = page.bytesRead
    let line = try completed("AgentMessage",[["type":"Text","text":"新增一条"]])
    try append(line,to:log)
    _ = reader.poll(now:now,changed:[log])
    let advanced = reader.steps(for:"codex:desktop",includeTools:false,page:page)
    check(advanced.last?.text == "新增一条" && advanced.dropLast() == steps[...],"incremental public entries")
    check(page.bytesRead == before + UInt64(line.count),"an update only reads the appended bytes")
    let fileOnly = "# Files mentioned by the user:\n## notes.md: /tmp/my project/notes.md\n## bad: /tmp/unrelated.txt\n\n## My request:\n阅读文档。"
    try append(try completed("UserMessage",[["type":"text","text":fileOnly]]),to:log)
    _ = reader.poll(now:now,changed:[log])
    let fileInput = reader.steps(for:"codex:desktop",includeTools:false,page:page)
    check(fileInput.last?.text == "阅读文档。" && fileInput.last?.attachments == [.link("notes.md","/tmp/my project/notes.md",false)],
          "Codex header-only document keeps exact link and drops mismatched metadata")
    func fragment(_ text: String, phase: String = "commentary") throws -> Data {
        try record("event_msg",["payload":["type":"agent_message_content_delta","item_id":"stream","phase":phase,"delta":text]])
    }
    let checkpoint = page.bytesRead
    let first = try fragment("实时") + fragment("内部",phase:"analysis")
    try append(first,to:log)
    _ = reader.poll(now:now,changed:[log])
    check(reader.steps(for:"codex:desktop",includeTools:false,page:page).last?.text == "实时","first public delta before completion")
    let second = try fragment("回复")
    try append(second,to:log)
    _ = reader.poll(now:now,changed:[log])
    let partial = reader.steps(for:"codex:desktop",includeTools:false,page:page)
    check(partial.last?.text == "实时回复" && partial.count == fileInput.count+1 && page.bytesRead == checkpoint + UInt64(first.count+second.count),
          "stream only appends new bytes, no private fragments or duplicates")
    check(reader.steps(for:"codex:desktop",includeTools:false).last?.text == "实时回复","enter while streaming")
    try append(try completed("AgentMessage",[["type":"Text","text":"实时回复完毕"]]),to:log)
    _ = reader.poll(now:now,changed:[log])
    let complete = reader.steps(for:"codex:desktop",includeTools:false,page:page)
    check(complete.last?.text == "实时回复完毕" && complete.dropLast() == fileInput[...],"final replaces partial")
    let wbChunk = try record("stream_event",["event":["type":"content_block_delta","delta":["type":"text_delta","text":"片段"]]])
    try append(wbChunk,to:buddy)
    _ = reader.poll(now:now,changed:[buddy])
    check(reader.steps(for:"workbuddy:desktop",includeTools:false).last?.text == "片段","WorkBuddy public delta")
    let replaced = try record("session_meta",["payload":["id":"desktop","cwd":root.path]]) + line
    try replaced.write(to:log,options:.atomic)
    _ = reader.poll(now:now,changed:[log])
    check(reader.steps(for:"codex:desktop",includeTools:false,page:page).count == 1,"new inode evicts page")
}

try fixture("HTML structure, source and oversized input") { root in
    let content = """
    <h2>交付内容</h2><table><tr><th>项目</th><th>状态</th></tr>
    <tr><td>预览</td><td>完成</td></tr></table>
    <pre><code class="language-html">&lt;h2&gt;示例&lt;/h2&gt;
      &lt;br&gt;</code></pre>
    <hr><img src="./screen.png" alt="示例截图"/>
    <script>

    hiddenScript()
    </script>
    """
    let page = MessageDocument(SessionStep(.assistant,content),cwd:root.path).blocks
    check(page.contains(.heading(2,"交付内容")),"HTML heading level")
    check(page.contains(.table([["项目","状态"],["预览","完成"]])),"HTML table")
    check(page.contains(.code("html","<h2>示例</h2>\n  <br>")),"literal HTML code")
    check(page.contains(.separator),"HTML divider")
    check(page.contains(.resource("示例截图",root.appendingPathComponent("screen.png"),true)),"HTML image alt")
    check(!String(describing:page).contains("hiddenScript"),"multiline script excluded")
    let wide = "a|" + String(repeating:"b|",count:400) + "\n|--|--|\n"
    check(!MessageDocument(SessionStep(.assistant,wide),cwd:nil).blocks.contains {
        if case .table = $0 { return true }
        return false
    },"wide tables stay bounded")
    let raw = String(repeating:"[",count:12000) + "]xxx[方案](./a.md)"
    let malformed = MessageDocument(SessionStep(.assistant,raw),cwd:root.path).blocks
    check(malformed.contains(.resource("方案",root.appendingPathComponent("a.md"),false)),"malformed prefix still resolves next link")
    check(MessageDocument.url("file://"+root.path+"/report%20%E8%AE%A1%E5%88%92.html#L33",cwd:nil) == root.appendingPathComponent("report 计划.html"),"file URI with line anchor")
}

try fixture("Watch · least disclosure, scope, deadlines and stale clicks") { root in
    func hook(_ input: [String:Any], tool: String = "Bash", provider: String = "codex",
              cwd: String? = nil) -> AgentRequest {
        AgentRequest.hook(provider:provider,event:nil,row:[
            "hook_event_name":"PermissionRequest","session_id":"do-not-sync","tool_name":tool,
            "cwd":cwd ?? "/private/path/Jarvis","tool_input":input
        ])!
    }
    for ip in ["192.168.1.43","172.16.10.1","172.31.255.1","10.18.9.19"] {
        check(NearbyWatch.isPrivate(ip),"valid private address")
    }
    for ip in ["example.com","172.32.10.1","172.15.15.14","192.168.0.1:8000","8.8.8.8","192.168.1.001",
               "169.254.12.1","192.168.0.1/","10.0.a.1.2","10.0.0.4/24","10.0.0.4\n"] {
        check(!NearbyWatch.isPrivate(ip),"reject destination: " + ip)
    }
    let request = hook(["command":"git status --short"])
    let card = WristPolicy.request(request,allowReplies:true,showProject:true)
    let once = WristChoice(card.id,.once)
    check(card.kind == .approval && card.agent == "Codex" && card.project == "Jarvis","minimal watch card")
    let payload = try JSONEncoder().encode(card)
    let json = String(decoding:payload,as:UTF8.self)
    check(!json.contains("do-not-sync") && !json.contains("/private") && !json.contains("cwd"),"no session or full paths")
    try check(JSONDecoder().decode(WristEvent.self,from:payload) == card,"wire format")
    check(WristPolicy.decision(once,event:card,request:request)?.action == .once,"allow only once")
    check(WristPolicy.decision(.init(card.id,.deny),event:card,request:request)?.action == .deny,"cancel this operation")
    check(WristPolicy.decision(once,event:card,request:request,now:card.deadline) == nil,"deadline is exclusive")
    check(WristPolicy.decision(.init(UUID(),.once),event:card,request:request) == nil,"wrong ID")
    check(WristPolicy.decision(once,event:card,request:hook(["command":"pwd"])) == nil,"no cross-request match")
    var answered = card
    answered.result = .allowed
    check(WristPolicy.decision(once,event:answered,request:request) == nil,"no replay")
    for restricted in [WristPolicy.request(request,allowReplies:false,showProject:true),
                       WristPolicy.request(request,allowReplies:true,showProject:false)] {
        check(restricted.kind == .attention && restricted.summary.isEmpty,"no opaque approval")
        check(WristPolicy.decision(once,event:restricted,request:request) == nil,"read only")
    }
    for invalid in [hook(["command":"git status\npwd"]), hook(["command":"ls","other":"secret"]),
                    hook(["command":"sudo ls"]), hook(["command":"pwd"],cwd:"/project/.secret"),
                    hook(["command":"pwd"],tool:"Edit"),hook(["cmd":"git status ; echo token"]),
                    hook(["command":"date"]),hook(["command":"git status"],cwd:"/a/\u{202E}evil")] {
        let item = WristPolicy.request(invalid,allowReplies:true,showProject:true)
        check(item.kind == .attention && item.summary.isEmpty,"unknown or sensitive actions must stay on Mac")
    }
    let dir = root.appendingPathComponent("Island")
    try LocalData.ensure(dir)
    let file = dir.appendingPathComponent("guide.md")
    try Data("Version 1".utf8).write(to:file)
    let read = hook(["file_path":file.path],tool:"Read",provider:"claude",cwd:dir.path)
    let document = WristPolicy.request(read,allowReplies:true,showProject:true)
    check(document.summary == "读取 guide.md" && document.kind == .approval,"relative document only")
    check(WristPolicy.decision(.init(read.id,.once),event:document,request:read) != nil,"unchanged document")
    try Data("Version 2".utf8).write(to:file)
    check(WristPolicy.decision(.init(read.id,.once),event:document,request:read) == nil,"revalidate on Mac before replying")
    var state = request.session
    state.provider = "private-project"
    state.state = .failed
    let notice = WristPolicy.notice(state,showProject:false)!
    check(notice.kind == .failed && notice.agent == "Agent" && notice.project.isEmpty,"minimal failure")
    state.state = .working
    check(WristPolicy.notice(state,showProject:true) == nil,"no progress spam")
    check(WristEvent.visible([notice,card],at:Date()).first?.id == card.id,"pending first")
    check(WristEvent.visible([notice,card],at:card.deadline) == [notice],"hide stale")
    check(WristEvent.visible([notice,answered],at:notice.deadline).isEmpty,"expire recent activity")
    let invalid = WristEvent(kind:.approval,agent:"Codex",created:card.created+4,deadline:card.created+2)
    check(!invalid.canRespond(at:card.created),"an inverted interval is never actionable")
    check(WristEvent.visible([invalid],at:card.created).isEmpty,"do not construct an invalid countdown range")
    rejects("no persistent approval action") {
        _ = try JSONDecoder().decode(WristChoice.self,from:Data("{\"id\":\"\(card.id)\",\"action\":\"remember\"}".utf8))
    }
}

try fixture("GitHub release selection and package integrity") { root in
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    let name = "jiavis-island-0.10.0-universal.dmg"
    let package = "https://github.com/sunnyhuihui/jiavis-island/releases/download/v0.10.0/" + name
    let asset: [String: Any] = ["name": name, "state": "uploaded", "size": 3, "digest": "sha256:" + digest,
                                "browser_download_url": package]
    func item(_ version: String, _ file: [String: Any] = [:], draft: Bool = false, preview: Bool = true) -> [String: Any] {
        ["tag_name": "v" + version, "body": "## 变化\n- **更新** [说明](https://example.org)",
         "draft": draft, "published_at": "2026-12-21", "prerelease": preview, "assets": [file.isEmpty ? asset : file]]
    }
    func select(_ items: [[String: Any]], from current: String = "0.9.0") throws -> IslandRelease? {
        try IslandRelease.latest(in: JSONSerialization.data(withJSONObject: items), after: current)
    }
    let feed = [item("0.10.0"), item("0.11.0", draft: true), item("0.99.1-rc.1"),
                item("0.09.999"), item("0.9.5"), item("1.0.0")]
    let result = try select(feed)!
    check(result.version == "0.10.0" && result.preview, "compare numeric components, ignore drafts and channel changes")
    check(result.notes == "变化\n- 更新 说明", "show release text, not remote content")
    check(result.dmg.absoluteString == package && result.canDownload, "download only the matching public dmg")
    try check(select(feed, from: "0.10.0") == nil, "same version is current")
    try check(select([item("0.7.1")]) == nil, "never downgrade")
    try check(select([item("2.0.0")], from: "1.0.0") == nil, "stable users never enter previews")
    try check(select([item("1.0.0", preview: false)])?.version == "1.0.0", "allow graduation to stable")
    rejects("invalid installed version") { _ = try select(feed, from: "dev") }
    rejects("invalid release data") { _ = try IslandRelease.latest(in: Data("oops".utf8), after: "0.7.1") }
    for (key, value) in ["name": "other.zip", "state": "new", "digest": "sha256:test",
                         "browser_download_url": "https://example.org/" + name] {
        var bad = asset
        bad[key] = value
        try check(select([item("0.10.0", bad)])?.canDownload == false, "reject invalid asset \(key)")
    }
    var large = asset
    large["size"] = IslandRelease.maxSize + 1
    try check(select([item("0.10.0", large)])?.canDownload == false, "skip oversized packages")
    let file = root.appendingPathComponent(name)
    try Data("abc".utf8).write(to: file)
    check(result.verifies(file), "known good bytes")
    let link = root.appendingPathComponent("link.dmg")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    check(!result.verifies(link), "reject cache symlinks")
    try Data("abd".utf8).write(to: file)
    check(!result.verifies(file), "same length does not imply integrity")
    let xml = """
    <feed xmlns="http://www.w3.org/2005/Atom"><entry>
    <link href="https://example.org/releases/tag/v0.99.0"/></entry><entry>
    <link href="https://github.com/sunnyhuihui/jiavis-island/releases/tag/v0.10.0"/>
    <content type="html">&lt;p&gt;新增&lt;strong&gt;更新&lt;/strong&gt;&lt;/p&gt;</content>
    </entry></feed>
    """
    let alt = try IslandRelease.latestPreview(atom: Data(xml.utf8), after: "0.9.0")!
    check(alt.notes == "新增更新" && alt.version == result.version && !alt.canDownload, "plain preview notes and pinned repository")
    let sums = "\(digest)  \(name)\n"
    check(alt.withChecksums(Data(sums.utf8)).canDownload, "accept checksum for the exact asset")
    check(!alt.withChecksums(Data((sums + sums).utf8)).canDownload, "reject ambiguous checksums")
    check(!alt.withChecksums(Data("\(digest)  \(name).zip".utf8)).canDownload, "reject unrelated checksums")
    rejects("no external entities") {
        _ = try IslandRelease.latestPreview(atom: Data(("<!DOCTYPE feed>" + xml).utf8), after: "0.9.0")
    }
}

try mobileChecks()
try finderChecks()
print("✓ Single modifier taps, chords and cancellation\nPASS · \(count) checks")
