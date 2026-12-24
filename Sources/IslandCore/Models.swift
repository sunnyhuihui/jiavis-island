import Foundation

public enum AgentState: String, Codable, CaseIterable {
    case working, waiting, completed, failed, idle
    public var label: String {
        switch self {
        case .working: return "进行中"
        case .waiting: return "待确认"
        case .completed: return "已完成"
        case .failed: return "出错"
        case .idle: return "空闲"
        }
    }

    private var rank: Int {
        switch self {
        case .waiting: return 0
        case .working: return 1
        default: return 2
        }
    }

    public static func ordered(_ a: AgentSession, _ b: AgentSession) -> Bool {
        if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
        if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
        return a.id < b.id
    }
}

public struct Quota: Codable, Equatable {
    public var label: String
    public var usedPercent: Double
    public var remainingPercent: Double { min(100, max(0, 100 - usedPercent)) }
    public var remainingLabel: String {
        if remainingPercent > 0 && remainingPercent < 1 { return "<1%" }
        if remainingPercent > 99 && remainingPercent < 100 { return ">99%" }
        return String(format: "%.0f%%", remainingPercent)
    }
    public var resetsAt: Date?
    public var sampledAt: Date

    public init(label: String, usedPercent: Double, resetsAt: Date? = nil, sampledAt: Date = Date()) {
        self.label = label
        self.usedPercent = min(100, max(0, usedPercent))
        self.resetsAt = resetsAt
        self.sampledAt = sampledAt
    }

    public static func window(_ minutes: Int) -> String {
        guard minutes > 0 else { return "限额" }
        if minutes % 1440 == 0 { return "\(minutes / 1440) 天" }
        if minutes % 60 == 0 { return "\(minutes / 60) 小时" }
        return "\(minutes) 分钟"
    }
}

public struct AgentSession: Codable, Identifiable, Equatable {
    public var id: String
    public var provider: String
    public var project: String
    public var detail: String
    public var state: AgentState
    public var updatedAt: Date
    public var cwd: String?
    public var quota: [Quota]
    /// Estimated space in this conversation only, independent of plan limits.
    public var contextRemaining: Int?
    public var origin: String?
    public var title: String?
    public var startedAt: Date?
    public var observedAt: Date?
    /// The app server rejects input for a turn that has already stopped or changed.
    public var turnID: String?

    public var isLive: Bool { state == .waiting || state == .working }

    /// The event timestamp is a heartbeat. Only a new prompt can restart a turn.
    mutating func mark(_ next: AgentState, _ label: String, at time: Date, begin: Date? = nil) {
        if let begin, begin <= time {
            startedAt = begin
            observedAt = nil
        } else if !isLive && (next == .working || next == .waiting) {
            startedAt = nil
            observedAt = time
        }
        if next != .waiting || state != .waiting { updatedAt = time }
        state = next
        detail = label
    }

    public func clockText(at date: Date) -> String {
        func clock(_ delta: TimeInterval) -> String {
            let s = Int(min(max(delta, 0), 315_360_000))
            return s >= 3600 ? String(format:"%d:%02d:%02d", s/3600, s/60%60, s%60)
                : String(format:"%02d:%02d", s/60, s%60)
        }
        if state == .waiting { return "等待 " + clock(date.timeIntervalSince(updatedAt)) }
        if state == .working {
            if let startedAt { return "已用 " + clock(date.timeIntervalSince(startedAt)) }
            return "至少 " + clock(date.timeIntervalSince(observedAt ?? updatedAt))
        }
        if state != .idle, let startedAt, startedAt <= updatedAt {
            return "用时 " + clock(updatedAt.timeIntervalSince(startedAt))
        }
        let seconds = date.timeIntervalSince(updatedAt)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds/60)) 分钟前" }
        return "\(Int(seconds/3600)) 小时前"
    }

    public var sessionID: String {
        let raw = id.split(separator: ":", maxSplits: 1).last ?? ""
        if provider == "Claude Code" && origin == "子任务" {
            return String(raw.split(separator: ":", maxSplits: 1).first ?? raw)
        }
        return String(raw)
    }

    /// Claude uses the parent session ID in every subagent transcript.
    /// Hook IDs may include the "agent-" prefix used by the log filename.
    static func claudeID(_ session: String, child: String?) -> String {
        guard let child, !child.isEmpty else { return "claude:" + session }
        let suffix = child.hasPrefix("agent-") ? String(child.dropFirst(6)) : child
        return "claude:" + session + ":" + suffix
    }

    public init(id: String, provider: String, project: String, detail: String, state: AgentState,
                updatedAt: Date, cwd: String? = nil, quota: [Quota] = [], origin: String? = nil) {
        self.id = id
        self.provider = provider
        self.project = project
        self.detail = detail
        self.state = state
        self.updatedAt = updatedAt
        self.cwd = cwd
        self.quota = quota
        self.origin = origin
    }

    public static func merge(_ values: [AgentSession], now: Date) -> [AgentSession] {
        var byID: [String: AgentSession] = [:]
        for var value in values {
            let age = now.timeIntervalSince(value.updatedAt)
            guard age >= -60 && age < 86400 else { continue }
            if age > 15 * 60 && (value.state == .waiting || value.state == .working) {
                value.state = .idle
                value.detail = "长时间未更新"
            }
            value.quota.removeAll { ($0.resetsAt ?? .distantFuture) <= now }
            if let old = byID[value.id] {
                let newest = (old.quota + value.quota).map(\.sampledAt).max()
                let best = (old.quota.first?.sampledAt == newest) ? old.quota : value.quota
                let title = value.title ?? old.title
                let context = value.contextRemaining ?? old.contextRemaining
                let older = old.updatedAt > value.updatedAt ? value : old
                if old.updatedAt > value.updatedAt { value = old }
                // Hooks may finish a turn after the log was written. Only use
                // the matching native record to decide where to resume it.
                if value.origin == "Hook", value.provider == older.provider,
                   !["Hook","脚本"].contains(older.origin ?? "") {
                    value.origin = older.origin
                    value.cwd = older.cwd
                    value.project = older.project
                }
                if older.isLive && value.startedAt == nil {
                    if value.isLive && value.turnID == nil { value.turnID = older.turnID }
                    value.startedAt = older.startedAt
                    value.observedAt = older.observedAt ?? value.observedAt
                }
                value.title = title
                value.contextRemaining = context
                value.quota = best
            }
            byID[value.id] = value
        }
        return byID.values.sorted(by: AgentState.ordered)
    }
}

/// Compare events by time, not only by previous state. Short turns can start and finish in one batch.
public struct Notices {
    private var last: [String: Date] = [:]
    private var started: Date?
    public init() {}

    public mutating func update(_ sessions: [AgentSession], now: Date) -> [AgentSession] {
        defer { if started == nil { started = now } }
        last = last.filter { now.timeIntervalSince($0.value) < 86400 }
        return sessions.filter { item in
            if item.state == .working {
                for end in [AgentState.completed, .waiting, .failed] { last[item.id + "/" + end.rawValue] = nil }
            }
            guard [.completed, .waiting, .failed].contains(item.state) else { return false }
            let key = item.id + "/" + item.state.rawValue
            let previous = last[key]
            last[key] = max(item.updatedAt, previous ?? .distantPast)
            guard let start = started, item.updatedAt > start, now.timeIntervalSince(item.updatedAt) < 60
            else { return false }
            return item.updatedAt.timeIntervalSince(previous ?? .distantPast) >= 4
        }
    }
}

public enum LocalData {
    public static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("jiavis-island", isDirectory: true)
    }

    public static func ensure(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public static func save<T: Encodable>(_ value: T, at url: URL) throws {
        try ensure(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    public static func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
