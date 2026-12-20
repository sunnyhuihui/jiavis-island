import Foundation

/// Deliberately separate from the serializable status snapshot. Only public
/// messages and a small allowlist of tool fields are eligible for rendering.
public struct SessionStep: Equatable {
    public enum Kind: String, Codable { case user, assistant, tool, result, question }
    public let kind: Kind
    public let text: String
    public let date: Date?

    public init(_ kind: Kind, _ value: String, date: Date? = nil) {
        self.kind = kind
        self.date = date
        let limit = kind == .tool ? 700 : 3600
        let prefix = String(value.prefix(limit + 1))
        let trimmed = String(prefix.prefix(limit)).trimmingCharacters(in:.whitespacesAndNewlines)
        text = Self.sensitive.stringByReplacingMatches(in:trimmed,range:NSRange(trimmed.startIndex...,in:trimmed),
                                                        withTemplate:"••••") + (prefix.count > limit ? "…" : "")
    }

    private static let sensitive = try! NSRegularExpression(
        pattern:#"(?i)\b(?:(?:sk-|gh[pousr]_|github_pat_|hf_|xox[baprs]-)[a-z0-9_.\-]{12,}|bearer\s+\S+|(?:[a-z0-9_]*(?:api[_-]?key|password|secret|token|authorization))["']?\s*[:=]\s*["']?[^\s"']+)"#)
}

enum Transcript {
    typealias Row = [String:Any]
    static let legacyLimit = 4 * 1024 * 1024

    static func legacy(_ data: Data) -> (Row, [Row])? {
        guard let root = try? JSONSerialization.jsonObject(with:data) as? Row,
              let messages = root["messages"] as? [Row] else { return nil }
        return (root,messages)
    }

    static func read(file: FileHandle, agent: LocalAgent, legacyJSON: Bool, limit: Int) throws -> [SessionStep] {
        let size = try file.seekToEnd()
        let budget = legacyJSON ? legacyLimit : (limit > 40 ? 2 * 1024 * 1024 : 512 * 1024)
        if legacyJSON && size > budget { return [] }
        let start = size > budget ? size - UInt64(budget) : 0
        try file.seek(toOffset:start)
        guard let data = try file.read(upToCount:budget) else { return [] }
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        var steps = [SessionStep]()
        func consume(_ row: Row) {
            let date = ActivityReader.timestamp(row["timestamp"]) ?? (row["timestamp"] as? String).flatMap {
                fractional.date(from:$0) ?? iso.date(from:$0)
            }
            for (kind,text) in display(row,agent:agent) where !text.isEmpty {
                let item = SessionStep(kind,text,date:date)
                if let previous = steps.last, previous.kind == item.kind, previous.text == item.text,
                   agent == .codex, kind == .assistant { continue }
                if !item.text.isEmpty { steps.append(item) }
            }
        }
        if legacyJSON {
            if let (_,rows) = legacy(data) { rows.suffix(limit*3).forEach(consume) }
        } else {
            // Scan backwards so a burst of small metadata records stays cheap.
            var rows = [Row]()
            var upper = data.endIndex
            while upper > 0 && rows.count < limit * 4 + 32 {
                let end = upper
                let lower = data[..<end].lastIndex(of:10).map { $0+1 } ?? 0
                upper = max(0,lower-1)
                guard lower < end, lower > 0 || start == 0, end-lower <= 256*1024,
                      let row = try? JSONSerialization.jsonObject(with:data[lower..<end]) as? Row else { continue }
                guard row["type"] as? String != "turn_context",
                      (row["payload"] as? Row)?["type"] as? String != "token_count" else { continue }
                rows.append(row)
            }
            rows.reversed().forEach(consume)
        }
        return Array(steps.suffix(limit))
    }

    private static func text(_ raw: Any?) -> String {
        if let value = raw as? String { return value }
        guard let parts = raw as? [Any] else { return "" }
        return parts.compactMap { part -> String? in
            if let value = part as? String { return value }
            guard let block = part as? Row, visible(block),
                  ["","text","input_text","output_text"].contains(block["type"] as? String ?? "") else { return nil }
            return block["text"] as? String
        }.joined(separator:"\n")
    }

    private static func tool(_ row: Row) -> (SessionStep.Kind,String) {
        let name = row["name"] as? String ?? "Tool"
        var input = row["input"] as? Row ?? row["args"] as? Row ?? row["arguments"] as? Row
        if input == nil, let raw = row["arguments"] as? String {
            input = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Row
        }
        if name.lowercased().contains("askuser") || name.lowercased().contains("request_user_input") {
            let prompts = (input?["questions"] as? [Row])?.compactMap { $0["question"] as? String }
            return (.question,prompts?.joined(separator:"\n") ?? "等待你回答")
        }
        let summary = ["cmd","command","file_path","path","pattern"].compactMap { input?[$0] as? String }.first
        return (.tool,name + (summary.map { "  ·  " + $0 } ?? ""))
    }

    private static func visible(_ row: Row) -> Bool {
        if row["thought"] as? Bool == true || row["isMeta"] as? Bool == true { return false }
        if let channel = row["channel"] as? String, !["commentary","final","public"].contains(channel) { return false }
        if let phase = row["phase"] as? String, ["analysis","reasoning","internal","summary"].contains(phase) { return false }
        return true
    }

    private static func display(_ row: Row, agent: LocalAgent) -> [(SessionStep.Kind,String)] {
        guard visible(row), let type = row["type"] as? String else { return [] }
        switch agent {
        case .codex:
            guard let event = row["payload"] as? Row, visible(event), let kind = event["type"] as? String else { return [] }
            switch (type,kind) {
            case ("event_msg","user_message"): return [(.user,text(event["message"]))]
            case ("event_msg","agent_message"): return [(.assistant,text(event["message"]))]
            case ("response_item","message") where event["role"] as? String == "assistant":
                return [(.assistant,text(event["content"]))]
            case ("response_item","function_call"),("event_msg","function_call"),
                 ("response_item","custom_tool_call"),("event_msg","custom_tool_call"): return [tool(event)]
            case ("response_item","function_call_output"),("response_item","custom_tool_call_output"),
                 ("event_msg","function_call_output"),("event_msg","custom_tool_call_output"):
                return [(.result,"工具已返回")]
            case ("event_msg","request_user_input"): return [(.question,"等待你回答")]
            default: return []
            }
        case .claude:
            guard ["assistant","user"].contains(type),let message = row["message"] as? Row, visible(message) else { return [] }
            let kind: SessionStep.Kind = type == "user" ? .user : .assistant
            guard let blocks = message["content"] as? [Row] else { return [(kind,text(message["content"]))] }
            return blocks.compactMap { block in
                switch block["type"] as? String {
                case "text" where visible(block): return (kind,text(block["text"]))
                case "tool_use": return tool(block)
                case "tool_result": return (.result,block["is_error"] as? Bool == true ? "工具执行失败" : "工具已返回")
                default: return nil
                }
            }
        case .workbuddy:
            switch type {
            case "message" where row["role"] as? String == "user": return [(.user,text(row["content"]))]
            case "message" where row["role"] as? String == "assistant": return [(.assistant,text(row["content"]))]
            case "function_call": return [tool(row)]
            case "function_call_result": return [(.result,row["status"] as? String == "failed" ? "工具执行失败" : "工具已返回")]
            default: return []
            }
        case .gemini:
            guard type == "gemini" || type == "user" else { return [] }
            var entries: [(SessionStep.Kind,String)] = [(type == "user" ? .user : .assistant,text(row["displayContent"] ?? row["content"]))]
            for call in row["toolCalls"] as? [Row] ?? [] {
                entries.append(tool(call))
                if call["result"] != nil { entries.append((.result,call["status"] as? String == "error" ? "工具执行失败" : "工具已返回")) }
            }
            return entries
        }
    }
}
