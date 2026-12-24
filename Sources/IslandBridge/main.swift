import Foundation
import IslandCore

let args = Array(CommandLine.arguments.dropFirst())
let help = """
jiavis status [--json]              最近 24 小时的本机会话
jiavis doctor                       检查日志和接入状态
jiavis hook PROVIDER [EVENT]        从标准输入读取一条 Hook JSON
jiavis emit PROVIDER ID STATE       从当前目录报告状态
jiavis ask PROVIDER ID              从标准输入读取问题 JSON，返回回答或 handoff
jiavis step PROVIDER ID KIND        从标准输入读取一条仅在内存中展示的进度
jiavis run PROVIDER ID -- CMD ...   跟踪本机命令的运行、完成和失败
KIND: user, assistant, tool, result
PROVIDER: \(Bridge.providers.keys.sorted().joined(separator: ", "))
STATE: working, waiting, completed, failed, idle
"""
#if DEBUG
let bridge = Bridge(root: ProcessInfo.processInfo.environment["JIAVIS_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? LocalData.root)
#else
let bridge = Bridge()
#endif

func standardInput(limit: Int) throws -> Data {
    var bytes = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount:65536), !chunk.isEmpty {
        bytes.append(chunk)
        guard bytes.count <= limit else { throw BridgeError.invalidEvent }
    }
    return bytes
}

func output(_ value: [String:Any]) throws {
    print(String(decoding:try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]),as:UTF8.self))
}

func scriptRow() -> [String:String] {
    ["session_id":args[2],"cwd":FileManager.default.currentDirectoryPath]
}

do {
    switch args.first {
    case "status", "doctor":
        let sources = AgentSources.load(root:bridge.root)
        let reader = ActivityReader(sources: sources)
        let items = AgentSession.merge(reader.poll() + bridge.sessions(), now: Date())
        if args.first == "doctor" {
            for agent in LocalAgent.allCases where !sources.disabled.contains(agent) {
                let roots = sources.directories(agent,home:FileManager.default.homeDirectoryForCurrentUser)
                print(roots.contains { FileManager.default.isReadableFile(atPath:$0.path) } ? "✓" : "–", agent.title)
            }
            for (key, group) in Dictionary(grouping: items, by: \.provider).sorted(by: { $0.key < $1.key }) {
                print(key, group.count, "sessions,", group.filter { $0.state == .working }.count, "active,",
                      group.filter { !$0.quota.isEmpty }.count, "with quota")
            }
            print("Read \(reader.bytesRead) bytes on startup")
            let previous = reader.bytesRead
            _ = reader.poll()
            print("Read \(reader.bytesRead - previous) bytes on idle poll")
        } else if args.contains("--json") {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(items), as: UTF8.self))
        } else {
            for item in items { print(item.provider, item.project, item.state.label, item.clockText(at:Date()), item.detail, separator: "\t") }
        }
    case "hook" where (2...3).contains(args.count):
        let bytes = try standardInput(limit:4 * 1024 * 1024)
        guard let row = try JSONSerialization.jsonObject(with:bytes) as? [String:Any] else { throw BridgeError.invalidEvent }
        let event = args.count == 3 ? args[2] : nil
        let allowed = try bridge.process(row,provider:args[1],event:event)
        if allowed {
            print(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        } else if let request = AgentRequest.hook(provider:args[1],event:event,row:row),
                  let reply = PromptChannel.exchange(request,root:bridge.root),
                  let response = request.hookOutput(reply,row:row) {
            try output(response)
            bridge.resolved(request)
        } else if args[1] == "cursor", args.last == "beforeSubmitPrompt" {
            print(#"{"continue":true}"#)
        } else { print("{}") }
    case "ask" where args.count == 3:
        let row = scriptRow()
        let data = try standardInput(limit:16384)
        guard let request = AgentRequest.question(provider:args[1],row:row,data:data),
              let question = request.questions.first else { throw BridgeError.invalidEvent }
        _ = try bridge.process(row,provider:args[1],event:"waiting",now:request.session.updatedAt)
        let reply = PromptChannel.exchange(request,root:bridge.root) ?? AgentDecision(request.id,.handoff)
        try output(["action":reply.action.rawValue,"answer":reply.answers[question.question] ?? "","reason":reply.reason])
        bridge.resolved(request,fallback:reply.action == .handoff)
    case "step" where args.count == 4:
        let row = scriptRow()
        guard let kind = SessionStep.Kind(rawValue:args[3]), kind != .question,
              let text = String(data:try standardInput(limit:16384),encoding:.utf8),
              let request = AgentRequest.entry(provider:args[1],row:row,kind:kind,text:text)
        else { throw BridgeError.invalidEvent }
        _ = try bridge.process(row,provider:args[1],event:"working")
        _ = PromptChannel.exchange(request,root:bridge.root)
    case "run" where args.count >= 5 && args[3] == "--":
        let row = scriptRow()
        _ = try bridge.process(row,provider:args[1],event:"working")
        let task = Process()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        task.arguments = ["--"] + Array(args.dropFirst(4))
        do { try task.run() } catch {
            _ = try? bridge.process(row,provider:args[1],event:"failed")
            throw error
        }
        task.waitUntilExit()
        let code = task.terminationReason == .exit ? task.terminationStatus : 128 + task.terminationStatus
        _ = try? bridge.process(row,provider:args[1],event:code == 0 ? "completed" : "failed")
        exit(code)
    case "emit" where args.count == 4 && AgentState(rawValue: args[3]) != nil:
        _ = try bridge.process(["session_id": args[2], "cwd": FileManager.default.currentDirectoryPath],
                               provider: args[1], event: args[3])
    case nil, "--help", "-h": print(help)
    default: fputs(help + "\n", stderr); exit(64)
    }
} catch {
    // Never block a client or grant permission on a broken/unknown hook.
    if args.first == "hook" { print("{}"); exit(0) }
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}
