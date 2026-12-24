import AppKit
import IslandCore

/// Keep disk enumeration and transliteration off the event-handling thread.
struct ApplicationCatalog {
    var targets: [LinkTarget] = []
    var names: [URL:String] = [:]

    static func scan() -> ApplicationCatalog {
        let fm = FileManager.default
        let roots = ["/Applications", "/System/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        var found: [LinkTarget] = []
        for path in roots {
            let root = URL(fileURLWithPath:path)
            guard let files = fm.enumerator(at:root, includingPropertiesForKeys:[.isDirectoryKey],
                                            options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { continue }
            for case let url as URL in files {
                if files.level >= 3 { files.skipDescendants() }
                guard url.pathExtension.lowercased() == "app", !["jiavis-island.app", "Jarvis Island.app"].contains(url.lastPathComponent),
                      let target = try? LinkTarget(file:url), target.kind == .application else { continue }
                found.append(target)
            }
        }
        if let finder = try? LinkTarget(file:URL(fileURLWithPath:"/System/Library/CoreServices/Finder.app")) {
            found.append(finder)
        }
        var result = ApplicationCatalog()
        result.targets = found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        for app in found { result.names[app.location] = aliases(app) }
        return result
    }

    static func aliases(_ item: LinkTarget) -> String {
        guard let spaced = item.title.applyingTransform(.toLatin, reverse:false)?
            .folding(options:[.diacriticInsensitive,.caseInsensitive], locale:.current) else { return "" }
        let words = spaced.split(whereSeparator: { $0.isWhitespace })
        return words.joined() + " " + String(words.compactMap(\.first))
    }

    /// A pinned alias can match by title, original app name or host.
    mutating func search(_ query: String, first: [LinkTarget]) -> [LinkTarget] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        var seen = Set<URL>()
        var prefix: [LinkTarget] = []
        var partial: [LinkTarget] = []
        for app in first + targets where seen.insert(app.location).inserted {
            if text.isEmpty { prefix.append(app); continue }
            let name = app.location.isFileURL ? app.location.deletingPathExtension().lastPathComponent : app.location.host ?? ""
            if names[app.location] == nil { names[app.location] = Self.aliases(app) }
            let aliases = names[app.location] ?? ""
            if app.title.localizedCaseInsensitiveContains(text) || name.localizedCaseInsensitiveContains(text)
                || app.location.lastPathComponent.localizedCaseInsensitiveContains(text)
                || aliases.localizedCaseInsensitiveContains(text) {
                let starts = [app.title, name, aliases].contains {
                    $0.range(of:text,options:[.anchored,.caseInsensitive,.diacriticInsensitive]) != nil
                }
                if starts || aliases.localizedCaseInsensitiveContains(" " + text) { prefix.append(app) }
                else { partial.append(app) }
            }
        }
        return prefix + partial
    }
}
