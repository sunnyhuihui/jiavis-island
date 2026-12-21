import Foundation
import CryptoKit

/// Only the version and the release notes come from the feed. Both links are
/// constructed locally and an incomplete release never falls back to another file.
public struct IslandRelease: Sendable {
    public static let releases = URL(string: "https://github.com/sunnyhuihui/jiavis-island/releases")!
    public let version: String
    public let preview: Bool
    public let notes: String
    public let size: Int?
    private var digest: String?
    public static let maxSize = 64 * 1024 * 1024

    public var page: URL { Self.releases.appendingPathComponent("tag/v" + version) }
    public var dmg: URL { Self.package(version) }
    public var canDownload: Bool { digest != nil }

    private static func package(_ version: String) -> URL {
        releases.appendingPathComponent("download/v\(version)/jiavis-island-\(version)-universal.dmg")
    }

    private struct Entry: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
        let body, published_at: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name, state, browser_download_url: String
            let size: Int
            let digest: String?
        }
    }

    // Accept canonical x.y.z only. Ignore nightly, rc, watch-only and arbitrary tags.
    private static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map(String.init).joined(separator: ".") == version else { return nil }
        return numbers
    }

    public static func latest(in data: Data, after current: String) throws -> IslandRelease? {
        guard let installed = components(current) else { throw CocoaError(.coderInvalidValue) }
        var best = installed
        var latest: Entry?
        for entry in try JSONDecoder().decode([Entry].self, from: data) {
            // Our 0.x builds are public previews. Stable builds should never opt into a preview.
            guard !entry.draft, entry.published_at != nil, entry.tag_name.first == "v",
                  let next = components(String(entry.tag_name.dropFirst())),
                  !entry.prerelease || (installed[0] == 0 && next[0] == 0),
                  best.lexicographicallyPrecedes(next) else { continue }
            latest = entry
            best = next
        }
        return latest.map(Self.init)
    }

    private init(_ entry: Entry) {
        version = String(entry.tag_name.dropFirst())
        preview = entry.prerelease
        notes = Self.plainNotes(entry.body ?? "")
        let url = Self.package(version)
        let asset = entry.assets.first { $0.name == url.lastPathComponent }
        guard let asset, asset.state == "uploaded", (1...Self.maxSize).contains(asset.size),
              asset.browser_download_url == url.absoluteString,
              let hash = asset.digest, hash.hasPrefix("sha256:") else {
            size = nil
            return
        }
        size = asset.size
        digest = Self.sha256(hash.dropFirst(7))
    }

    private static func sha256(_ value: Substring) -> String? {
        guard value.utf8.count == 64, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return value.lowercased()
    }

    // GitHub's public Atom feed survives shared-IP REST rate limits. It has no
    // prerelease flag, so only use it for the 0.x preview channel.
    public static func latestPreview(atom data: Data, after current: String) throws -> IslandRelease? {
        guard let installed = components(current), installed[0] == 0,
              let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE"),
              let feed = try XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever).rootElement(),
              feed.name == "feed", feed.uri == "http://www.w3.org/2005/Atom" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let prefix = releases.absoluteString + "/tag/v"
        var best = installed
        var latest: IslandRelease?
        for item in feed.elements(forName: "entry") {
            guard let link = item.elements(forName: "link").first?.attribute(forName: "href")?.stringValue,
                  link.hasPrefix(prefix) else { continue }
            let version = String(link.dropFirst(prefix.count))
            guard let next = components(version), best.lexicographicallyPrecedes(next) else { continue }
            guard next[0] == 0 else { throw CocoaError(.fileReadUnsupportedScheme) }
            let html = item.elements(forName: "content").first?.stringValue ?? ""
            latest = IslandRelease(Entry(tag_name: "v" + version, draft: false, prerelease: true,
                                         body: html, published_at: nil, assets: []))
            best = next
        }
        return latest
    }

    public func withChecksums(_ data: Data) -> Self {
        let matches = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, fields[1] == dmg.lastPathComponent else { return nil }
            return Self.sha256(fields[0])
        }
        var result = self
        result.digest = matches.count == 1 ? matches[0] : nil
        return result
    }

    // Display untrusted release text without loading images, HTML or external links.
    private static func plainNotes(_ value: String) -> String {
        String(value.prefix(12_000))
            .replacingOccurrences(of: #"<li\b[^>]*>"#, with: "• ", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"!?\[([^\]\n]*)\]\([^\n)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^#{1,6} "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A GitHub digest checks file integrity. It does not authenticate the publisher.
    public func verifies(_ file: URL) -> Bool {
        guard let digest, file.isFileURL,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let length = info.fileSize, (1...Self.maxSize).contains(length), size == nil || length == size,
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), bytes.count == length else { return false }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest
    }
}
