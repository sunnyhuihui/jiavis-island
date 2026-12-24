import CryptoKit
import Foundation
import Security

/// Never serialize AgentSession, LinkTarget or a Hook request into the transport.
public struct MobileTask: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var agent, title, project, state: String
    public var since: Date
    /// Reading follows a session. Write commands always address the current turn's id.
    public var conversation: UUID?
    public var canContinue: Bool?
    public var canStop: Bool?
    public var status: String?
    public var controllable: Bool
    public init(_ id: UUID, agent: String, title: String, project: String, state: String, since: Date, controllable: Bool) {
        self.id = id
        self.agent = agent
        self.title = title
        self.project = project
        self.state = state
        self.since = since
        self.controllable = controllable
    }
}

public struct MobileShortcut: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let key, title, kind: String
    public init(id: UUID, key: String, title: String, kind: String) {
        self.id = id
        self.key = key
        self.title = title
        self.kind = kind
    }
}

public enum TaskAgent: String, CaseIterable, Codable, Sendable, Identifiable {
    case codex = "Codex", workbuddy = "WorkBuddy", antigravity = "Antigravity"
    public var id: String { rawValue }
    public var key: String { rawValue.lowercased() }
}

public struct MobileWorkspace: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public init(_ id: UUID, _ name: String) { self.id = id; self.name = name }
}

public struct MobileAsset: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case image, document, text, web, unavailable }
    public let id: UUID
    public let name: String
    public let kind: Kind
    public let web: URL?
    public init(_ id: UUID, _ name: String, _ kind: Kind, web: URL? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.web = web
    }
}

public struct MobilePreview: Codable, Equatable, Sendable {
    public let id: UUID
    public let page: Int
    public let count: Int
    public let image: Data?
    public let text: String?
    public init(_ id: UUID, page: Int, count: Int, image: Data? = nil, text: String? = nil) {
        self.id = id
        self.page = page
        self.count = count
        self.image = image
        self.text = text
    }
}

public struct MobileDetail: Codable, Equatable, Sendable {
    public let conversation: UUID
    public var page: Int?
    public var lines: [MobileLine]
    public var hasEarlier: Bool
    public var live: Bool
    public var files: Bool
    public init(_ conversation: UUID, lines: [MobileLine], hasEarlier: Bool, live: Bool, files: Bool) {
        self.conversation = conversation
        self.lines = lines
        self.hasEarlier = hasEarlier
        self.live = live
        self.files = files
    }
}

public struct MobileFrame: Codable, Equatable, Sendable {
    public var sampled = Date()
    public var tasks = [MobileTask]()
    public var events = [WristEvent]()
    public var quota = [String]()
    public var shortcuts = [MobileShortcut]()
    // Optional fields keep the companion and pre-stream clients compatible.
    public var agents: [TaskAgent]?
    public var workspaces: [MobileWorkspace]?
    public var detail: MobileDetail?
    public var preview: MobilePreview?
    public var canPreview: Bool?
    public var canRead = false
    public var canLaunch = false
    public var canAnswer = false
    public init() {}

    public func fresh(_ now: Date = Date()) -> Bool {
        (-5...50).contains(now.timeIntervalSince(sampled))
    }
}

public struct MobileAction: Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ping, approve, deny, interrupt, steer, launch, transcript
        case observe, leave, preview, start, resume
    }
    public let id: UUID
    public let kind: Kind
    public let target: UUID?
    public let agent: TaskAgent?
    public let page: Int?
    public let text: String
    public let created: Date

    public init(_ kind: Kind, target: UUID? = nil, text: String = "", agent: TaskAgent? = nil, page: Int? = nil, now: Date = Date()) {
        self.id = UUID()
        self.kind = kind
        self.target = target
        self.agent = agent
        self.page = page
        self.text = text
        self.created = now
    }

    public func valid(_ now: Date = Date()) -> Bool {
        guard (-5..<60).contains(now.timeIntervalSince(created)), (target == nil) == (kind == .ping) else { return false }
        guard (agent != nil) == (kind == .start) else { return false }
        if let page {
            guard (kind == .preview && (0..<1000).contains(page)) ||
                  (kind == .observe && (0..<12).contains(page)) else { return false }
        }
        if kind == .steer || kind == .start || kind == .resume {
            return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                text.utf8.count <= (kind == .steer ? 2048 : 6000) && !text.contains("\u{0}")
                && ((try? JSONEncoder().encode(self).count) ?? 9000) <= 8900
        }
        return text.isEmpty
    }
}

public struct MobileLine: Codable, Equatable, Sendable {
    public var assets: [MobileAsset]?
    public var date: Date?
    public let fromUser: Bool
    public let text: String
    public init(_ text: String, fromUser: Bool) {
        self.text = text
        self.fromUser = fromUser
    }
}

public struct MobileReceipt: Codable, Identifiable, Sendable {
    public let id: UUID
    public let ok: Bool
    public let message: String
    public var lines: [MobileLine]
    public var conversation: UUID?
    public let created: Date
    public init(_ id: UUID, _ ok: Bool, _ message: String, lines: [MobileLine] = []) {
        self.id = id
        self.ok = ok
        self.message = message
        self.lines = lines
        self.created = Date()
    }
}

public struct RelayProfile: Codable, Sendable {
    public let endpoint: URL
    public let credential: String
    public let anchor: Data?
    public init(endpoint: URL, credential: String, anchor: Data?) {
        self.endpoint = endpoint
        self.credential = credential
        self.anchor = anchor
    }
    public var valid: Bool {
        guard let parts = URLComponents(url:endpoint,resolvingAgainstBaseURL:false),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath == "/apps/jarvis-island",
              credential.utf8.count == 43,
              credential.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return false }
        if let anchor {
            return anchor.count <= 1024 && SecCertificateCreateWithData(nil,anchor as CFData) != nil
        }
        return true
    }
    public func replacing(_ value: String) -> Self { Self(endpoint:endpoint,credential:value,anchor:anchor) }
}

public struct PhoneInvite: Codable, Sendable {
    public let relay: RelayProfile
    public let key: Data
    public let expires: Date

    public init(_ relay: RelayProfile, key: Data, expires: Date) {
        self.relay = relay
        self.key = key
        self.expires = expires
    }

    public func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        return "JI1." + data.base64EncodedString()
    }
    public static func parse(_ string: String, now: Date = Date()) throws -> Self {
        guard string.count < 3000, string.hasPrefix("JI1."),
              let data = Data(base64Encoded:String(string.dropFirst(4))),
              let invite = try? JSONDecoder().decode(Self.self,from:data),
              invite.relay.valid, invite.key.count == 32,
              invite.expires > now, invite.expires <= now + 150 else { throw RelayFailure.invalid }
        return invite
    }
}

public enum RelayFailure: LocalizedError {
    case invalid, disconnected, unavailable, throttled, expired, push, tooLarge
    public var errorDescription: String? {
        switch self {
        case .invalid: return "连接资料无效或过期，请重新配对"
        case .disconnected: return "配对已失效，请在 Mac 上重新连接"
        case .unavailable: return "暂时无法连接，已保留本地设置"
        case .throttled: return "操作太频繁，请稍后再试"
        case .expired: return "Mac 离线或任务已过期，请刷新"
        case .push: return "中继未启用 Apple 推送，仍可打开应用刷新"
        case .tooLarge: return "内容过长，未发送"
        }
    }
}

public struct RelayEnvelope: Codable, Sendable {
    public let id: String
    public let box: String
    public init(_ id: UUID, box: String) { self.id = id.uuidString.lowercased(); self.box = box }
}

public struct RelayPacket: Encodable, Sendable {
    public var frame: String?
    public var updates: [RelayEnvelope]?
    public var alert: Bool?
    public var device: String?
    public init() {}
}

public struct RelayResponse: Decodable, Sendable {
    public let paired, push: Bool
    public let frame, credential: String?
    public let updates: [RelayEnvelope]
}

/// A fresh key lives only on paired devices. Associated data binds role, schema
/// and request ID so a receipt cannot be replayed as a new action.
public struct RelayBox: Sendable {
    private let key: SymmetricKey
    public static func makeKey() -> Data { SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) } }
    public init(_ data: Data) throws {
        guard data.count == 32 else { throw RelayFailure.invalid }
        key = SymmetricKey(data:data)
    }
    private func seal<T: Encodable>(_ value: T, context: String, limit: Int) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw RelayFailure.tooLarge }
        let sealed = try AES.GCM.seal(data,using:key,authenticating:Data(("jiavis.1/" + context).utf8))
        guard let combined = sealed.combined else { throw RelayFailure.invalid }
        return combined.base64EncodedString()
    }
    private func open<T: Decodable>(_ text: String, context: String) throws -> T {
        guard text.utf8.count <= 131072, let data = Data(base64Encoded:text) else { throw RelayFailure.invalid }
        let sealed = try AES.GCM.SealedBox(combined:data)
        let raw = try AES.GCM.open(sealed,using:key,authenticating:Data(("jiavis.1/" + context).utf8))
        return try JSONDecoder().decode(T.self,from:raw)
    }
    public func frame(_ frame: MobileFrame) throws -> String { try seal(frame,context:"snapshot",limit:94000) }
    public func frame(_ text: String) throws -> MobileFrame { try open(text,context:"snapshot") }
    public func action(_ input: MobileAction) throws -> RelayEnvelope {
        guard input.valid() else { throw RelayFailure.invalid }
        return RelayEnvelope(input.id,box:try seal(input,context:"action/"+input.id.uuidString.lowercased(),limit:8900))
    }
    public func action(_ message: RelayEnvelope) throws -> MobileAction {
        let item: MobileAction = try open(message.box,context:"action/"+message.id)
        guard item.id.uuidString.lowercased() == message.id, item.valid() else { throw RelayFailure.expired }
        return item
    }
    public func receipt(_ result: MobileReceipt) throws -> RelayEnvelope {
        RelayEnvelope(result.id,box:try seal(result,context:"receipt/"+result.id.uuidString.lowercased(),limit:8900))
    }
    public func receipt(_ message: RelayEnvelope) throws -> MobileReceipt {
        let item: MobileReceipt = try open(message.box,context:"receipt/"+message.id)
        guard item.id.uuidString.lowercased() == message.id,
              (-5...130).contains(Date().timeIntervalSince(item.created)) else { throw RelayFailure.expired }
        return item
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public final class RelayAPI: Sendable {
    public enum Path: String, Sendable { case invite, claim, sync, snapshot, action, push, link }
    private let profile: RelayProfile
    private let session: URLSession
    private let pinned: RelayTLS?
    public init(_ profile: RelayProfile) throws {
        guard profile.valid else { throw RelayFailure.invalid }
        self.profile = profile
        pinned = try profile.anchor.map { try RelayTLS(profile.endpoint,anchor:$0) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpShouldSetCookies = false
        session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }

    public func call(_ path: Path, _ packet: RelayPacket = RelayPacket()) async throws -> RelayResponse {
        guard let response = try await perform(path,packet:packet,tag:nil).0 else { throw RelayFailure.invalid }
        return response
    }
    public func snapshot(tag: String?) async throws -> (RelayResponse?,String?) {
        try await perform(.snapshot,packet:RelayPacket(),tag:tag)
    }
    private func perform(_ path: Path, packet: RelayPacket, tag: String?) async throws -> (RelayResponse?,String?) {
        var req = URLRequest(url:profile.endpoint.appendingPathComponent("v1").appendingPathComponent(path.rawValue))
        req.setValue("Bearer " + profile.credential,forHTTPHeaderField:"Authorization")
        req.httpMethod = path == .link ? "DELETE" : (path == .snapshot ? "GET" : "POST")
        if req.httpMethod == "POST" {
            req.httpBody = try JSONEncoder().encode(packet)
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        if let tag { req.setValue(tag,forHTTPHeaderField:"If-None-Match") }
        let data: Data
        let code: Int
        let etag: String?
        if let pinned {
            (data,code,etag) = try await pinned.perform(req)
        } else {
            let (body,response) = try await session.data(for:req)
            guard let http = response as? HTTPURLResponse else { throw RelayFailure.unavailable }
            (data,code,etag) = (body,http.statusCode,http.value(forHTTPHeaderField:"ETag"))
        }
        try Task.checkCancellation()
        switch code {
        case 200:
            guard data.count <= 300000 else { throw RelayFailure.invalid }
            return (try JSONDecoder().decode(RelayResponse.self,from:data),etag)
        case 304 where tag != nil: return (nil,tag)
        case 401: throw RelayFailure.disconnected
        case 429: throw RelayFailure.throttled
        case 409: throw path == .push ? RelayFailure.push : RelayFailure.expired
        default: throw RelayFailure.unavailable
        }
    }
}
