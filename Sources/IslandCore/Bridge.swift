import Foundation
import CryptoKit

public enum BridgeError: Error, LocalizedError {
    case invalidEvent, invalidDocument, invalidConfig, unsupportedProvider

    public var errorDescription: String? {
        switch self {
        case .invalidEvent: return "缺少有效的事件名称或会话 ID。"
        case .invalidDocument: return "请选择项目内未隐藏的普通文档（md、txt、rst），最大 2 MB。不能使用符号链接或硬链接。"
        case .invalidConfig: return "配置格式不受支持或文件已变更。为保留原设置，未执行写入。"
        case .unsupportedProvider: return "暂不支持该来源。"
        }
    }
}

/// A rule authorizes a single immutable document for a single project, never an entire folder.
public struct ReadRule: Codable, Identifiable, Equatable {
    public let project: String
    public let file: String
    public let digest: String
    public var id: String { project + "\n" + file }

    public init(project: URL, file: URL) throws {
        let root = project.standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard root != "/", path.hasPrefix(root + "/"),
              project.resolvingSymlinksInPath().path == root, file.resolvingSymlinksInPath().path == path,
              !file.pathComponents.contains(where: { $0.hasPrefix(".") }),
              ["md", "rst", "txt"].contains(file.pathExtension.lowercased()),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              attrs[.referenceCount] as? Int == 1, let size = attrs[.size] as? Int, size <= 2 * 1024 * 1024,
              let bytes = try? Data(contentsOf: file), bytes.count == size
        else { throw BridgeError.invalidDocument }
        self.project = root
        self.file = path
        digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func requested(_ input: [String:Any], matching rules: [ReadRule]? = nil) -> ReadRule? {
        guard input["hook_event_name"] as? String == "PermissionRequest",
              input["tool_name"] as? String == "Read",
              let cwd = input["cwd"] as? String, cwd.hasPrefix("/"),
              let params = input["tool_input"] as? [String: Any],
              Set(params.keys).isSubset(of: ["file_path", "offset", "limit"]),
              let path = params["file_path"] as? String, path.hasPrefix("/"),
              ![cwd,path].contains(where:{ raw in
                  raw.contains("\0") || raw.contains("//") ||
                      raw.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." })
              }) else { return nil }
        // Foundation can spell /private/var as /var. Compare the exact paths used when the
        // rule was created, then recheck symlinks, the link count and the full file digest.
        let project = URL(fileURLWithPath:cwd,isDirectory:true)
        let file = URL(fileURLWithPath:path,isDirectory:false)
        if let rules, !rules.contains(where:{ $0.project == project.standardizedFileURL.path &&
                                             $0.file == file.standardizedFileURL.path }) { return nil }
        return try? ReadRule(project:project,file:file)
    }

    public static func permits(_ input: [String: Any], rules: [ReadRule]) -> Bool {
        guard let rule = requested(input,matching:rules) else { return false }
        return rules.contains(rule)
    }
}

public struct ApprovalPolicy: Codable, Equatable {
    public var enabled = false
    public var rules: [ReadRule] = []
    public init() {}
}

public struct Bridge {
    public let root: URL
    public var events: URL { root.appendingPathComponent("Events") }
    public var policy: URL { root.appendingPathComponent("ReadRules.json") }
    public init(root: URL = LocalData.root) { self.root = root }

    public static let providers = [
        "claude": "Claude Code", "gemini": "Gemini CLI", "codex": "Codex",
        "antigravity": "Antigravity", "cursor": "Cursor", "opencode": "OpenCode", "codebuddy": "CodeBuddy",
        "deepseek": "DeepSeek", "huggingface": "Hugging Face",
        "copilot": "GitHub Copilot CLI", "workbuddy": "WorkBuddy", "custom": "自定义"
    ]

    private func eventURL(_ id: String) -> URL {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return events.appendingPathComponent(key + ".json")
    }

    public func save(_ session: AgentSession) throws {
        try LocalData.save(session, at: eventURL(session.id))
    }

    public func sessions(now: Date = Date(), cleanup: Bool = false) -> [AgentSession] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: events, includingPropertiesForKeys: [.isRegularFileKey,
                .fileSizeKey, .contentModificationDateKey], options: .skipsHiddenFiles) else { return [] }
        var result: [AgentSession] = []
        for url in urls where url.pathExtension == "json" && url.lastPathComponent.count == 69 {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true, (values.fileSize ?? Int.max) <= 16384 else { continue }
            if now.timeIntervalSince(values.contentModificationDate ?? now) > 86400 {
                if cleanup { try? fm.removeItem(at: url) }
                continue
            }
            if let item = try? LocalData.read(AgentSession.self, at: url) { result.append(item) }
        }
        return AgentSession.merge(result, now: now)
    }

    /// An answer to a stale prompt must not revive a completed or newer turn.
    public func resolved(_ request: AgentRequest, fallback: Bool = false) {
        guard var session = try? LocalData.read(AgentSession.self,at:eventURL(request.session.id)),
              session.id == request.session.id, session.state == .waiting, session.updatedAt <= request.session.updatedAt
        else { return }
        session.mark(fallback ? .idle : .working, fallback ? "已交回脚本" : "已回复，等待更新", at:Date())
        try? save(session)
    }

    public func process(_ input: [String: Any], provider: String, event: String? = nil, now: Date = Date()) throws -> Bool {
        guard let title = Self.providers[provider] else { throw BridgeError.unsupportedProvider }
        let native = provider == "antigravity"
        let rawID = native ? input["conversationId"] : (input["session_id"] ?? input["conversation_id"] ?? input["sessionId"] ?? input["sessionID"])
        guard let id = rawID as? String, !id.isEmpty, id.utf8.count <= 512,
              let kind = event ?? input[native ? "hookEventName" : "hook_event_name"] as? String else { throw BridgeError.invalidEvent }
        let script = AgentState(rawValue:kind) != nil
        let name = script && provider == "gemini" ? "Gemini" : title
        let child = provider == "claude" ? input["agent_id"] as? String : nil
        if let child, child.isEmpty || child.utf8.count > 512 { throw BridgeError.invalidEvent }
        if ["subagentstart", "subagentstop"].contains(kind.lowercased()), child == nil { throw BridgeError.invalidEvent }
        let key = provider == "claude" ? AgentSession.claudeID(id, child: child) : provider + ":" + id
        let folder = input["cwd"] as? String ?? ""
        let cwd = folder.isEmpty ? (input[native ? "workspacePaths" : "workspace_roots"] as? [String])?.first : folder
        let directory = cwd.flatMap { $0.hasPrefix("/") && $0.utf8.count < 4096 ? $0 : nil }
        let project = directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? name
        let tool = input["tool_name"] as? String ?? input["toolName"] as? String ?? ""
        var allow = false
        let state: AgentState
        let detail: String
        switch kind.lowercased() {
        case "sessionstart", "preinvocation", "userpromptsubmit", "userpromptsubmitted", "beforeagent", "beforesubmitprompt", "working", "session.busy", "agentstart", "subagentstart":
            state = .working; detail = "正在处理"
        case "pretooluse", "beforetool", "beforeshellexecution":
            let ask = ["AskUserQuestion", "ask_user"].contains(tool)
            state = ask ? .waiting : .working
            detail = ask ? "需要你回答" : ActivityReader.toolLabel(tool)
        case "posttooluse", "aftertool":
            state = .working; detail = "处理工具结果"
        case "permissionrequest", "waiting", "permission.asked":
            if provider == "claude", let rules = try? LocalData.read(ApprovalPolicy.self, at: policy), rules.enabled {
                allow = ReadRule.permits(input, rules: rules.rules)
            }
            state = allow ? .working : .waiting
            detail = allow ? "已按规则允许读取" : "请返回工具确认权限"
        case "notification":
            let notice = input["notification_type"] as? String ?? ""
            guard ["permission_prompt", "idle_prompt", "elicitation_dialog"].contains(notice)
                    || (provider == "gemini" && notice == "ToolPermission") else { return false }
            state = .waiting; detail = "需要你处理"
        case "stop", "afteragent", "completed", "session.idle", "agentstop", "subagentstop":
            switch input["status"] as? String {
            case "aborted", "cancelled", "canceled": state = .idle; detail = "已中断"
            case "error", "failed": state = .failed; detail = "本轮出错"
            default: state = .completed; detail = "本轮结束"
            }
        case "stopfailure", "failed", "session.error":
            state = .failed; detail = "本轮出错"
        case "sessionend", "interrupt", "idle":
            state = .idle; detail = "已停止"
        default: throw BridgeError.invalidEvent
        }
        var session = AgentSession(id: key, provider: name, project: project, detail: detail, state: .idle,
                                   updatedAt: now, cwd: directory, origin: child == nil ? (script ? "脚本" : "Hook") : "子任务")
        let previous = try? LocalData.read(AgentSession.self, at: eventURL(key))
        if let prior = previous, prior.id == key, prior.isLive, (0..<86400).contains(now.timeIntervalSince(prior.updatedAt)) {
            session = prior
            if let directory { session.cwd = directory; session.project = project }
        }
        let starts = ["sessionstart", "preinvocation", "userpromptsubmit", "userpromptsubmitted", "beforeagent", "beforesubmitprompt", "agentstart", "subagentstart"]
        let begin = starts.contains(kind.lowercased()) || (state == .working && !session.isLive && kind == "working")
        session.mark(state, detail, at: now, begin: begin ? now : nil)
        try save(session)
        return allow
    }
}
