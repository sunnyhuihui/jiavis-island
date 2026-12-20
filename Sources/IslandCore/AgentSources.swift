import Foundation

public enum LocalAgent: String, Codable, CaseIterable, Identifiable {
    case codex, claude, workbuddy, gemini
    public var id: String { rawValue }
    public var title: String { Bridge.providers[rawValue] ?? rawValue }
    public var relativePath: String {
        switch self {
        case .codex: return ".codex/sessions"
        case .claude: return ".claude/projects"
        case .workbuddy: return ".workbuddy/projects"
        case .gemini: return ".gemini/tmp"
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
