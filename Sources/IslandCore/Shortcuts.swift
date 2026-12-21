import Foundation

/// Physical ANSI positions. Key codes keep bindings stable across input sources.
public enum Keyboard {
    public static let grave: UInt16 = 50
    public static let rows: [[UInt16]] = [
        [grave, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24],
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42],
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39],
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]
    ]
    public static let keys: [UInt16: String] = {
        let labels = Array("`1234567890-=QWERTYUIOP[]\\ASDFGHJKL;'ZXCVBNM,./").map(String.init)
        return Dictionary(uniqueKeysWithValues: zip(rows.flatMap { $0 }, labels))
    }()
    public static let extra: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 53: "Esc", 63: "fn", 76: "⌤", 115: "Home", 119: "End",
        123: "←", 124: "→", 125: "↓", 126: "↑", 116: "⇞", 121: "⇟", 117: "⌦",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20"
    ]
}

public enum SoloModifier: UInt16, CaseIterable {
    case option = 58, control = 59, shift = 56, command = 55, fn = 63
    public init?(keyCode: UInt16) {
        switch keyCode {
        case 61: self = .option
        case 62: self = .control
        case 60: self = .shift
        case 54: self = .command
        default: self.init(rawValue:keyCode)
        }
    }
    public var name: String {
        switch self {
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shift: return "⇧ Shift"
        case .command: return "⌘ Command"
        case .fn: return "fn / 🌐"
        }
    }
}

/// Only these physical keys are registered with the system. The stored grave
/// binding remains available when the window shortcut is turned off.
public enum OptionAction: Equatable {
    case target(UInt16)
    case windows

    public static func map(_ codes: Set<UInt16>, direct: Bool, windows: Bool) -> [UInt16: Self] {
        var result = [UInt16: Self]()
        if direct {
            for code in codes where Keyboard.keys[code] != nil { result[code] = .target(code) }
        }
        if windows { result[Keyboard.grave] = .windows }
        return result
    }
}

/// A tap requires matching physical edges and no intervening input.
public struct ModifierTap {
    private var press: (key: UInt16, time: TimeInterval, activity: UInt32)?
    public static let holdDelay: TimeInterval = 0.18
    public private(set) var isHolding = false
    public var pendingOption: Bool {
        guard let press else { return false }
        return !isHolding && SoloModifier(keyCode: press.key) == .option
    }

    public init() {}
    public mutating func cancel() { press = nil; isHolding = false }

    /// Invoked once by a one-shot timer. A chord can cancel this before it fires.
    public mutating func beginHold(time: TimeInterval, activity: UInt32) -> Bool {
        guard pendingOption, let press, time >= press.time + Self.holdDelay,
              press.activity == activity else { return false }
        isHolding = true
        return true
    }

    public mutating func handle(code: UInt16, down: Bool, mixed: Bool, time: TimeInterval,
                                activity: UInt32 = 0) -> SoloModifier? {
        let previous = press
        let held = isHolding
        cancel()
        guard !mixed, let modifier = SoloModifier(keyCode:code) else { return nil }
        if down {
            if previous == nil { press = (code,time,activity) }
            return nil
        }
        guard let previous, previous.key == code, activity == previous.activity,
              (held || (0...0.55).contains(time-previous.time)) else { return nil }
        return modifier
    }
}

public enum ShortcutError: Error, LocalizedError {
    case invalidURL, missing, invalidKey, corruptData, full, insufficientKeys
    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "请填写有效的 HTTP 或 HTTPS 网址。"
        case .missing: return "找不到原文件，请重新选择。"
        case .invalidKey: return "请选择键盘上的有效键位。"
        case .corruptData: return "配置读取失败。已保留原文件，请在设置中查看数据目录。"
        case .insufficientKeys: return "空键不足，未更改现有绑定。"
        case .full: return "暂存区已满（100 项），请先移除部分引用。"
        }
    }
}

public struct LinkTarget: Codable, Equatable {
    public enum Kind: String, Codable {
        case application = "应用", file = "文件", folder = "文件夹", website = "网页"
    }
    public let kind: Kind
    public let title: String
    public let location: URL
    private let bookmark: Data?

    public init(file: URL) throws {
        guard file.isFileURL else { throw ShortcutError.missing }
        let url = file.standardizedFileURL
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { throw ShortcutError.missing }
        if directory.boolValue && url.pathExtension.lowercased() == "app" { kind = .application }
        else { kind = directory.boolValue ? .folder : .file }
        location = url
        let display = FileManager.default.displayName(atPath: url.path)
        title = kind == .application && display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        bookmark = kind == .application ? nil : try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public init(website raw: String, title: String = "") throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = value.contains("://") ? value : "https://" + value
        guard !value.isEmpty, !value.contains("\\"), !value.contains(where: { $0.isNewline }),
              let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              let host = url.host, !host.isEmpty, !host.contains(" "), url.user == nil, url.password == nil,
              !host.contains("%"), url.port.map({ (1...65535).contains($0) }) ?? true
        else { throw ShortcutError.invalidURL }
        self.kind = .website
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = label.isEmpty ? host : String(label.prefix(100))
        location = url
        bookmark = nil
    }

    public func resolve() -> URL? {
        if kind == .website { return try? LinkTarget(website: location.absoluteString).location }
        guard location.isFileURL else { return nil }
        var stale = false
        if let bookmark, let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutMounting, .withoutUI],
                                            relativeTo: nil, bookmarkDataIsStale: &stale), url.isFileURL,
           FileManager.default.fileExists(atPath: url.path) { return url }
        return FileManager.default.fileExists(atPath: location.path) ? location : nil
    }

    public var subtitle: String { location.isFileURL ? (location.path as NSString).abbreviatingWithTildeInPath : location.absoluteString }
}

public struct ShelfItem: Codable, Identifiable, Equatable {
    public let id: UUID
    public let target: LinkTarget
    public var pinned: Bool
    public init(_ target: LinkTarget) {
        id = UUID()
        self.target = target
        pinned = false
    }
}

/// History intentionally has no file bookmark, document content or custom label.
public struct ShelfReference: Identifiable, Codable, Equatable {
    public let location: URL
    public let date: Date
    public var id: URL { location }
    public static let lifetime: TimeInterval = 30 * 86400

    public init(location: URL, date: Date) {
        self.location = location
        self.date = date
    }

    public var available: Bool {
        if location.isFileURL {
            return (location.host ?? "").isEmpty && FileManager.default.fileExists(atPath:location.path)
        }
        return (try? LinkTarget(website:location.absoluteString)) != nil
    }

    public func target() throws -> LinkTarget {
        guard available else { throw ShortcutError.missing }
        return location.isFileURL ? try LinkTarget(file:location) : try LinkTarget(website:location.absoluteString)
    }
}

/// One atomic file per collection. A failed write leaves the previous state intact.
public final class Library {
    // Resolving default application paths is only needed when the launcher is used.
    private let defaultBindings: () -> [UInt16: LinkTarget]
    public private(set) lazy var bindings = defaultBindings()
    public private(set) var shelf: [ShelfItem] = []
    public let root: URL
    public private(set) var history: [ShelfReference] = []
    public private(set) var historyError = false
    private var historyFile: URL { root.appendingPathComponent("History.json") }
    private var invalidBindings = false
    private var invalidShelf = false
    public var hasLoadError: Bool { invalidBindings || invalidShelf }

    public init(root: URL, defaults: @autoclosure @escaping () -> [UInt16: LinkTarget] = [:]) {
        self.root = root
        defaultBindings = defaults
        let keys = root.appendingPathComponent("Bindings.json")
        let items = root.appendingPathComponent("Shelf.json")
        if FileManager.default.fileExists(atPath: keys.path) {
            do { bindings = try LocalData.read([UInt16: LinkTarget].self, at: keys) }
            catch { bindings = [:]; invalidBindings = true }
        }
        if FileManager.default.fileExists(atPath: items.path) {
            do { shelf = try LocalData.read([ShelfItem].self, at: items) }
            catch { invalidShelf = true }
        }
        if FileManager.default.fileExists(atPath:historyFile.path) {
            do {
                history = try LocalData.read([ShelfReference].self, at:historyFile)
                try pruneHistory()
            } catch { historyError = true }
        }
    }

    public func pruneHistory(now: Date = Date()) throws {
        let fresh = history.filter { now.timeIntervalSince($0.date) < ShelfReference.lifetime && $0.date <= now + 60 }
        if fresh.count != history.count { try saveHistory(fresh) }
    }

    public func forget(_ location: URL?) throws {
        if historyError && location != nil { throw ShortcutError.corruptData }
        try saveHistory(location == nil ? [] : history.filter { $0.location != location })
    }

    private func saveHistory(_ items: [ShelfReference]) throws {
        try LocalData.save(items, at:historyFile)
        history = items
        historyError = false
    }

    private func remember(_ targets: [LinkTarget]) {
        guard !targets.isEmpty, !historyError else { return }
        let now = Date()
        var seen = Set<URL>()
        let entries = targets.map { ShelfReference(location:$0.location, date:now) } + history
        do {
            try saveHistory(entries.filter { now.timeIntervalSince($0.date) < ShelfReference.lifetime && seen.insert($0.location).inserted })
        } catch { historyError = true }
    }

    public func bind(_ key: UInt16, target: LinkTarget?, swapFrom: UInt16? = nil) throws {
        guard !invalidBindings else { throw ShortcutError.corruptData }
        guard Keyboard.keys[key] != nil else { throw ShortcutError.invalidKey }
        var next = bindings
        if let from = swapFrom {
            guard Keyboard.keys[from] != nil else { throw ShortcutError.invalidKey }
            next[from] = bindings[key]
        }
        next[key] = target
        try storeBindings(next)
    }

    /// An explicit target can be replaced. A multi-file drop only uses free
    /// keys after it. Stage all changes before writing a single atomic file.
    public func bindDrop(_ entries: [LinkTarget], startingAt code: UInt16) throws {
        guard !invalidBindings else { throw ShortcutError.corruptData }
        let layout = Array(Keyboard.rows.joined())
        guard let i = layout.firstIndex(of:code), !entries.isEmpty else { throw ShortcutError.invalidKey }
        let free = (layout.dropFirst(i+1) + layout.prefix(i)).filter {
            bindings[$0] == nil && $0 != Keyboard.grave
        }
        guard entries.count <= free.count+1 else { throw ShortcutError.insufficientKeys }
        var next = bindings
        for (key,entry) in zip([code] + free, entries) { next[key] = entry }
        try storeBindings(next)
    }

    private func storeBindings(_ next: [UInt16: LinkTarget]) throws {
        guard next != bindings else { return }
        try LocalData.save(next, at: root.appendingPathComponent("Bindings.json"))
        bindings = next
    }

    public func add(_ targets: [LinkTarget]) throws {
        var next = shelf
        for target in targets.reversed() {
            if let existing = next.firstIndex(where: { $0.target.location == target.location }) {
                let moved = next.remove(at: existing)
                next.insert(moved, at: 0)
            } else {
                guard next.count < 100 else { throw ShortcutError.full }
                next.insert(ShelfItem(target), at: 0)
            }
        }
        try update(next)
        remember(targets)
    }

    public func update(_ items: [ShelfItem]) throws {
        guard !invalidShelf else { throw ShortcutError.corruptData }
        let sorted = items.filter(\.pinned) + items.filter { !$0.pinned }
        try LocalData.save(sorted, at: root.appendingPathComponent("Shelf.json"))
        let remaining = Set(sorted.map(\.id))
        remember(shelf.filter { !remaining.contains($0.id) }.map(\.target))
        shelf = sorted
    }
}
