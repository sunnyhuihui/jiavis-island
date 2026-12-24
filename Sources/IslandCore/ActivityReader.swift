import Foundation

/// Single-queue reader. Retains offsets and status metadata, never conversation text.
public final class ActivityReader {
    private let roots: [URL]
    private let agents: [LocalAgent]
    private let includeTitles: Bool
    private let buddy: WorkBuddy?
    private let gravity: [Antigravity]
    public var workBuddyQueries: Int { buddy?.queries ?? 0 }
    public var watchPaths: [URL] { roots + (buddy?.paths ?? []) + gravity.flatMap(\.paths) }
    private let manager = FileManager.default
    private let nameIndex: URL?
    private var titles: [String:String] = [:]
    private var indexModified = Date.distantPast
    private var files: [URL: Log] = [:]
    private var lastDiscovery = Date.distantPast
    private let dates = ISO8601DateFormatter()
    private let plain = ISO8601DateFormatter()
    private let tailSize: UInt64 = 512 * 1024
    public private(set) var bytesRead: UInt64 = 0

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, includeTitles: Bool = false,
                sources: AgentSources = AgentSources()) {
        self.includeTitles = includeTitles
        var clients = LocalAgent.allCases.filter { !sources.disabled.contains($0) }
        var paths = clients.map { sources.directory($0, home:home) }
        if clients.contains(.antigravity) {
            for path in sources.directories(.antigravity,home:home).dropFirst() {
                clients.append(.antigravity)
                paths.append(path)
            }
        }
        agents = clients
        roots = paths
        gravity = zip(clients,paths).compactMap { $0.0 == .antigravity ? Antigravity(root:$0.1) : nil }
        nameIndex = includeTitles && agents.contains(.codex)
            ? sources.directory(.codex, home:home).deletingLastPathComponent().appendingPathComponent("session_index.jsonl") : nil
        buddy = agents.contains(.workbuddy) ? WorkBuddy(logs:sources.directory(.workbuddy, home:home), titles:includeTitles) : nil
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    public var locations: [URL] { roots }

    private struct Log {
        var session: AgentSession
        var child: String?
        var offset: UInt64 = 0
        var seenSize: UInt64 = 0  // Includes incomplete records after the last newline.
        var inode: UInt64 = 0
        var modified = Date.distantPast
        var discardFragment = false
    }

    private func accepts(_ url: URL, _ agent: LocalAgent) -> Bool {
        if agent == .antigravity {
            return gravity.contains { $0.id(url) != nil } && url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
        }
        if agent == .gemini {
            return ["json","jsonl"].contains(url.pathExtension) && url.lastPathComponent.hasPrefix("session-")
                && url.deletingLastPathComponent().lastPathComponent == "chats"
        }
        return url.pathExtension == "jsonl" && (agent != .codex || url.lastPathComponent.hasPrefix("rollout-"))
    }

    /// Only an indexed, still-identical file may supply the selected conversation.
    /// Never follow a path supplied by a hook or persist the returned text.
    public func steps(for id: String, limit: Int = 40, includeTools: Bool = true, page: TranscriptPage? = nil) -> [SessionStep] {
        let matches = files.filter { $0.value.session.id == id }
        guard matches.count == 1, let (url,log) = matches.first,
              let idx = roots.firstIndex(where:{ url.path.hasPrefix($0.path+"/") }),
              url.resolvingSymlinksInPath().path.hasPrefix(roots[idx].resolvingSymlinksInPath().path+"/") else { return [] }
        let fd = open(url.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_ino == log.inode, (st.st_mode & S_IFMT) == S_IFREG else { return [] }
        return (try? Transcript.read(file:handle,agent:agents[idx],legacyJSON:url.pathExtension == "json",
                                     limit:min(max(limit,1),160),includeTools:includeTools,
                                     key:"\(log.inode):\(id):\(limit):\(includeTools)",page:page)) ?? []
    }

    public func revision(for id: String) -> String? {
        guard let log = files.values.first(where:{ $0.session.id == id }) else { return nil }
        return "\(log.inode):\(log.seenSize):\(log.modified.timeIntervalSince1970)"
    }

    /// Paths are hints from FSEvents. The periodic rescan handles coalesced or dropped events.
    public func poll(now: Date = Date(), changed: [URL] = [], rescan: Bool = false) -> [AgentSession] {
        var recoveryBudget = 32 * 1024 * 1024
        let search = rescan || now.timeIntervalSince(lastDiscovery) >= 60
        var candidates = Set(changed.map { $0.standardizedFileURL })
        if search {
            lastDiscovery = now
            let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
            var found: [(URL, Date)] = []
            for (index, root) in roots.enumerated() {
                if agents[index] == .antigravity {
                    for url in gravity.first(where:{ $0.root == root })?.files() ?? [] {
                        if let date = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                           now.timeIntervalSince(date) < 86400 { found.append((url.standardizedFileURL,date)) }
                    }
                    continue
                }
                guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in entries where accepts(url,agents[index]) {
                    guard let info = try? url.resourceValues(forKeys: Set(keys)), info.isRegularFile == true,
                          info.isSymbolicLink != true, let date = info.contentModificationDate,
                          now.timeIntervalSince(date) < 86400 else { continue }
                    found.append((url.standardizedFileURL, date))
                }
            }
            candidates.formUnion(found.sorted { $0.1 > $1.1 }.prefix(100).map(\.0))
            files = files.filter { candidates.contains($0.key) }
        }
        files = files.filter { now.timeIntervalSince($0.value.modified) < 86400 }
        for url in candidates {
            guard let index = roots.firstIndex(where: { url.path.hasPrefix($0.path + "/") }),
                  accepts(url,agents[index]) else { continue }
            guard let attrs = try? manager.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = (attrs[.size] as? NSNumber)?.uint64Value,
                  let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
                  let modified = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) < 86400 else { files[url] = nil; continue }
            let agent = agents[index]
            let codex = agent == .codex
            let stem = url.deletingPathExtension().lastPathComponent
            let directory = url.deletingLastPathComponent()
            let child = agent == .claude && stem.hasPrefix("agent-") ? stem : nil
            let parent = child != nil && directory.lastPathComponent == "subagents"
                ? directory.deletingLastPathComponent().lastPathComponent : stem
            let id: String
            switch agent {
            case .codex: id = "codex:" + stem.suffix(36)
            case .claude: id = AgentSession.claudeID(parent, child: child)
            case .workbuddy: id = "workbuddy:" + stem
            case .gemini: id = "gemini:" + stem
            case .antigravity: id = "antigravity:" + directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
            }
            func freshLog() -> Log {
                let session = AgentSession(id: id, provider: agent.title, project: "本机会话",
                    detail: "等待新事件", state: .idle, updatedAt: .distantPast, origin: child != nil ? "子任务" : nil)
                var log = Log(session:session,child:child,inode:inode)
                if agent == .antigravity {
                    log.session.project = "Antigravity"
                    switch roots[index].deletingLastPathComponent().lastPathComponent {
                    case "antigravity-ide": log.session.origin = "Antigravity IDE"
                    case "antigravity-cli": log.session.origin = "Antigravity CLI"
                    default: log.session.origin = "Antigravity"
                    }
                }
                return log
            }
            var log = files[url] ?? freshLog()
            if log.inode == inode && log.seenSize == size && log.modified == modified { continue }
            if log.inode != inode || size < log.seenSize || (size == log.seenSize && log.modified != modified) {
                log = freshLog()
            }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            do {
                if agent == .gemini && url.pathExtension == "json" {
                    guard size <= Transcript.legacyLimit, let data = try handle.read(upToCount:Int(size)) else {
                        files.removeValue(forKey:url);continue
                    }
                    bytesRead += UInt64(data.count)
                    guard let (meta,rows) = Transcript.legacy(data) else { continue }
                    log = freshLog()
                    parseGemini(meta,log:&log)
                    for row in rows { parseGemini(row,log:&log) }
                    log.modified = modified
                    log.seenSize = size
                    files[url] = log
                    continue
                }
                let skipped = size - log.offset > tailSize
                if skipped {
                    if log.offset == 0 {
                        let head = try handle.read(upToCount: 128 * 1024) ?? Data()
                        bytesRead += UInt64(head.count)
                        if let end = head.firstIndex(of: 10) {
                            var header = freshLog()
                            parse(head[..<end], agent: agent, log: &header)
                            log.session.id = header.session.id
                            log.session.origin = header.session.origin
                            log.session.cwd = header.session.cwd
                            log.session.project = header.session.project
                            log.session.title = header.session.title
                        }
                    }
                    log.offset = size - tailSize
                    log.discardFragment = true
                }
                try handle.seek(toOffset: log.offset)
                let data = try handle.read(upToCount: Int(size - log.offset)) ?? Data()
                bytesRead += UInt64(data.count)
                let tailOffset = log.offset
                var start = data.startIndex
                while let end = data[start...].firstIndex(of: 10) {
                    if !log.discardFragment { parse(data[start..<end], agent: agent, log: &log) }
                    start = end + 1
                    log.discardFragment = false
                }
                // Re-read an incomplete last record on the next write, with a bounded memory cost.
                log.offset += UInt64(start)
                if data.count - start > 256 * 1024 {
                    log.offset += UInt64(data.count - start)
                    log.discardFragment = true
                }
                if skipped && codex && log.session.isLive && log.session.startedAt == nil
                    && now.timeIntervalSince(log.session.updatedAt) < 900 {
                    log.session.startedAt = try? recoverStart(handle, before: tailOffset, tail: data,
                                                             end: log.session.updatedAt, turnID: log.session.turnID,
                                                             budget: &recoveryBudget)
                }
                log.seenSize = tailOffset + UInt64(data.count)
                log.modified = modified
                files[url] = log
            } catch { continue }
        }
        if search { readTitles() }
        var regular: [AgentSession] = []
        var work: [AgentSession] = []
        for index in gravity { index.refresh(titles:includeTitles) }
        for (url,log) in files {
            var entry = log.session
            if entry.id.hasPrefix("antigravity:") {
                gravity.first { $0.id(url) != nil }?.enrich(&entry,titles:includeTitles)
            }
            if entry.id.hasPrefix("workbuddy:") { work.append(entry); continue }
            entry.title = titles[entry.id] ?? entry.title
            regular.append(entry)
        }
        if let buddy { regular += buddy.combine(work, now:now) }
        return AgentSession.merge(regular, now:now)
    }

    /// Search for an earlier event in this same turn. A miss only moves the next
    /// probe, never the actual scan boundary. Skip over output only on a verified hit.
    private func earlierEvent(_ file: FileHandle, before end: Int, turn: String, budget: inout Int) throws -> Int {
        var low = 0
        var high = end
        let needle = Data(turn.utf8)
        let length = 64 * 1024
        while high - low > 1024 * 1024, budget >= length {
            let middle = low + (high - low) / 2
            try file.seek(toOffset: UInt64(middle))
            let block = try file.read(upToCount: length) ?? Data()
            bytesRead += UInt64(block.count)
            budget -= length
            let previousHigh = high
            var start = 0
            while let stop = block[start...].firstIndex(of: 10) {
                defer { start = stop + 1 }
                guard start > 0, stop - start < 16384,
                      block.range(of: needle, in: start..<stop) != nil,
                      let row = try? JSONSerialization.jsonObject(with: block[start..<stop]) as? [String:Any],
                      row["type"] as? String == "event_msg",
                      let event = row["payload"] as? [String:Any], event["turn_id"] as? String == turn else { continue }
                high = middle + stop + 1
                break
            }
            if high == previousHigh { low = middle + length }
        }
        return high
    }

    /// Find turn markers in bounded reverse blocks. Never decode the intervening tool output.
    private func recoverStart(_ file: FileHandle, before offset: UInt64, tail: Data, end: Date,
                              turnID: String?, budget: inout Int) throws -> Date? {
        var cursor = Int(offset)
        if let turnID { cursor = try earlierEvent(file, before: cursor, turn: turnID, budget: &budget) }
        let limit = max(0, cursor - 16 * 1024 * 1024)
        var fragment = cursor == Int(offset) ? Data(tail.prefix(16384).prefix(while: { $0 != 10 })) : Data()
        let marker = Data(#"_started""#.utf8)
        let newline = Data([10])
        while cursor > limit, budget > 0 {
            let length = min(512 * 1024, cursor - limit, budget)
            cursor -= length
            budget -= length
            try file.seek(toOffset: UInt64(cursor))
            var block = try file.read(upToCount: length) ?? Data()
            bytesRead += UInt64(block.count)
            block.append(fragment)
            var upper = block.count
            while let match = block.range(of: marker, options: .backwards, in: 0..<upper) {
                upper = match.lowerBound
                let lo = block.range(of: newline, options: .backwards, in: 0..<upper)?.upperBound ?? 0
                if lo == 0 && cursor > 0 { break }
                let hi = block.range(of: newline, in: upper..<block.count)?.lowerBound ?? block.count
                guard hi - lo <= 16384, let row = try? JSONSerialization.jsonObject(with:block[lo..<hi]) as? [String:Any],
                      row["type"] as? String == "event_msg", let event = row["payload"] as? [String:Any],
                      let kind = event["type"] as? String, kind == "task_started" || kind == "turn_started" else { continue }
                if let turnID, let other = event["turn_id"] as? String, other != turnID { return nil }
                if let date = Self.timestamp(event["started_at"]), date <= end { return date }
                if let raw = row["timestamp"] as? String, let date = dates.date(from:raw) ?? plain.date(from:raw),
                   date <= end { return date }
            }
            fragment = Data(block.prefix(16384).prefix(while: { $0 != 10 }))
        }
        return nil
    }

    static func timestamp(_ value: Any?) -> Date? {
        guard let number = value as? Double, number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number)
    }

    private func readTitles() {
        guard let url = nameIndex else { return }
        guard let attrs = try? manager.attributesOfItem(atPath: url.path) else {
            titles.removeAll()
            indexModified = .distantPast
            return
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let modified = attrs[.modificationDate] as? Date, modified != indexModified,
              let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let bytes: UInt64 = 1024 * 1024
        guard let size = try? handle.seekToEnd() else { return }
        do {
            try handle.seek(toOffset: size > bytes ? size - bytes : 0)
            let data = try handle.read(upToCount: Int(bytes)) ?? Data()
            bytesRead += UInt64(data.count)
            titles.removeAll(keepingCapacity: true)
            let ids = Set(files.values.map { $0.session.id })
            for line in data.split(separator: 10) {
                guard let row = try? JSONSerialization.jsonObject(with: line) as? [String:Any],
                      let id = row["id"] as? String, ids.contains("codex:" + id),
                      let title = row["thread_name"] as? String else { continue }
                let short = String(title.prefix(100)).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                if !short.isEmpty { titles["codex:" + id] = short }
            }
            indexModified = modified
        } catch { return }
    }

    private func parseGemini(_ row: [String:Any], log: inout Log) {
        let meta = row["$set"] as? [String:Any] ?? row
        if let id = meta["sessionId"] as? String, !id.isEmpty, id.utf8.count <= 512 {
            log.session.id = "gemini:" + id
        }
        if let cwd = (meta["directories"] as? [String])?.first, cwd.hasPrefix("/") {
            log.session.cwd = cwd
            log.session.project = URL(fileURLWithPath:cwd).lastPathComponent
        }
        if includeTitles, let title = meta["summary"] as? String {
            log.session.title = String(title.prefix(100))
        }
        guard let stamp = row["timestamp"] as? String, let time = dates.date(from:stamp) ?? plain.date(from:stamp),
              time >= log.session.updatedAt else { return }
        switch row["type"] as? String {
        case "user": log.session.mark(.working,"正在处理",at:time,begin:time)
        case "gemini":
            if let tool = (row["toolCalls"] as? [[String:Any]])?.last {
                let status = tool["status"] as? String
                let waiting = ["awaiting_approval","awaiting_confirmation","waiting"].contains(status ?? "")
                log.session.mark(waiting ? .waiting : .working,waiting ? "等待你的操作" : Self.toolLabel(tool["name"] as? String ?? ""),at:time)
            } else { log.session.mark(.completed,"本轮结束",at:time) }
        case "error": log.session.mark(.failed,"请求出错",at:time)
        default: break
        }
    }

    private func parse(_ data: Data, agent: LocalAgent, log: inout Log) {
        let codex = agent == .codex
        guard !data.isEmpty, data.count <= 256 * 1024 else { return }
        guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if agent == .gemini { parseGemini(row,log:&log); return }
        if agent == .antigravity {
            guard let raw = row["created_at"] as? String, let time = dates.date(from:raw) ?? plain.date(from:raw),
                  time >= log.session.updatedAt else { return }
            Antigravity.parse(row,time:time,session:&log.session,titles:includeTitles)
            return
        }
        guard let kind = row["type"] as? String else { return }
        if codex && !["event_msg", "session_meta", "response_item"].contains(kind) { return }
        let payload = codex ? (row["payload"] as? [String: Any] ?? [:]) : row
        if let cwd = payload["cwd"] as? String, cwd.hasPrefix("/") {
            log.session.cwd = cwd
            log.session.project = URL(fileURLWithPath: cwd).lastPathComponent
        }
        if agent == .workbuddy {
            guard let time = Self.timestamp(row["timestamp"]), time >= log.session.updatedAt else { return }
            WorkBuddy.parse(row, kind: kind, time: time, session: &log.session, titles:includeTitles)
            return
        }
        if codex, kind == "session_meta", let id = payload["id"] as? String {
            log.session.id = "codex:" + id
            log.session.origin = payload["source"] is [String: Any] ? "子任务" : payload["originator"] as? String
            return
        }
        guard let raw = row["timestamp"] as? String, let time = dates.date(from: raw) ?? plain.date(from: raw),
              time >= log.session.updatedAt else { return }
        func mark(_ state: AgentState, _ detail: String, begin: Date? = nil) {
            log.session.mark(state, detail, at: time, begin: begin)
        }
        if codex {
            let event = payload["type"] as? String
            if kind == "event_msg", let turn = payload["turn_id"] as? String,
               !turn.isEmpty, turn.utf8.count <= 128 {
                if let previous = log.session.turnID, previous != turn {
                    log.session.startedAt = nil
                    log.session.observedAt = time
                }
                log.session.turnID = turn
            }
            switch event {
            case "task_started", "turn_started":
                if payload["turn_id"] == nil { log.session.turnID = nil }
                mark(.working, "正在处理", begin: Self.timestamp(payload["started_at"]) ?? time)
            case "user_message":
                mark(.working, "正在处理", begin: log.session.isLive ? nil : time)
            case "task_complete", "turn_complete":
                let ms = payload["duration_ms"] as? Double
                let start = ms.flatMap { (0...315360000000).contains($0) ? time - $0 / 1000 : nil }
                mark(.completed, "本轮结束", begin: start ?? Self.timestamp(payload["started_at"]))
            case "turn_aborted", "task_aborted": mark(.idle, "已中断", begin: Self.timestamp(payload["started_at"]))
            case "error", "turn_failed": mark(.failed, "本轮出错")
            case "exec_approval_request", "apply_patch_approval_request": mark(.waiting, "等待你的操作")
            case "request_user_input": mark(.waiting, "需要你回答")
            case "function_call", "custom_tool_call":
                let name = payload["name"] as? String ?? ""
                if name.contains("request_user_input") { mark(.waiting, "需要你回答") }
                else { mark(.working, Self.toolLabel(name)) }
            case "function_call_output", "custom_tool_call_output": mark(.working, "处理工具结果")
            case "item_completed":
                switch (payload["item"] as? [String: Any])?["type"] as? String {
                case "UserMessage": mark(.working, "正在处理", begin:log.session.isLive ? nil : time)
                case "Reasoning": mark(.working, "正在思考")
                case "CommandExecution": mark(.working, "处理命令结果")
                case "McpToolCall": mark(.working, "处理工具结果")
                case "AgentMessage": mark(.working, "整理回复")
                default: break
                }
            case "context_compacted": log.session.contextRemaining = nil
            case "token_count":
                // Only the last request represents the current context, never the cumulative total.
                if let info = payload["info"] as? [String: Any] {
                    if let window = info["model_context_window"] as? Int, window > 0,
                       let usage = info["last_token_usage"] as? [String: Any],
                       let used = usage["total_tokens"] as? Int, used >= 0 {
                        log.session.contextRemaining = max(0, window - used)
                    } else { log.session.contextRemaining = nil }
                }
                if let limits = payload["rate_limits"] as? [String: Any],
                   (limits["limit_id"] as? String ?? "codex") == "codex" {
                    let windows: [Quota] = ["primary", "secondary"].compactMap { key in
                        guard let info = limits[key] as? [String: Any], let used = info["used_percent"] as? Double else { return nil }
                        let reset = (info["resets_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
                        return Quota(label: Quota.window(info["window_minutes"] as? Int ?? 0),
                                     usedPercent: used, resetsAt: reset, sampledAt: time)
                    }
                    if !windows.isEmpty { log.session.quota = windows }
                }
                if log.session.updatedAt == .distantPast { mark(.idle, "仅有用量快照") }
                else if log.session.state == .working { log.session.updatedAt = time }
            default: break
            }
        } else {
            if let id = row["sessionId"] as? String { log.session.id = AgentSession.claudeID(id, child: log.child) }
            if row["isSidechain"] as? Bool == true { log.session.origin = "子任务" }
            switch kind {
            case "user":
                if row["isMeta"] as? Bool != true {
                    let message = row["message"] as? [String:Any]
                    let isResult = (message?["content"] as? [[String:Any]])?.contains { $0["type"] as? String == "tool_result" }
                    mark(.working, "正在处理", begin: isResult == true ? nil : time)
                }
            case "assistant":
                let message = row["message"] as? [String: Any] ?? [:]
                let tool = (message["content"] as? [[String: Any]])?.last { $0["type"] as? String == "tool_use" }?["name"] as? String
                if row["isApiErrorMessage"] as? Bool == true { mark(.failed, "请求出错") }
                else if tool == "AskUserQuestion" { mark(.waiting, "需要你回答") }
                else if message["stop_reason"] as? String == "end_turn" { mark(.completed, "本轮结束") }
                else { mark(.working, tool.map(Self.toolLabel) ?? "正在生成") }
            case "system" where row["subtype"] as? String == "turn_duration":
                if log.session.state == .working { mark(.completed, "本轮结束") }
            default: break
            }
        }
    }

    public static func toolLabel(_ name: String) -> String {
        switch name.lowercased() {
        case "bash", "exec_command", "run_shell_command", "shell": return "运行命令"
        case "read", "read_file", "glob", "grep", "list_directory": return "查看文件"
        case "apply_patch", "edit", "write", "write_file", "multiedit": return "编辑文件"
        case "web_search", "webfetch", "websearch": return "检索资料"
        case "spawn_agent", "agent", "task": return "分派子任务"
        default: return "调用工具"
        }
    }
}
