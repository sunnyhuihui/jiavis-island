import Foundation

// The phone assigns local IDs. No Mac action IDs, transcript, attachments,
// filesystem paths or relay credentials are needed for a task list.
struct WatchTask: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let agent, title, project, state: String
    let since: Date

    var live: Bool { state == "working" || state == "waiting" }
    var label: String {
        switch state {
        case "waiting": return "待处理"
        case "working": return "进行中"
        case "completed": return "已完成"
        case "failed": return "出错"
        default: return "空闲"
        }
    }
}

struct WatchPacket: Codable, Equatable, Sendable {
    var connected: Bool
    var events: [WristEvent]
    var sampled: Date
    var pushRegistered: Bool
    var status: String = ""
    var practice: Bool?
    var tasks: [WatchTask]?
    // Separate delivery time from Mac sample time. A queued background
    // context must not resurrect old tasks after a newer disconnect.
    var issued: Date?
    var active: [WatchTask] { (tasks ?? []).filter(\.live) }
    var history: [WatchTask] { (tasks ?? []).filter { !$0.live }.sorted { $0.since > $1.since } }

    func encodedForTransfer(at now: Date = Date()) -> Data? {
        var value = self
        value.issued = now
        if !value.connected { value.events = []; value.tasks = nil }
        while let data = try? JSONEncoder().encode(value) {
            if data.count < 60_000 { return data }
            if value.tasks?.isEmpty == false { value.tasks?.removeLast() }
            else if !value.events.isEmpty { value.events.removeLast() }
            else { return nil }
        }
        return nil
    }

    func needsDelivery(after previous: Self?) -> Bool {
        guard let previous else { return true }
        if !connected { return previous.connected }
        // Streaming text can revise the Mac frame multiple times a second.
        // Only forward visible changes and a periodic freshness update.
        var normalized = self
        normalized.sampled = previous.sampled
        return normalized != previous || sampled.timeIntervalSince(previous.sampled) >= 18
    }

    func supersedes(_ previous: Self) -> Bool {
        if let issued, let before = previous.issued, issued < before { return false }
        if issued == nil && previous.issued != nil { return false }
        if !connected || !previous.connected || practice != previous.practice { return true }
        return sampled >= previous.sampled
    }
    #if DEBUG && targetEnvironment(simulator)
    var fixture = false
    #endif
    var current: Bool { connected && (-5...50).contains(Date().timeIntervalSince(sampled)) }
    static var offline: Self { Self(connected:false,events:[],sampled:Date(),pushRegistered:false) }
}

struct WatchRequest: Codable, Sendable {
    let choice: WristChoice?
    var appVersion: String?
    var appBuild: String?
}
