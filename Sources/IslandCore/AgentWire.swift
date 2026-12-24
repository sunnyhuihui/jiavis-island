import Foundation

/// A narrow decoder for public messages only. Never project prompts from init,
/// tool arguments, stderr, reasoning summaries, private blocks or raw SSE dumps.
public struct AgentWire {
    public enum Output: Equatable {
        case session(String), turn(String), progress(String)
        case delta(String,String), message(String,String)
        case completed, cancelled, failed(String)
    }
    public typealias Row = [String:Any]
    public let agent: TaskAgent
    private var seen = Set<String>()
    private var wbIndex = 0
    private var hasText = false
    public private(set) var thread: String?
    public private(set) var turn: String?

    public init(_ agent: TaskAgent) { self.agent = agent }
    public static func validID(_ id: String) -> Bool { UUID(uuidString:id) != nil }
    public mutating func bind(_ id: String) { thread = id }

    public mutating func read(_ row: Row) -> [Output] {
        switch agent {
        case .codex: return codex(row)
        case .antigravity: return gravity(row)
        case .workbuddy: return buddy(row)
        }
    }

    private mutating func codex(_ row: Row) -> [Output] {
        guard let method = row["method"] as? String, let params = row["params"] as? Row,
              let id = params["threadId"] as? String, id == thread else { return [] }
        let data = params["turn"] as? Row
        let current = params["turnId"] as? String ?? data?["id"] as? String
        if method == "turn/started", let current, turn == nil {
            turn = current
            return [.turn(current)]
        }
        guard let turn, current == turn else { return [] }
        switch method {
        case "item/agentMessage/delta":
            guard let part = params["itemId"] as? String, let text = params["delta"] as? String else { return [] }
            return [.delta(part,text)]
        case "item/completed":
            guard let item = params["item"] as? Row, item["type"] as? String == "agentMessage",
                  let part = item["id"] as? String, let text = item["text"] as? String,
                  ["commentary","final_answer","public","final"].contains(item["phase"] as? String ?? "public") else { return [] }
            return [.message(part,text)]
        case "turn/completed":
            switch data?["status"] as? String {
            case "completed": return [.completed]
            case "interrupted","cancelled": return [.cancelled]
            default: return [.failed("Codex 未完成，请检查客户端登录和额度")]
            }
        default: return []
        }
    }

    private mutating func gravity(_ row: Row) -> [Output] {
        guard let event = row["event"] as? String else { return [] }
        let body = row[event] as? Row ?? [:]
        var changes = [Output]()
        if let id = row["conversation_id"] as? String ?? body["conversation_id"] as? String {
            guard id == thread || thread == nil else { return [.failed("反重力会话已变化")] }
            if thread == nil && Self.validID(id) { thread = id; changes.append(.session(id)) }
        }
        if event == "step_update", body["step_type"] as? String == "agent_response",
           let text = body["text_delta"] as? String, !text.isEmpty {
            changes.append(.delta("step-\(body["step_index"] as? Int ?? 0)",text))
            hasText = true
        } else if event == "result" {
            if !hasText, let text = body["response"] as? String { changes.append(.message("answer",text)) }
            changes.append(body["status"] as? String == "SUCCESS" ? .completed : .failed("反重力任务未完成，请检查登录和授权"))
        }
        return changes
    }

    private mutating func buddy(_ row: Row) -> [Output] {
        guard row["parent_tool_use_id"] as? String == nil else { return [] }
        var changes = [Output]()
        if let id = row["session_id"] as? String, Self.validID(id) {
            guard thread == nil || thread == id else { return [.failed("WorkBuddy 会话已变化")] }
            if thread == nil { thread = id; changes.append(.session(id)) }
        }
        switch row["type"] as? String {
        case "stream_event":
            guard let event = row["event"] as? Row else { return changes }
            if event["type"] as? String == "content_block_delta", let delta = event["delta"] as? Row,
               delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
                hasText = true
                changes.append(.delta("part-\(wbIndex)",text))
            }
        case "assistant":
            guard let msg = row["message"] as? Row, msg["role"] as? String == "assistant" else { return changes }
            if let id = msg["id"] as? String, !seen.insert(id).inserted { return changes }
            let text = (msg["content"] as? String) ?? (msg["content"] as? [Row] ?? []).compactMap {
                $0["type"] as? String == "text" ? $0["text"] as? String : nil
            }.joined(separator:"\n")
            if !text.isEmpty {
                hasText = true
                changes.append(.message("part-\(wbIndex)",text))
                wbIndex += 1
            }
        case "result":
            if row["is_error"] as? Bool == true || (row["subtype"] as? String)?.hasPrefix("error") == true {
                changes.append(.failed("WorkBuddy 未完成，请检查客户端登录和项目权限"))
            } else {
                if !hasText, let result = row["result"] as? String { changes.append(.message("answer",result)) }
                changes.append(.completed)
            }
        default: break
        }
        return changes
    }
}
