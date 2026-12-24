import Foundation

/// Manage only command entries owned by this app. Never replace a malformed configuration.
public struct HookInstaller {
    public enum Client: String, CaseIterable, Identifiable {
        case codex, claude, workbuddy, antigravity, gemini, cursor, codebuddy, copilot
        public var id: String { rawValue }
        public var title: String { Bridge.providers[rawValue] ?? rawValue }
        public var file: String {
            switch self {
            case .copilot: return ".copilot/hooks/jiavis-island.json"
            case .codex: return ".codex/hooks.json"
            case .claude: return ".claude/settings.json"
            case .gemini: return ".gemini/settings.json"
            case .cursor: return ".cursor/hooks.json"
            case .codebuddy: return ".codebuddy/settings.json"
            case .workbuddy: return ".workbuddy/settings.json"
            case .antigravity: return ".gemini/config/hooks.json"
            }
        }
        var events: [String] {
            switch self {
            case .copilot: return ["userPromptSubmitted","postToolUse","agentStop"]
            case .codex: return ["PermissionRequest"]
            case .claude: return ["UserPromptSubmit","PermissionRequest","PreToolUse","PostToolUse","Stop","StopFailure",
                                  "Notification","SubagentStart","SubagentStop"]
            case .gemini: return ["BeforeAgent","BeforeTool","AfterTool","AfterAgent","Notification"]
            case .cursor: return ["beforeSubmitPrompt","postToolUse","stop"]
            case .antigravity: return ["PreInvocation","PreToolUse","PostToolUse","Stop"]
            case .workbuddy, .codebuddy: return ["UserPromptSubmit","PreToolUse","PostToolUse","Stop"]
            }
        }
    }
    // Antigravity maps plugin names directly to their event tables.
    private func namespace(_ client: Client) -> String { client == .antigravity ? "jiavis-island" : "hooks" }
    private func direct(_ client: Client, _ event: String) -> Bool {
        client == .cursor || client == .copilot ||
            (client == .antigravity && (event == "PreInvocation" || event == "Stop"))
    }

    public let home: URL
    public let executable: URL
    public init(home: URL, executable: URL) {
        self.home = home
        self.executable = executable
    }

    private typealias Object = [String: Any]
    private func entry(_ client: Client, _ event: String) -> Object {
        let quoted = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let command = "if [ -x \(quoted) ]; then \(quoted) hook \(client.rawValue) \(event); fi # jiavis-island:v1"
        if client == .copilot { return ["type":"command", "command":command, "timeoutSec":5] }
        if client == .cursor { return ["command": command] }
        var hook: Object = ["type":"command","command":command]
        if event == "PermissionRequest" || (client == .claude && event == "PreToolUse") {
            hook["timeout"] = 100
        }
        if client == .antigravity {
            hook["timeout"] = 5
            return direct(client,event) ? hook : ["matcher":".*","hooks":[hook]]
        }
        return ["hooks":[hook]]
    }

    private func ours(_ command: Object) -> Bool {
        (command["command"] as? String)?.hasSuffix("; fi # jiavis-island:v1") == true
    }

    public func installed(_ client: Client) -> Bool {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(client.file)),
              let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let hooks = root[namespace(client)] as? Object, hooks["enabled"] as? Bool != false else { return false }
        return client.events.allSatisfy { event in
            guard let rows = hooks[event] as? [Object] else { return false }
            return rows.contains { row in
                if direct(client,event) { return ours(row) }
                return (row["hooks"] as? [Object])?.contains(where: ours) == true
            }
        }
    }

    @discardableResult public func set(_ client: Client, enabled: Bool) throws -> URL? {
        let fm = FileManager.default
        let path = home.appendingPathComponent(client.file)
        let dir = path.deletingLastPathComponent()
        guard dir.resolvingSymlinksInPath().path == dir.standardizedFileURL.path,
              (try? fm.destinationOfSymbolicLink(atPath: path.path)) == nil else { throw BridgeError.invalidConfig }
        let original = fm.fileExists(atPath: path.path) ? try Data(contentsOf: path) : nil
        if !enabled && original == nil { return nil }
        var root: Object = [:]
        if let original {
            guard let parsed = try? JSONSerialization.jsonObject(with: original) as? Object else { throw BridgeError.invalidConfig }
            root = parsed
        }
        let key = namespace(client)
        guard root[key] == nil || root[key] is Object else { throw BridgeError.invalidConfig }
        var hooks = root[key] as? Object ?? [:]
        if enabled && client == .antigravity && hooks["enabled"] as? Bool == false { throw BridgeError.invalidConfig }
        for event in client.events {
            guard hooks[event] == nil || hooks[event] is [Object] else { throw BridgeError.invalidConfig }
            var rows = hooks[event] as? [Object] ?? []
            rows = rows.compactMap { row in
                if direct(client,event) { return ours(row) ? nil : row }
                guard let commands = row["hooks"] as? [Object], commands.contains(where: ours) else { return row }
                let others = commands.filter { !ours($0) }
                if others.isEmpty { return nil }
                var kept = row
                kept["hooks"] = others
                return kept
            }
            if enabled { rows.append(entry(client, event)) }
            if rows.isEmpty { hooks.removeValue(forKey: event) }
            else { hooks[event] = rows }
        }
        if hooks.isEmpty { root.removeValue(forKey: key) } else { root[key] = hooks }
        if (client == .cursor || client == .copilot) && root["version"] == nil && enabled { root["version"] = 1 }
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data([10])
        guard original != encoded else { return nil }
        try LocalData.ensure(dir)
        var backup: URL?
        if let original {
            let copy = dir.appendingPathComponent(path.lastPathComponent + ".jiavis-" + UUID().uuidString + ".bak")
            try fm.copyItem(at: path, to: copy)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            backup = copy
            guard try Data(contentsOf: path) == original else { throw BridgeError.invalidConfig }
        } else if fm.fileExists(atPath: path.path) { throw BridgeError.invalidConfig }
        let pending = dir.appendingPathComponent(".jiavis-" + UUID().uuidString)
        guard fm.createFile(atPath: pending.path, contents: encoded, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? fm.removeItem(at: pending) }
        if original != nil {
            guard try Data(contentsOf: path) == original else { throw BridgeError.invalidConfig }
            guard rename(pending.path, path.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } else { try fm.moveItem(at: pending, to: path) }
        return backup
    }
}
