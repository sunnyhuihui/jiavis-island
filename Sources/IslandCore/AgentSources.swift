import Foundation

public enum LocalAgent: String, Codable, CaseIterable, Identifiable {
    case codex, claude, workbuddy, gemini, antigravity
    public var id: String { rawValue }
    public var title: String { Bridge.providers[rawValue] ?? rawValue }
    public var relativePath: String {
        switch self {
        case .codex: return ".codex/sessions"
        case .claude: return ".claude/projects"
        case .workbuddy: return ".workbuddy/projects"
        case .gemini: return ".gemini/tmp"
        case .antigravity: return ".gemini/antigravity/brain"
        }
    }
    public var folderName: String { (relativePath as NSString).lastPathComponent }
}

public struct AgentSources: Equatable, Codable {
    public var disabled: Set<LocalAgent> = []
    public var folders: [String:String] = [:]
    public init() {}

    public func directory(_ agent: LocalAgent, home: URL) -> URL {
        if let path = folders[agent.rawValue], path.hasPrefix("/") {
            return URL(fileURLWithPath:path, isDirectory:true).standardizedFileURL
        }
        return home.appendingPathComponent(agent.relativePath, isDirectory:true).standardizedFileURL
    }

    public func directories(_ agent: LocalAgent, home: URL) -> [URL] {
        let primary = directory(agent,home:home)
        guard agent == .antigravity, folders[agent.rawValue] == nil else { return [primary] }
        return [primary] + ["antigravity-ide","antigravity-cli"].map {
            home.appendingPathComponent(".gemini/\($0)/brain",isDirectory:true).standardizedFileURL
        }
    }

    public mutating func select(_ agent: LocalAgent, folder: URL?) {
        guard let folder else { folders.removeValue(forKey:agent.rawValue); return }
        // Accept both the data directory and the client home containing it.
        let child = folder.appendingPathComponent(agent.folderName, isDirectory:true)
        var isDirectory: ObjCBool = false
        let useChild = folder.lastPathComponent != agent.folderName &&
            FileManager.default.fileExists(atPath:child.path, isDirectory:&isDirectory) && isDirectory.boolValue
        folders[agent.rawValue] = (useChild ? child : folder).standardizedFileURL.path
    }

    public static func load(root: URL) -> AgentSources {
        let url = root.appendingPathComponent("Sources.json")
        guard FileManager.default.fileExists(atPath:url.path) else { return AgentSources() }
        if let sources = try? LocalData.read(Self.self, at:url) { return sources }
        // A damaged configuration must not silently re-enable excluded providers.
        var empty = AgentSources()
        empty.disabled = Set(LocalAgent.allCases)
        return empty
    }

    public func save(root: URL) throws {
        try LocalData.save(self, at:root.appendingPathComponent("Sources.json"))
    }
}
