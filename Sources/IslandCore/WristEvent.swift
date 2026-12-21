import Foundation

/// The only application data a Watch may receive. Never transport a session, log or tool JSON.
public struct WristEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case approval, attention, completed, failed, test
        public var title: String {
            switch self {
            case .approval: return "等你确认"
            case .attention: return "请回 Mac 处理"
            case .completed: return "任务完成"
            case .failed: return "任务出错"
            case .test: return "提醒测试"
            }
        }
    }
    public enum Result: String, Codable, Sendable {
        case allowed, denied, closed
        public var title: String {
            switch self {
            case .allowed: return "已允许一次"
            case .denied: return "已拒绝"
            case .closed: return "请求已结束"
            }
        }
    }
    public let id: UUID
    public let kind: Kind
    public let agent: String
    public let project: String
    public let summary: String
    public let created: Date
    public let deadline: Date
    public var result: Result?

    public init(id: UUID = UUID(), kind: Kind, agent: String, project: String = "", summary: String = "",
                created: Date = Date(), deadline: Date? = nil) {
        self.id = id
        self.kind = kind
        self.agent = agent
        self.project = project
        self.summary = summary
        self.created = created
        self.deadline = deadline ?? created.addingTimeInterval(3600)
    }

    public var expires: Date { result == nil ? deadline : created.addingTimeInterval(900) }
    public func canRespond(at now: Date) -> Bool {
        kind == .approval && result == nil && deadline > created && created <= now + 5 && now < deadline
    }

    public static func visible(_ events: [Self], at now: Date) -> [Self] {
        events.filter { $0.deadline > $0.created && $0.expires > now && $0.created <= now + 5 }.sorted {
            let left = $0.canRespond(at: now), right = $1.canRespond(at: now)
            if left != right { return left }
            if left && $0.deadline != $1.deadline { return $0.deadline < $1.deadline }
            return $0.created > $1.created
        }
    }
}

public struct WristChoice: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case once, deny }
    public let id: UUID
    public let action: Action
    public init(_ id: UUID, _ action: Action) { self.id = id; self.action = action }
}
