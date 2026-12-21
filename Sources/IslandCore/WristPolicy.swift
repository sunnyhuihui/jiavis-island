import Foundation

/// Project labels and simple, fully described actions only. New tools default to Mac review.
public enum WristPolicy {
    private static let commands: Set<String> = [
        "pwd", "ls", "ls -la", "git status", "git status --short", "git diff --stat", "git diff --cached --stat"
    ]

    private static func label(_ value: String) -> String? {
        guard !value.isEmpty, value.count <= 40, !value.hasPrefix("."),
              value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) ||
                  " _.-()".unicodeScalars.contains($0) }) else { return nil }
        return value
    }

    private static func provider(_ item: AgentSession) -> String {
        Bridge.providers.values.contains(item.provider) || item.provider == "Gemini" ? item.provider : "Agent"
    }

    public static func notice(_ item: AgentSession, showProject: Bool) -> WristEvent? {
        let kind: WristEvent.Kind
        switch item.state {
        case .completed: kind = .completed
        case .failed: kind = .failed
        case .waiting: kind = .attention
        default: return nil
        }
        return WristEvent(kind:kind, agent:provider(item), project:showProject ? label(item.project) ?? "" : "",
                          created:item.updatedAt, deadline:kind == .attention ? item.updatedAt + 85 : nil)
    }

    private static func summary(_ request: AgentRequest) -> String? {
        guard request.event == "PermissionRequest", request.questions.isEmpty, !request.isScript,
              request.session.provider == "Claude Code" || request.session.provider == "Codex",
              let raw = try? JSONSerialization.jsonObject(with:Data(request.input.utf8)) as? [String:Any] else { return nil }
        if request.tool == "Read", let document = request.document {
            let relative = String(document.file.dropFirst(document.project.count + 1))
            guard relative.count <= 64, relative.split(separator:"/").allSatisfy({ label(String($0)) != nil })
            else { return nil }
            return "读取 " + relative
        }
        guard ["Bash", "exec_command", "shell_command"].contains(request.tool),
              let command = (raw["command"] ?? raw["cmd"]) as? String, commands.contains(command),
              raw.count == 1 else { return nil }
        return command
    }

    public static func request(_ request: AgentRequest, allowReplies: Bool, showProject: Bool) -> WristEvent {
        let item = request.session
        let project = showProject ? label(item.project) : nil
        let action = allowReplies && project != nil ? summary(request) : nil
        return WristEvent(id:request.id, kind:action == nil ? .attention : .approval,
                          agent:provider(item), project:project ?? "", summary:action ?? "",
                          created:item.updatedAt, deadline:request.deadline)
    }

    /// The watch never supplies the tool or project. Resolve against the same live connection again.
    public static func decision(_ choice: WristChoice, event: WristEvent, request: AgentRequest,
                                now: Date = Date()) -> AgentDecision? {
        guard choice.id == request.id, event.canRespond(at:now),
              event == self.request(request,allowReplies:true,showProject:true) else { return nil }
        if let doc = request.document {
            guard (try? ReadRule(project:URL(fileURLWithPath:doc.project),file:URL(fileURLWithPath:doc.file))) == doc
            else { return nil }
        }
        let answer = AgentDecision(choice.id,choice.action == .once ? .once : .deny)
        return request.accepts(answer,now:now) ? answer : nil
    }
}
