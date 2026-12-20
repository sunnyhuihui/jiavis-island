import Foundation

public struct AgentQuestion: Codable, Equatable {
    public struct Choice: Codable, Equatable {
        public var label: String
        public var description: String?
    }
    public let question: String
    public var header: String?
    public var multiSelect: Bool?
    public var options: [Choice]?

    fileprivate var valid: Bool {
        let labels = (options ?? []).map(\.label)
        return !question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && labels.count <= 12 &&
            labels.allSatisfy { !$0.isEmpty } && Set(labels).count == labels.count
    }
}

public struct AgentDecision: Codable, Equatable {
    public enum Action: String, Codable { case once, remember, deny, answer, handoff, received }
    public let id: UUID
    public let action: Action
    public let reason: String
    public let answers: [String:String]

    public init(_ id: UUID, _ action: Action, reason: String = "", answers: [String:String] = [:]) {
        self.id = id
        self.action = action
        self.reason = reason
        self.answers = answers
    }
}

/// One live request per connection. Neither prompts nor decisions belong in Events/.
public struct AgentRequest: Codable, Identifiable, Equatable {
    public let id: UUID
    public let session: AgentSession
    public let event: String
    public let tool: String
    public let input: String
    public let questions: [AgentQuestion]
    public let document: ReadRule?
    public let step: SessionStep.Kind?
    public static let lifetime: TimeInterval = 85
    public var deadline: Date { session.updatedAt.addingTimeInterval(Self.lifetime) }
    public var isScript: Bool { event == "ask" || step != nil }
    public var label: String { questions.isEmpty ? "等待批准 " + tool : "需要你回答" }

    private init?(provider: String, row: [String:Any], event: String, tool: String, input: String,
                  questions: [AgentQuestion] = [], document: ReadRule? = nil, step: SessionStep.Kind? = nil) {
        guard let name = Bridge.providers[provider], let raw = row["session_id"] as? String,
              !raw.isEmpty, raw.utf8.count <= 512, let path = row["cwd"] as? String, path.hasPrefix("/"),
              path.utf8.count < 4096, input.utf8.count <= 16384, tool.utf8.count <= 160,
              questions.count <= 4, questions.allSatisfy(\.valid),
              Set(questions.map(\.question)).count == questions.count else { return nil }
        let child = provider == "claude" ? row["agent_id"] as? String : nil
        if let child, child.isEmpty || child.utf8.count > 512 { return nil }
        let key = provider == "claude" ? AgentSession.claudeID(raw,child:child) : provider + ":" + raw
        id = UUID()
        self.event = event
        self.tool = tool
        self.input = input
        self.questions = questions
        self.document = document
        self.step = step
        let scripted = event == "ask" || step != nil
        session = AgentSession(id:key, provider:scripted && provider == "gemini" ? "Gemini" : name, project:URL(fileURLWithPath:path).lastPathComponent,
            detail:questions.isEmpty ? "等待批准 " + tool : "需要你回答", state:step == nil ? .waiting : .working,
            updatedAt:Date(),cwd:path,origin:child != nil ? "子任务" : scripted ? "脚本" : "Hook")
    }

    // Require the client's own event name to agree with the installed hook.
    public static func hook(provider: String, event: String?, row: [String:Any]) -> Self? {
        guard provider == "codex" || provider == "claude",
              let kind = row["hook_event_name"] as? String, kind == (event ?? kind),
              let tool = row["tool_name"] as? String, !tool.isEmpty, tool != "ExitPlanMode",
              let params = row["tool_input"] as? [String:Any],
              let bytes = try? JSONSerialization.data(withJSONObject:params, options:[.sortedKeys,.prettyPrinted,.withoutEscapingSlashes]),
              bytes.count <= 16384 else { return nil }
        let input = String(decoding:bytes,as:UTF8.self)
        // Never present text that can silently change the direction of a command in the UI.
        let unsafe = CharacterSet(charactersIn:"\u{061C}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        guard tool.rangeOfCharacter(from:unsafe.union(.controlCharacters)) == nil,
              input.rangeOfCharacter(from:unsafe) == nil else { return nil }
        // Give deferred questions back to the native dialog, without asking a second time.
        if tool == "AskUserQuestion" {
            guard provider == "claude", kind == "PreToolUse", params["answers"] == nil,
                  let array = params["questions"] as? [[String:Any]], !array.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject:array),
                  let questions = try? JSONDecoder().decode([AgentQuestion].self, from:data) else { return nil }
            return Self(provider:provider,row:row,event:kind,tool:tool,input:"",questions:questions)
        }
        guard kind == "PermissionRequest", !params.isEmpty else { return nil }
        let document = provider == "claude" ? ReadRule.requested(row) : nil
        return Self(provider:provider,row:row,event:kind,tool:tool,input:input,document:document)
    }

    public static func question(provider: String, row: [String:Any], data: Data) -> Self? {
        guard data.count <= 16384, let question = try? JSONDecoder().decode(AgentQuestion.self,from:data) else { return nil }
        return Self(provider:provider,row:row,event:"ask",tool:"",input:"",questions:[question])
    }

    public static func entry(provider: String, row: [String:Any], kind: SessionStep.Kind, text: String) -> Self? {
        let step = SessionStep(kind,text)
        guard !step.text.isEmpty else { return nil }
        return Self(provider:provider,row:row,event:"step",tool:"",input:step.text,step:kind)
    }

    public func accepts(_ response: AgentDecision, now: Date = Date()) -> Bool {
        guard response.id == id, response.reason.utf8.count <= 4096, now < deadline else { return false }
        switch response.action {
        case .once: return questions.isEmpty && step == nil
        case .remember: return document != nil && !isScript
        case .received: return step != nil
        case .handoff: return true
        case .deny: return step == nil
        case .answer:
            return !questions.isEmpty && questions.count == response.answers.count && questions.allSatisfy {
                guard let value = response.answers[$0.question] else { return false }
                return !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && value.utf8.count <= 4096
            }
        }
    }

    public func hookOutput(_ reply: AgentDecision, row: [String:Any]) -> [String:Any]? {
        guard !isScript, accepts(reply), reply.action != .handoff else { return nil }
        let denial = reply.reason.isEmpty ? "用户拒绝了此操作" : reply.reason
        var body: [String:Any] = ["hookEventName":event]
        if event == "PreToolUse" {
            if reply.action == .deny {
                body["permissionDecision"] = "deny"
                body["permissionDecisionReason"] = denial
            } else {
                guard reply.action == .answer, var params = row["tool_input"] as? [String:Any] else { return nil }
                params["answers"] = reply.answers
                body["permissionDecision"] = "allow"
                body["updatedInput"] = params
            }
        } else {
            body["decision"] = reply.action == .deny ? ["behavior":"deny","message":denial] : ["behavior":"allow"]
        }
        return ["hookSpecificOutput":body]
    }
}
