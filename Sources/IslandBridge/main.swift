import Foundation
import IslandCore

let args = Array(CommandLine.arguments.dropFirst())
let help = """
jiavis status [--json]              最近 24 小时的本机会话
jiavis doctor                       检查日志和接入状态
jiavis hook PROVIDER [EVENT]        从标准输入读取一条 Hook JSON
jiavis emit PROVIDER ID STATE       从当前目录报告状态
PROVIDER: \(Bridge.providers.keys.sorted().joined(separator: ", "))
STATE: working, waiting, completed, failed, idle
"""
#if DEBUG
let bridge = Bridge(root: ProcessInfo.processInfo.environment["JIAVIS_TEST_ROOT"].map { URL(fileURLWithPath: $0) } ?? LocalData.root)
#else
let bridge = Bridge()
#endif
do {
    switch args.first {
    case "status", "doctor":
        let sources = AgentSources.load(root:bridge.root)
        let reader = ActivityReader(sources: sources)
        let items = AgentSession.merge(reader.poll() + bridge.sessions(), now: Date())
        if args.first == "doctor" {
            for (agent,path) in zip(LocalAgent.allCases.filter { !sources.disabled.contains($0) },reader.locations) {
                print(FileManager.default.isReadableFile(atPath: path.path) ? "✓" : "–", agent.title)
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
        var bytes = Data()
        while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
            bytes.append(chunk)
            guard bytes.count <= 4 * 1024 * 1024 else { throw BridgeError.invalidEvent }
        }
        guard let row = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw BridgeError.invalidEvent }
        let allowed = try bridge.process(row, provider: args[1], event: args.count == 3 ? args[2] : nil)
        if allowed {
            print(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        } else if args[1] == "cursor", args.last == "beforeSubmitPrompt" {
            print(#"{"continue":true}"#)
        } else { print("{}") }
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
