import Foundation

public struct FinderTemplate: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var suffix: String
    public var visible: Bool
    public var content: String

    public init(_ name: String, _ suffix: String, content: String = "", id: String = UUID().uuidString,
                visible: Bool = true) {
        self.id = id
        self.name = name
        self.suffix = suffix
        self.content = content
        self.visible = visible
    }

    public static let defaults = [
        ("文本文档","txt"), ("Markdown","md"), ("Word 文档","docx"),
        ("Excel 工作簿","xlsx"), ("PowerPoint 演示文稿","pptx"), ("JSON","json"),
        ("SQL","sql"), ("Python","py"), ("Shell","sh")
    ].map { name, ext in
        FinderTemplate(name,ext,content:ext == "json" ? "{}\n" : "",id:"jarvis." + ext)
    }

    public var builtIn: Bool { Self.defaults.contains(where:{ $0.id == id }) }
    public var filename: String { (name.first?.isASCII == true ? "新建 " : "新建") + name }
    public var office: Bool { ["docx","xlsx","pptx"].contains(suffix) }
    public var valid: Bool {
        guard !name.isEmpty, name.utf8.count <= 160, name == name.trimmingCharacters(in:.whitespacesAndNewlines),
              !name.hasPrefix("."), !name.hasSuffix("."), !name.contains("/"), !name.contains(":"),
              !name.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl }),
              (1...12).contains(suffix.utf8.count),
              suffix.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }),
              content.utf8.count <= 65536, !content.contains("\0") else { return false }
        if let original = Self.defaults.first(where:{ $0.id == id }) {
            return suffix == original.suffix && (!office || content.isEmpty)
        }
        return UUID(uuidString:id) != nil && !office &&
            !["app","pkg","dmg","webloc","command","desktop","scpt","workflow","terminal","inetloc","alias"].contains(suffix)
    }
}

public struct FinderOptions: Codable, Equatable, Sendable {
    public var enabled = true
    public var address = true
    public var newFile = true
    public var templates = FinderTemplate.defaults
    public var showsAddress: Bool { enabled && address }
    public var offersFiles: Bool { enabled && newFile && templates.contains(where:\.visible) }
    public init() {}

    private enum CodingKeys: String, CodingKey { case enabled, address, newFile, templates }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self,forKey:.enabled) ?? true
        address = try values.decodeIfPresent(Bool.self,forKey:.address) ?? true
        newFile = try values.decodeIfPresent(Bool.self,forKey:.newFile) ?? true
        if let saved = try values.decodeIfPresent([FinderTemplate].self,forKey:.templates) {
            let existing = Set(saved.map(\.id))
            templates = saved + FinderTemplate.defaults.filter { !existing.contains($0.id) }
        }
        guard valid else { throw CocoaError(.fileReadCorruptFile) }
    }
    public var valid: Bool {
        templates.count <= 48 && Set(templates.map(\.id)).count == templates.count && templates.allSatisfy(\.valid)
    }
    public static func load(_ file: URL, preview: URL? = nil) throws -> Self {
        do { return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            guard let preview, FileManager.default.fileExists(atPath:preview.path) else { return Self() }
            guard preview.resolvingSymlinksInPath().path == preview.standardizedFileURL.path,
                  try preview.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true
            else { throw CocoaError(.fileReadCorruptFile) }
            return try load(preview)
        }
    }
}

public enum FinderPath {
    public static func levels(_ folder: URL) -> [URL] {
        guard folder.isFileURL, folder.path.hasPrefix("/") else { return [] }
        var result = [URL]()
        var current = folder.standardizedFileURL
        while current.path != "/" {
            result.append(current)
            current.deleteLastPathComponent()
        }
        result.append(URL(fileURLWithPath:"/",isDirectory:true))
        return result.reversed()
    }

    /// A nil index is an overflow menu for skipped ancestors.
    public static func visibleLevels(widths: [CGFloat], available: CGFloat) -> [Int?] {
        guard !widths.isEmpty else { return [] }
        if widths.reduce(0,+) <= available { return Array(widths.indices) }
        var start = max(0,widths.count - 2)
        var used = widths[start...].reduce(0,+) + 38
        while start > 1 && used + widths[start-1] <= available {
            start -= 1
            used += widths[start]
        }
        return (start > 0 ? [nil] : []) + Array(widths.indices.dropFirst(start))
    }

    public static func resolve(_ entry: String, from current: URL) -> URL? {
        let input = entry.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count < 4096, !input.contains("\0") else { return nil }
        let url: URL
        if input.hasPrefix("file:") {
            guard let link = URL(string:input), link.isFileURL, (link.host ?? "").isEmpty,
                  link.query == nil, link.fragment == nil else { return nil }
            url = link
        } else {
            guard !input.contains("://"), !input.hasPrefix("//") else { return nil }
            let path = (input as NSString).expandingTildeInPath
            // Finder's AXDocument URL may omit its final slash. Treat it as
            // a directory so a relative entry never starts one level too high.
            let base = URL(fileURLWithPath:current.path,isDirectory:true)
            url = URL(fileURLWithPath:path,isDirectory:true,relativeTo:base)
        }
        let folder = url.absoluteURL.standardizedFileURL
        guard let props = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey]),
              props.isDirectory == true, props.isPackage != true else { return nil }
        return URL(fileURLWithPath:folder.path,isDirectory:true)
    }
}
