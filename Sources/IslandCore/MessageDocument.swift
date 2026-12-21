import Foundation

/// A small, inert document for the island. Never hand a message, a tag or a
/// link to a browser while reading a log. File resolution is deferred to clicks.
public struct MessageDocument: Equatable {
    public enum Block: Equatable {
        case paragraph(String)
        case heading(Int,String)
        case quote(String)
        case separator
        case table([[String]])
        case code(String,String)
        case resource(String,URL,Bool)
        case image(String,Data)
    }

    public private(set) var blocks = [Block]()
    private let cwd: String?

    public init(_ step: SessionStep, cwd: String?) {
        self.cwd = cwd
        var paragraph = [String]()
        var fence: String?
        var language = ""
        func flush() {
            if let _ = fence {
                blocks.append(.code(language,paragraph.joined(separator:"\n")))
            } else if !paragraph.isEmpty {
                prose(paragraph.joined(separator:"\n"))
            }
            paragraph.removeAll(keepingCapacity:true)
        }
        for line in step.text.components(separatedBy:"\n") {
            let trimmed = line.trimmingCharacters(in:.whitespaces)
            if let marker = fence {
                if trimmed == marker { flush(); fence = nil }
                else { paragraph.append(line) }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                fence = String(trimmed.prefix(3))
                language = String(trimmed.dropFirst(3).prefix(40)).trimmingCharacters(in:.whitespaces)
            } else { paragraph.append(line) }
        }
        flush()
        for attachment in step.attachments {
            switch attachment {
            case let .link(label,path,image):
                guard let url = Self.url(path,cwd:cwd), !blocks.contains(where: {
                    if case let .resource(_,prior,_) = $0 { return prior == url }
                    return false
                }) else { continue }
                blocks.append(.resource(label,url,image || Self.imageExtensions.contains(url.pathExtension.lowercased())))
            case let .bytes(name,data): blocks.append(.image(name,data))
            }
        }
    }

    public static let imageExtensions: Set<String> = ["png","jpg","jpeg","gif","webp","heif","heic","tiff","bmp","avif"]

    public static func url(_ raw: String, cwd: String?) -> URL? {
        var path = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if path.hasPrefix("<"), path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
        guard !path.isEmpty, path.utf8.count <= 4096, !path.contains("••••"),
              !path.hasPrefix("//"), path.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
        let lower = path.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return try? LinkTarget(website:path).location
        }
        if lower.hasPrefix("file://") {
            guard let ref = URL(string:path), ref.isFileURL, (ref.host ?? "").isEmpty,
                  ref.user == nil,ref.password == nil else { return nil }
            path = ref.path
        } else {
            guard path.range(of:#"^[a-zA-Z][a-zA-Z0-9+.-]*:"#,options:.regularExpression) == nil else { return nil }
            path = path.replacingOccurrences(of:#"(?:#L\d+(?:-L?\d+)?|:\d+(?::\d+)?)$"#,with:"",options:.regularExpression)
            path = path.removingPercentEncoding ?? path
        }
        guard !path.isEmpty, !path.hasPrefix("//"), !path.hasPrefix("#"),
              path.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
        if path.hasPrefix("~/") { path = (path as NSString).expandingTildeInPath }
        if path.hasPrefix("/") { return URL(fileURLWithPath:path,isDirectory:false).standardizedFileURL }
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath:cwd,isDirectory:true).appendingPathComponent(path,isDirectory:false).standardizedFileURL
    }

    private static let structures = try! NSRegularExpression(
        pattern:#"(?is)<(pre|table)\b[^>]*>(.*?)(?:</\1\s*>|\z)"#)

    private mutating func prose(_ raw: String) {
        guard raw.contains("<") else { lines(raw); return }
        let safe = raw.replacingOccurrences(
            of:#"(?is)<!--.*?(?:-->|\z)|<(script|style|iframe|object|svg|head)\b[^>]*>.*?(?:</\1\s*>|\z)"#,
            with:"",options:.regularExpression)
        var start = safe.startIndex
        for match in Self.structures.matches(in:safe,range:NSRange(safe.startIndex...,in:safe)) {
            guard let span = Range(match.range,in:safe), let tag = Range(match.range(at:1),in:safe),
                  let content = Range(match.range(at:2),in:safe) else { continue }
            lines(Self.html(String(safe[start..<span.lowerBound])))
            let body = String(safe[content])
            if safe[tag].lowercased() == "pre" {
                let language = body.range(of:#"(?i)(?<=language-)[\w.+-]{1,32}(?=["'])"#,options:.regularExpression)
                let code = body.replacingOccurrences(of:#"(?i)^<code\b[^>]*>|</code\s*>\s*$"#,with:"",options:.regularExpression)
                blocks.append(.code(language.map { String(body[$0]) } ?? "",Self.entities(code)))
            } else {
                let rows = Self.html(body).components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }
                    .filter { !$0.isEmpty }.map(Self.cells)
                appendTable(rows)
            }
            start = span.upperBound
        }
        if start < safe.endIndex { lines(Self.html(String(safe[start...]))) }
    }

    private static func cells(_ line: String) -> [String] {
        line.trimmingCharacters(in:CharacterSet(charactersIn:"|")).components(separatedBy:"|")
            .map { $0.trimmingCharacters(in:.whitespaces) }
    }

    private mutating func appendTable(_ rows: [[String]]) {
        guard !rows.isEmpty else { return }
        // Avoid constructing thousands of SwiftUI cells for a CSV-like response.
        if rows.count <= 60 && rows.allSatisfy({ $0.count <= 24 }) && rows.reduce(0,{ $0 + $1.count }) <= 300 {
            blocks.append(.table(rows))
        } else {
            blocks.append(.code("表格",rows.map { $0.joined(separator:"  |  ") }.joined(separator:"\n")))
        }
    }

    private mutating func lines(_ text: String) {
        let lines = text.components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.isEmpty { continue }
            if line.contains("|"), index < lines.count, lines[index].contains("|"),
               lines[index].contains("-"), lines[index].allSatisfy({ "|-: ".contains($0) }) {
                var table = [Self.cells(line)]
                index += 1
                while index < lines.count, lines[index].contains("|") {
                    table.append(Self.cells(lines[index]))
                    index += 1
                }
                appendTable(table)
                continue
            }
            if ["---","***","___"].contains(line) { blocks.append(.separator); continue }
            let depth = line.prefix(while:{ $0 == "#" }).count
            let quote = line.hasPrefix("> ")
            let heading = depth > 0 && depth <= 6 && line.dropFirst(depth).first == " "
            let list = ["- ","* ","+ "].contains(String(line.prefix(2)))
            let value = heading ? String(line.dropFirst(depth+1)) :
                (quote || list) ? (list ? "•  " : "") + line.dropFirst(2) : line
            let (sentence,refs) = links(value)
            if !sentence.isEmpty {
                if heading { blocks.append(.heading(depth,sentence)) }
                else if quote { blocks.append(.quote(sentence)) }
                else { blocks.append(.paragraph(sentence)) }
            }
            blocks.append(contentsOf:refs)
        }
    }

    /// Markdown destinations can be unescaped local paths with spaces, CJK,
    /// and balanced parentheses. Keep link-shaped text inside inline code.
    private func links(_ line: String) -> (String,[Block]) {
        guard line.contains("](") else { return (line,[]) }
        var cursor = line.startIndex, literal = false
        var result = "", refs = [Block]()
        var nextBracket: String.Index?
        while cursor < line.endIndex {
            let current = line[cursor]
            if current == "`" { literal.toggle() }
            defer { cursor = line.index(after:cursor) }
            if current == "[", (nextBracket ?? line.startIndex) <= cursor {
                nextBracket = line[cursor...].firstIndex(of:"]") ?? line.endIndex
            }
            guard !literal, current == "[", refs.count < 20, let close = nextBracket,
                  close < line.index(before:line.endIndex),line[line.index(after:close)] == "(" else {
                result.append(current)
                continue
            }
            let start = line.index(close,offsetBy:2)
            var end = start, depth = 1
            while end < line.endIndex {
                if line[end] == "(" { depth += 1 }
                if line[end] == ")" { depth -= 1 }
                if depth == 0 { break }
                end = line.index(after:end)
            }
            guard depth == 0 else { result += line[cursor...]; break }
            let label = String(line[line.index(after:cursor)..<close])
            var destination = String(line[start..<end])
            if destination.hasSuffix("\""),let title = destination.range(of:" \"",options:.backwards) {
                destination = String(destination[..<title.lowerBound])
            }
            let image = result.last == "!"
            if image { result.removeLast() }
            cursor = end
            guard let url = Self.url(destination,cwd:cwd) else { result += label; continue }
            let name = label.isEmpty ? url.lastPathComponent : label
            if image || url.isFileURL {
                refs.append(.resource(name,url,image || Self.imageExtensions.contains(url.pathExtension.lowercased())))
            } else {
                result += "[\(name)](\(url.absoluteString))"
            }
        }
        if !refs.isEmpty { result = result.trimmingCharacters(in:CharacterSet(charactersIn:" \t·•|、，")) }
        return (result,refs)
    }

    private static func html(_ value: String) -> String {
        var result = value
        func replace(_ pattern: String, _ template: String) {
            result = result.replacingOccurrences(of:pattern,with:template,options:.regularExpression)
        }
        replace(#"(?i)<img\s+[^>]*?\balt\s*=\s*["']([^"']+)["'][^>]*?\bsrc\s*=\s*["']([^"']+)["'][^>]*>"#,"![$1]($2)")
        replace(#"(?i)<img\s+[^>]*?\bsrc\s*=\s*["']([^"']+)["'][^>]*?\balt\s*=\s*["']([^"']+)["'][^>]*>"#,"![$2]($1)")
        replace(#"(?i)<img\s+[^>]*?\bsrc\s*=\s*["']([^"']+)["'][^>]*>"#,"![图片]($1)")
        replace(#"(?is)<a\s+[^>]*?\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a\s*>"#,"[$2]($1)")
        for n in 1...6 {
            replace(#"(?i)<h\#(n)\b[^>]*>"#,"\n" + String(repeating:"#",count:n) + " ")
        }
        replace(#"(?i)<hr\b[^>]*>"#,"\n---\n")
        replace(#"(?i)<li\b[^>]*>"#,"\n- ")
        replace(#"(?i)</?(?:b|strong)\b[^>]*>"#,"**")
        replace(#"(?i)</?(?:em|i)\b[^>]*>"#,"*")
        replace(#"(?i)</?code\b[^>]*>"#,"`")
        replace(#"(?i)<blockquote\b[^>]*>"#,"\n> ")
        replace(#"(?i)</(?:th|td)>\s*"#," | ")
        replace(#"(?i)</?(?:p|div|pre|br|hr|tr|section|article|ul|ol|table)\b[^>]*>|</h[1-6]>"#,"\n")
        replace(#"(?i)</?(?:html|body|span|a|img|small|details|summary|time|font|thead|tbody|th|td|li|blockquote|del|mark)\b[^>]*>"#,"")
        return entities(result)
    }

    private static func entities(_ text: String) -> String {
        var result = text
        for (key,value) in [("&lt;","<"),("&gt;",">"),("&quot;","\""),("&#39;","'"),("&nbsp;"," "),("&amp;","&")] {
            result = result.replacingOccurrences(of:key,with:value)
        }
        return result
    }
}
