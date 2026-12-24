import Foundation
import SQLite3

/// Both the App and IDE publish a per-conversation JSONL transcript. The global
/// index is only used for the work directory, title and last known run state.
final class Antigravity {
    let root: URL
    private let database: URL
    private var stamp: [Date?] = []
    private var metadata: [String:Info] = [:]
    private struct Info {
        var project: String?
        var title: String?
        var status: String
        var time: Date?
    }

    init(root: URL) {
        self.root = root
        database = root.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
    }
    var paths: [URL] { [database] + ["-wal","-journal"].map { URL(fileURLWithPath:database.path + $0) } }
    private static let leaf = ".system_generated/logs/transcript.jsonl"

    func id(_ file: URL) -> String? {
        let folder = file.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let key = folder.lastPathComponent
        guard UUID(uuidString:key) != nil, folder.deletingLastPathComponent().path == root.path,
              file.path == folder.appendingPathComponent(Self.leaf).path else { return nil }
        return key
    }

    func files() -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return folders.compactMap { folder in
            guard UUID(uuidString:folder.lastPathComponent) != nil else { return nil }
            return folder.appendingPathComponent(Self.leaf).standardizedFileURL
        }
    }

    static func request(_ raw: String) -> String {
        guard let start = raw.range(of:"<USER_REQUEST>") else {
            return raw.components(separatedBy:"<additional_metadata>").first ?? ""
        }
        return String(raw[start.upperBound...].components(separatedBy:"</USER_REQUEST>").first ?? "")
    }

    static func parse(_ row: [String:Any], time: Date, session: inout AgentSession, titles: Bool) {
        switch row["type"] as? String {
        case "USER_INPUT":
            if titles, session.title == nil, let raw = row["content"] as? String {
                let value = SessionStep(.user,request(raw)).text
                if !value.isEmpty { session.title = String(value.prefix(100)).split(whereSeparator:\.isWhitespace).joined(separator:" ") }
            }
            session.mark(.working,"正在处理",at:time,begin:time)
        case "PLANNER_RESPONSE","AGENT_RESPONSE":
            let hasTools = (row["tool_calls"] as? [Any])?.isEmpty == false
            let done = !hasTools && row["status"] as? String == "DONE" && (row["content"] as? String)?.isEmpty == false
            session.mark(done ? .completed : .working,done ? "本轮结束" : "正在处理",at:time)
        case "ERROR": session.mark(.failed,"本轮出错",at:time)
        case "CANCELLED": session.mark(.idle,"已中断",at:time)
        default: break
        }
    }

    func enrich(_ session: inout AgentSession, titles: Bool) {
        guard let info = metadata[session.id] else { return }
        if let cwd = info.project {
            session.cwd = cwd
            session.project = URL(fileURLWithPath:cwd).lastPathComponent
        }
        if titles { session.title = info.title ?? session.title }
        guard let time = info.time, time >= session.updatedAt else { return }
        if info.status.hasSuffix("_IDLE") && session.isLive { session.mark(.completed,"本轮结束",at:time) }
        if info.status.hasSuffix("_RUNNING") && !session.isLive { session.mark(.working,"正在处理",at:time) }
    }

    func refresh(titles: Bool) {
        func revisions() -> [Date?] {
            paths.map { (try? $0.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate }
        }
        let dates = revisions()
        guard dates != stamp else { return }
        guard dates[0] != nil, database.resolvingSymlinksInPath().path == database.standardizedFileURL.path else {
            metadata.removeAll(); stamp = []; return
        }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        // After agy closes, Apple's SQLite can refuse a read-only WAL database
        // with no sidecars. Read that checkpoint without creating sidecars,
        // and discard the result if a writer appears during the query.
        let checkpoint = dates.dropFirst().allSatisfy { $0 == nil }
        let location = checkpoint ? database.absoluteString + "?immutable=1" : database.path
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (checkpoint ? SQLITE_OPEN_URI : 0)
        guard sqlite3_open_v2(location,&db,flags,nil) == SQLITE_OK,
              let db else { return }
        sqlite3_busy_timeout(db,20)
        let title = titles ? "substr(title,1,100)" : "NULL"
        let query = """
        SELECT conversation_id, workspace_uris, \(title), status, last_modified_time
        FROM conversation_summaries ORDER BY last_modified_time DESC LIMIT 150
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,query,-1,&stmt,nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        var next = [String:Info]()
        func text(_ i: Int32) -> String? {
            guard sqlite3_column_bytes(stmt,i) < 8192, let value = sqlite3_column_text(stmt,i) else { return nil }
            return String(cString:value)
        }
        var code = sqlite3_step(stmt)
        while code == SQLITE_ROW {
            defer { code = sqlite3_step(stmt) }
            guard let id = text(0), UUID(uuidString:id) != nil else { continue }
            let urls = try? JSONDecoder().decode([String].self,from:Data((text(1) ?? "").utf8))
            let path = urls?.first.flatMap { $0.hasPrefix("file:///") ? URL(string:$0)?.path : nil }
            let title = text(2).flatMap { $0.isEmpty ? nil : SessionStep(.user,$0).text }
            let date = text(4).flatMap { formatter.date(from:$0.replacingOccurrences(of:" ",with:"T")) }
            next["antigravity:"+id] = Info(project:path,title:title,status:text(3) ?? "",time:date)
        }
        if code == SQLITE_DONE, dates == revisions() { stamp = dates; metadata = next }
    }
}
