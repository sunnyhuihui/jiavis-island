import Foundation
import SQLite3

/// WorkBuddy 5.x keeps the final state in the local database. Some builds omit
/// terminal records from the transcript. Only query the session metadata.
final class WorkBuddy {
    private let database: URL
    private let titles: Bool
    private var stamp: [Date?] = []
    private var snapshot: [String:AgentSession] = [:]
    private var removed: Set<String> = []
    private var synced: [String:Date] = [:]
    private(set) var queries = 0
    var paths: [URL] { [database, URL(fileURLWithPath: database.path + "-wal")] }

    init(logs: URL, titles: Bool) {
        database = logs.deletingLastPathComponent().appendingPathComponent("workbuddy.db")
        self.titles = titles
    }

    func combine(_ logs: [AgentSession], now: Date) -> [AgentSession] {
        let dates = paths.map { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
        if dates[0] == nil {
            stamp = []
            snapshot = [:]
            removed = []
        } else if dates != stamp, load(now:now) {
            stamp = dates
        }
        var entries = snapshot
        for var live in logs where !removed.contains(live.id) {
            if let info = entries[live.id] {
                live.title = info.title ?? live.title
                live.cwd = info.cwd ?? live.cwd
                if info.cwd != nil { live.project = info.project }
                // Preserve true end-of-turn events and questions. A newer round
                // in the log can arrive before the database catches up.
                if info.updatedAt >= live.updatedAt && info.state != .working {
                    live.mark(info.state, info.detail, at:info.updatedAt)
                } else if info.state == .completed && live.state == .working && live.detail == "整理回复",
                          (synced[live.id] ?? .distantPast) >= live.updatedAt {
                    // Cloud reconciliation can lag behind the final assistant message.
                    // Use the message time, never a title edit or a sync as the end time.
                    live.mark(.completed, info.detail, at:live.updatedAt)
                }
            }
            entries[live.id] = live
        }
        return Array(entries.values)
    }

    private func load(now: Date) -> Bool {
        guard let meta = try? database.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink != true else { return false }
        var db: OpaquePointer?
        let result = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { if db != nil { sqlite3_close(db) } }
        guard result == SQLITE_OK, let db, sqlite3_db_readonly(db, "main") == 1 else { return false }
        sqlite3_busy_timeout(db, 25)
        let title = titles ? "substr(coalesce(nullif(custom_title,''),title),1,100)" : "NULL"
        let sql = """
          SELECT id, cwd, \(title), status, coalesce(last_activity_at,updated_at), deleted_at, updated_at
          FROM sessions WHERE coalesce(last_activity_at,updated_at) >= ? OR deleted_at >= ?
          ORDER BY coalesce(last_activity_at,updated_at) DESC LIMIT 150
          """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        let since = Int64((now.timeIntervalSince1970 - 86400) * 1000)
        sqlite3_bind_int64(statement, 1, since)
        sqlite3_bind_int64(statement, 2, since)
        func text(_ column: Int32) -> String? {
            guard sqlite3_column_bytes(statement, column) < 8192,
                  let bytes = sqlite3_column_text(statement, column) else { return nil }
            return String(cString:bytes)
        }
        var values: [String:AgentSession] = [:]
        var deleted = Set<String>()
        var updates = [String:Date]()
        queries += 1
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            defer { code = sqlite3_step(statement) }
            guard let raw = text(0), !raw.isEmpty, raw.utf8.count <= 512 else { continue }
            let id = "workbuddy:" + raw
            if sqlite3_column_type(statement,5) != SQLITE_NULL { deleted.insert(id); continue }
            let date = Date(timeIntervalSince1970:sqlite3_column_double(statement,4) / 1000)
            let cwd = text(1).flatMap { $0.hasPrefix("/") ? $0 : nil }
            let project = cwd.map { URL(fileURLWithPath:$0).lastPathComponent } ?? "WorkBuddy"
            let state: AgentState
            let detail: String
            switch text(3) {
            case "active", "running": state = .working; detail = "正在处理"
            case "completed": state = .completed; detail = "本轮结束"
            case "error", "failed": state = .failed; detail = "本轮出错"
            case "waiting", "pending_approval": state = .waiting; detail = "等待你的操作"
            case "terminated", "cancelled": state = .idle; detail = "已中断"
            default: state = .idle; detail = "暂无状态"
            }
            var entry = AgentSession(id:id, provider:"WorkBuddy", project:project, detail:detail,
                                     state:state, updatedAt:date, cwd:cwd)
            entry.title = text(2).map { $0.split(whereSeparator: \.isWhitespace).joined(separator:" ") }
            values[id] = entry
            updates[id] = Date(timeIntervalSince1970:sqlite3_column_double(statement,6) / 1000)
        }
        guard code == SQLITE_DONE else { return false }
        snapshot = values
        synced = updates
        removed = deleted
        return true
    }

    static func parse(_ row: [String:Any], kind: String, time: Date, session: inout AgentSession, titles: Bool) {
        switch kind {
        case "ai-title":
            if titles, let name = row["aiTitle"] as? String {
                session.title = String(name.prefix(100)).split(whereSeparator: \.isWhitespace).joined(separator:" ")
            }
        case "message":
            if row["role"] as? String == "user" {
                session.mark(.working, "正在处理", at:time, begin:time)
            } else if row["role"] as? String == "assistant" {
                // WorkBuddy's bundled headless runner can finish without an
                // acp-terminal-state or an entry in the desktop database.
                let message = row["message"] as? [String:Any]
                let final = row["status"] as? String == "completed" && message?["usage"] is [String:Any]
                    && (row["tool_calls"] as? [Any] ?? []).isEmpty
                session.mark(final ? .completed : .working,final ? "本轮结束" : "整理回复",at:time)
            }
        case "reasoning": session.mark(.working, "正在思考", at:time)
        case "function_call":
            let name = row["name"] as? String ?? ""
            if ["askuserquestion","ask_user","askfollowupquestion"].contains(name.lowercased()) {
                session.mark(.waiting, "需要你回答", at:time)
            } else { session.mark(.working, ActivityReader.toolLabel(name), at:time) }
        case "function_call_result": session.mark(.working, "处理工具结果", at:time)
        case "acp-terminal-state":
            switch row["stopReason"] as? String {
            case "end_turn", "completed": session.mark(.completed, "本轮结束", at:time)
            case "cancelled", "aborted": session.mark(.idle, "已中断", at:time)
            case "error", "failed": session.mark(.failed, "本轮出错", at:time)
            default: session.mark(.idle, "已停止", at:time)
            }
        default: break
        }
    }
}
