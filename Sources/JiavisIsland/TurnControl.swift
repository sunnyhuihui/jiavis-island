import AppKit
import IslandCore

enum TurnCommand: Equatable {
    case steer(String), interrupt

    var valid: Bool {
        if case .steer(let text) = self {
            return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && text.utf8.count <= 8192
        }
        return true
    }
}

enum TurnResult: Equatable {
    case sent, submitted, stopping, noConnection, changed, uncertain, draft, manualSend

    var message: String {
        switch self {
        case .sent: return "已发送指引"
        case .submitted: return "已交给客户端，请在会话中查看进度"
        case .stopping: return "已请求停止，正在等待状态更新"
        case .noConnection: return "未连接到目标会话，请前往客户端"
        case .changed: return "会话或轮次已变化，本次未执行"
        case .uncertain: return "没有收到回执，请先到客户端核对，避免重复操作"
        case .draft: return "客户端已有草稿，已保留原内容"
        case .manualSend: return "已填入客户端，请核对后手动发送"
        }
    }
}

/// Only address an already loaded turn. Never start, resume, fork or retry it.
/// Drop the connection immediately after its response.
enum CodexTurn {
    static func eligible(_ item: AgentSession) -> Bool {
        item.origin != "脚本" && item.provider == "Codex" && item.id.hasPrefix("codex:") && item.isLive &&
            UUID(uuidString:item.sessionID) != nil && item.turnID?.isEmpty == false
    }

    static func deliver(_ command: TurnCommand, to item: AgentSession,
                        call: (String,[String:Any]) throws -> [String:Any]) -> TurnResult {
        guard eligible(item), let turn = item.turnID, command.valid else { return .changed }
        var attempted = false
        do {
            var params: [String:Any] = ["limit":100]
            for _ in 0..<8 {
                let page = try call("thread/loaded/list",params)
                guard let ids = page["data"] as? [String] else { return .noConnection }
                if ids.contains(item.sessionID) {
                    attempted = true
                    switch command {
                    case .steer(let text):
                        let response = try call("turn/steer",["threadId":item.sessionID, "expectedTurnId":turn,
                                                              "input":[["type":"text","text":text]]])
                        return response["turnId"] as? String == turn ? .sent : .uncertain
                    case .interrupt:
                        _ = try call("turn/interrupt",["threadId":item.sessionID,"turnId":turn])
                        return .stopping
                    }
                }
                guard let next = page["nextCursor"] as? String, !next.isEmpty else { break }
                params["cursor"] = next
            }
            return .noConnection
        } catch CodexSocket.Failure.rejected {
            return attempted ? .changed : .noConnection
        } catch {
            return attempted ? .uncertain : .noConnection
        }
    }
}
