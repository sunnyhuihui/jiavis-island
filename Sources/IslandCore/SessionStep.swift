import Foundation

/// Deliberately separate from the serializable status snapshot. Only public
/// messages and a small allowlist of tool fields are eligible for rendering.
public struct SessionStep: Equatable {
    public enum Kind: String, Codable { case user, assistant, tool, result, question }
    public enum Attachment: Equatable {
        case link(String,String,Bool)
        case bytes(String,Data)
    }
    public let attachments: [Attachment]
    public let kind: Kind
    public let text: String
    public let date: Date?

    public init(_ kind: Kind, _ value: String, date: Date? = nil, attachments: [Attachment] = []) {
        self.attachments = attachments
        self.kind = kind
        self.date = date
        let limit = kind == .tool ? 700 : kind == .assistant ? 96000 : 24000
        var prefix = String(value.prefix(limit + 1))
        if kind == .assistant, prefix.count > limit {
            prefix = "…\n" + String(value.suffix(limit-2))
        }
        if kind == .assistant && prefix.contains("<oai-mem-citation>") {
            prefix = prefix.replacingOccurrences(of:#"(?s)<oai-mem-citation>.*?(?:</oai-mem-citation>|\z)"#,
                with:"",options:.regularExpression)
        }
        let trimmed = String(prefix.prefix(limit)).trimmingCharacters(in:.whitespacesAndNewlines)
        text = Self.redacted(trimmed) + (prefix.count > limit ? "…" : "")
    }

    public static func redacted(_ value: String) -> String {
        sensitive.stringByReplacingMatches(in:value,range:NSRange(value.startIndex...,in:value),withTemplate:"••••")
    }

    private static let sensitive = try! NSRegularExpression(
        pattern:#"(?i)\b(?:(?:sk-|gh[pousr]_|github_pat_|hf_|xox[baprs]-)[a-z0-9_.\-]{12,}|bearer\s+\S+|(?:[a-z0-9_]*(?:api[_-]?key|password|secret|token|authorization))["']?\s*[:=]\s*["']?[^\s"']+)"#)
}

/// Owned by one open detail panel. Closing the panel drops its cached messages.
public final class TranscriptPage {
    fileprivate var key = ""
    fileprivate var end: UInt64 = 0
    fileprivate var steps = [SessionStep]()
    fileprivate var partial: (id:String,text:String)?
    public fileprivate(set) var bytesRead: UInt64 = 0
    public fileprivate(set) var hasEarlier = false
    public init() {}
}

enum Transcript {
    typealias Row = [String:Any]
    static let legacyLimit = 4 * 1024 * 1024

    static func legacy(_ data: Data) -> (Row, [Row])? {
        guard let root = try? JSONSerialization.jsonObject(with:data) as? Row,
              let messages = root["messages"] as? [Row] else { return nil }
        return (root,messages)
    }

    static func read(file: FileHandle, agent: LocalAgent, legacyJSON: Bool, limit: Int, includeTools: Bool,
                     key: String, page: TranscriptPage?) throws -> [SessionStep] {
        let size = try file.seekToEnd()
        let budget = legacyJSON ? legacyLimit : (limit > 40 ? 24 : 8) * 1024 * 1024
        let append = !legacyJSON && page?.key == key && (page?.end ?? .max) < size
        if !append {
            page?.key = ""
            page?.end = 0
            page?.steps = []
            page?.partial = nil
            page?.hasEarlier = false
        }
        if legacyJSON && size > budget { return [] }
        let cursor = append ? page?.end ?? 0 : 0
        let start = max(cursor,size > budget ? size - UInt64(budget) : 0)
        try file.seek(toOffset:start)
        guard let data = try file.read(upToCount:budget) else { return [] }
        page?.bytesRead += UInt64(data.count)
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        // Newest first. Count *visible* messages instead of raw log records.
        var steps = [SessionStep]()
        var chunks = [String]()
        var part: String?
        var boundary = false
        func insert(_ item: SessionStep) {
            if let previous = steps.last, agent == .codex, previous.kind == .assistant, item.kind == .assistant,
               previous.text == item.text, (previous.attachments.isEmpty || previous.attachments == item.attachments ||
               item.attachments.isEmpty) {
                if previous.attachments.isEmpty && !item.attachments.isEmpty { steps[steps.count-1] = item }
                return
            }
            if !item.text.isEmpty || !item.attachments.isEmpty { steps.append(item) }
        }
        func consume(_ row: Row) {
            if !boundary, let (id,fragment) = delta(row,agent:agent) {
                if part == nil { part = id }
                if part == id { chunks.append(fragment) }
                return
            }
            let entries = display(row,agent:agent,includeTools:includeTools).filter { includeTools || ($0.0 != .tool && $0.0 != .result) }
            let files = attachments(row,agent:agent)
            guard !entries.isEmpty || !files.isEmpty else { return }
            if !files.isEmpty || entries.contains(where:{ $0.0 == .user || $0.0 == .assistant }) { boundary = true }
            let rawDate = row["timestamp"] ?? row["created_at"]
            let date = ActivityReader.timestamp(rawDate) ?? (rawDate as? String).flatMap {
                fractional.date(from:$0) ?? iso.date(from:$0)
            }
            let owner = entries.firstIndex(where:{ $0.0 == .user || $0.0 == .assistant })
            if owner == nil, !files.isEmpty {
                let payload = row["payload"] as? Row
                let kind = (payload?["item"] as? Row)?["type"] as? String
                let assistant = row["type"] as? String == "assistant" || row["role"] as? String == "assistant"
                    || kind == "AgentMessage" || payload?["role"] as? String == "assistant"
                insert(SessionStep(assistant ? .assistant : .user,"",date:date,attachments:files))
            }
            for i in entries.indices.reversed() {
                let (kind,text) = entries[i]
                insert(SessionStep(kind,text,date:date,attachments:i == owner ? files : []))
            }
        }
        if legacyJSON {
            if let (_,rows) = legacy(data) {
                for row in rows.reversed() { consume(row); if steps.count >= limit { break } }
            }
        } else {
            var upper = data.endIndex
            let newline = Data([10])
            while upper > 0 && steps.count < limit {
                let end = upper
                let lower = data.range(of:newline,options:.backwards,in:0..<end)?.upperBound ?? 0
                upper = max(0,lower-1)
                guard lower < end, lower > 0 || start == cursor, end-lower <= legacyLimit else { continue }
                let raw = data[lower..<end]
                if agent == .codex {
                    // Ignore bulk tool output and context blobs before allocating JSON objects.
                    let prefix = String(decoding:raw.prefix(300),as:UTF8.self)
                    if prefix.contains(#""type":"token_usage_record""#) || prefix.contains(#""type":"turn_context""#) ||
                       prefix.contains(#""type":"token_count""#) || prefix.contains(#""type":"reasoning""#) ||
                       prefix.contains(#""type":"Reasoning""#) || prefix.contains(#""role":"user""#) && prefix.contains(#""type":"response_item""#) ||
                       (!includeTools && (prefix.contains(#""type":"function_call_output""#) ||
                                          prefix.contains(#""type":"custom_tool_call_output""#))) { continue }
                }
                guard let row = try? JSONSerialization.jsonObject(with:raw) as? Row else { continue }
                consume(row)
            }
        }
        if let page, append && start == cursor {
            if !boundary, let prior = page.partial, part == nil || part == prior.id {
                part = prior.id
                chunks.append(prior.text)
            }
            for prior in page.steps.reversed() where steps.count < limit { insert(prior) }
        }
        // Store the in-flight message separately so a final item replaces it
        // exactly once, even if the file grows between two deltas.
        let partial = part.map { (id:$0,text:String(chunks.reversed().joined().suffix(96000))) }
        var result = Array(steps.prefix(limit).reversed())
        if let page {
            let carried = append && start == cursor && page.hasEarlier
            page.hasEarlier = carried || start > cursor || steps.count >= limit
        }
        if !legacyJSON, data.last == 10, let page {
            page.key = key
            page.end = start + UInt64(data.count)
            page.steps = result
            page.partial = partial
        }
        if let partial {
            let line = SessionStep(.assistant,partial.text)
            if !line.text.isEmpty { result.append(line) }
            if result.count > limit { result.removeFirst() }
        }
        return result
    }

    private static func delta(_ row: Row, agent: LocalAgent) -> (String,String)? {
        guard visible(row) else { return nil }
        if agent == .codex {
            if row["type"] as? String == "event_msg", let event = row["payload"] as? Row, visible(event),
               ["agent_message_content_delta","agent_message_delta"].contains(event["type"] as? String ?? ""),
               let value = event["delta"] as? String {
                return (event["item_id"] as? String ?? "",value)
            }
            if row["method"] as? String == "item/agentMessage/delta", let params = row["params"] as? Row, visible(params),
               let id = params["itemId"] as? String, let value = params["delta"] as? String { return (id,value) }
        }
        if agent == .workbuddy, row["type"] as? String == "stream_event", row["parent_tool_use_id"] as? String == nil,
           let event = row["event"] as? Row, visible(event), event["type"] as? String == "content_block_delta",
           let data = event["delta"] as? Row, visible(data), data["type"] as? String == "text_delta",
           let text = data["text"] as? String { return ("",text) }
        return nil
    }

    /// Desktop emits completed user/agent items in addition to CLI event messages.
    /// Never treat a model input envelope (which can include setup instructions) as a user message.
    private static func publicItem(_ event: Row) -> Row? {
        guard event["type"] as? String == "item_completed", let item = event["item"] as? Row,
              let kind = item["type"] as? String, ["UserMessage","AgentMessage"].contains(kind), visible(item) else { return nil }
        if let phase = item["phase"] as? String, !["commentary","final_answer","final","public"].contains(phase) { return nil }
        return item
    }

    private static func attachments(_ row: Row, agent: LocalAgent) -> [SessionStep.Attachment] {
        guard visible(row), let type = row["type"] as? String else { return [] }
        let message: Row
        switch agent {
        case .codex:
            guard let event = row["payload"] as? Row, visible(event),
                  (type == "event_msg" && (["user_message","agent_message"].contains(event["type"] as? String ?? "") || publicItem(event) != nil)) ||
                  (type == "response_item" && event["type"] as? String == "message" && event["role"] as? String == "assistant")
            else { return [] }
            message = publicItem(event) ?? event
        case .antigravity:
            guard ["USER_INPUT","AGENT_RESPONSE","PLANNER_RESPONSE"].contains(type) else { return [] }
            message = row
        case .workbuddy:
            guard type == "message", ["assistant","user"].contains(row["role"] as? String ?? "") else { return [] }
            message = row
        case .claude:
            guard ["assistant","user"].contains(type), let body = row["message"] as? Row, visible(body) else { return [] }
            message = body
        case .gemini:
            guard type == "user" || type == "gemini" else { return [] }
            message = row
        }
        var refs = [SessionStep.Attachment]()
        func add(_ raw: Any?, _ label: String, image: Bool) {
            guard let raw = raw as? String, !raw.isEmpty, refs.count < 12 else { return }
            if raw.hasPrefix("data:image/"), let comma = raw.firstIndex(of:","),
               raw[..<comma].hasSuffix(";base64"), raw.utf8.count <= 3*1024*1024,
               let data = Data(base64Encoded:String(raw[raw.index(after:comma)...])), !data.isEmpty {
                refs.append(.bytes(label,data))
            } else if !raw.hasPrefix("data:"), raw.utf8.count <= 4096,
                      raw.rangeOfCharacter(from:.controlCharacters) == nil {
                let safe = SessionStep(.user,raw).text
                if !safe.contains("••••") { refs.append(.link(String(label.prefix(100)),safe,image)) }
            }
        }
        for field in ["local_images","localImages","images","attachments","files","content"] {
            guard let items = message[field] as? [Any] else { continue }
            for obj in items.prefix(40) {
                if let part = obj as? Row, visible(part) {
                    let type = (part["type"] as? String ?? "").lowercased()
                    if agent == .workbuddy, ["image_blob_ref","file_blob_ref"].contains(type) {
                        guard let path = part["blob_path"] as? String,
                              path.range(of:#"/\.workbuddy/blobs/[0-9a-f]{2}/[0-9a-f]{64}\.[a-zA-Z0-9]+$"#,options:.regularExpression) != nil else { continue }
                        let label = part["original_filename"] as? String ?? ""
                        add(path,(label as NSString).lastPathComponent,image:type == "image_blob_ref")
                        continue
                    }
                    guard field != "content" || ["image","local_image","input_image","output_image","image_url","file","input_file","document"].contains(type) else { continue }
                    let source = part["source"] as? Row
                    let image = type.contains("image") || field.contains("image")
                    let label = part["filename"] as? String ?? part["name"] as? String ?? ""
                    if image, let base = source?["data"] as? String, source?["type"] as? String == "base64" {
                        add("data:image/png;base64," + base,label,image:true)
                    } else {
                        let linked = (part["image_url"] as? Row)?["url"] ?? part["image_url"] ?? part["url"]
                        let path = part["path"] ?? part["file_path"] ?? part["filePath"]
                        add(path ?? linked ?? source?["url"],label,image:image)
                    }
                } else if field != "content" { add(obj,"",image:field.lowercased().contains("image")) }
            }
        }
        // Some Codex desktop versions put file paths only in a user header.
        // Keep structured entries in preference to a duplicate header.
        if agent == .codex, ["UserMessage","user_message"].contains(message["type"] as? String ?? "") {
            let input = text(message["content"] ?? message["message"])
            if let header = fileHeader(input) {
                for line in header.split(separator:"\n").prefix(60) where line.hasPrefix("## ") {
                    guard let split = line.range(of:": /") else { continue }
                    let name = String(line[..<split.lowerBound].dropFirst(3))
                    let path = "/" + line[split.upperBound...]
                    guard name == (path as NSString).lastPathComponent, !name.isEmpty,
                          !refs.contains(where: { if case .link(_,let raw,_) = $0 { return raw == path }; return false })
                    else { continue }
                    add(path,name,image:MessageDocument.imageExtensions.contains((name as NSString).pathExtension.lowercased()))
                }
            }
        }
        return refs
    }

    private static func fileHeader(_ input: String) -> Substring? {
        guard input.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("# Files mentioned by the user:"),
              let marker = input.range(of:"\n## My request:") else { return nil }
        return input[..<marker.lowerBound]
    }

    private static func userInput(_ body: String) -> String {
        guard let header = fileHeader(body) else { return body }
        return String(body[header.endIndex...].dropFirst("\n## My request:".count))
    }

    private static func text(_ raw: Any?) -> String {
        if let value = raw as? String { return value }
        guard let parts = raw as? [Any] else { return "" }
        return parts.compactMap { part -> String? in
            if let value = part as? String { return value }
            guard let block = part as? Row, visible(block),
                  ["","text","input_text","output_text"].contains((block["type"] as? String ?? "").lowercased()) else { return nil }
            return block["text"] as? String
        }.joined(separator:"\n")
    }

    private static func tool(_ row: Row, includeTools: Bool) -> (SessionStep.Kind,String) {
        let name = row["name"] as? String ?? "Tool"
        let question = name.lowercased().contains("askuser") || name.lowercased().contains("request_user_input")
        guard includeTools || question else { return (.tool,"") }
        var input = row["input"] as? Row ?? row["args"] as? Row ?? row["arguments"] as? Row
        if input == nil, let raw = row["arguments"] as? String {
            input = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? Row
        }
        if question {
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

    private static func display(_ row: Row, agent: LocalAgent, includeTools: Bool) -> [(SessionStep.Kind,String)] {
        guard visible(row), let type = row["type"] as? String else { return [] }
        switch agent {
        case .codex:
            guard let event = row["payload"] as? Row, visible(event), let kind = event["type"] as? String else { return [] }
            switch (type,kind) {
            case ("event_msg","item_completed"):
                guard let item = publicItem(event) else { return [] }
                let body = text(item["content"])
                if item["type"] as? String == "UserMessage" { return [(.user,userInput(body))] }
                return [(.assistant,body)]
            case ("event_msg","user_message"): return [(.user,userInput(text(event["message"])))]
            case ("event_msg","agent_message"): return [(.assistant,text(event["message"]))]
            case ("response_item","message") where event["role"] as? String == "assistant":
                return [(.assistant,text(event["content"]))]
            case ("response_item","function_call"),("event_msg","function_call"),
                 ("response_item","custom_tool_call"),("event_msg","custom_tool_call"): return [tool(event,includeTools:includeTools)]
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
                case "tool_use": return tool(block,includeTools:includeTools)
                case "tool_result": return (.result,block["is_error"] as? Bool == true ? "工具执行失败" : "工具已返回")
                default: return nil
                }
            }
        case .antigravity:
            let value = text(row["content"])
            if type == "USER_INPUT" { return [(.user,Antigravity.request(value))] }
            guard ["PLANNER_RESPONSE","AGENT_RESPONSE"].contains(type) else { return [] }
            return [(.assistant,value)]
        case .workbuddy:
            switch type {
            case "message" where row["role"] as? String == "user": return [(.user,text(row["content"]))]
            case "message" where row["role"] as? String == "assistant": return [(.assistant,text(row["content"]))]
            case "function_call": return [tool(row,includeTools:includeTools)]
            case "function_call_result": return [(.result,row["status"] as? String == "failed" ? "工具执行失败" : "工具已返回")]
            default: return []
            }
        case .gemini:
            guard type == "gemini" || type == "user" else { return [] }
            var entries: [(SessionStep.Kind,String)] = [(type == "user" ? .user : .assistant,text(row["displayContent"] ?? row["content"]))]
            for call in row["toolCalls"] as? [Row] ?? [] {
                entries.append(tool(call,includeTools:includeTools))
                if call["result"] != nil { entries.append((.result,call["status"] as? String == "error" ? "工具执行失败" : "工具已返回")) }
            }
            return entries
        }
    }
}
