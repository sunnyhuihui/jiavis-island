import Foundation
import CryptoKit

/// One self-contained plugin. Keep hand-written files intact, including locally edited copies.
public struct OpenCodeInstaller {
    public enum Version: String, CaseIterable { case v2 = "V2", v1 = "V1" }
    public let destination: URL
    private let resources: URL
    private let executable: URL
    public init(home: URL, resources: URL, executable: URL) {
        destination = home.appendingPathComponent(".config/opencode/plugins/jiavis-island.js")
        self.resources = resources
        self.executable = executable
    }

    private func signature(_ data: Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x", $0) }.joined()
    }

    public var installed: Version? {
        guard let info = try? destination.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey]),
              info.isSymbolicLink != true, info.isRegularFile == true, (info.fileSize ?? Int.max) < 128 * 1024,
              let data = try? Data(contentsOf:destination), let end = data.firstIndex(of:10) else { return nil }
        let header = String(decoding:data[..<end],as:UTF8.self)
        let digest = signature(data[(end+1)...])
        return Version.allCases.first { header == "// jiavis-island \($0.rawValue) \(digest)" }
    }

    public func install(_ version: Version) throws {
        let folder = destination.deletingLastPathComponent()
        guard folder.resolvingSymlinksInPath().path == folder.standardizedFileURL.path,
              !FileManager.default.fileExists(atPath:destination.path),
              FileManager.default.isExecutableFile(atPath:executable.path) else { throw BridgeError.invalidConfig }
        let source = try String(contentsOf:resources.appendingPathComponent("adapter.mjs"), encoding:.utf8)
            .replacingOccurrences(of:"export function reporter",with:"function reporter")
        let adapter = try String(contentsOf:resources.appendingPathComponent(version == .v2 ? "index.js" : "v1.js"), encoding:.utf8)
            .replacingOccurrences(of:#"import { reporter } from "./adapter.mjs";"#,with:"")
        let path = String(decoding:try JSONEncoder().encode(executable.path),as:UTF8.self)
        let code = source.replacingOccurrences(of:"const executable = [",with:"const executable = [\(path), ") + "\n" + adapter
        let data = Data(code.utf8)
        let header = "// jiavis-island \(version.rawValue) \(signature(data))\n"
        try LocalData.ensure(folder)
        try (Data(header.utf8) + data).write(to:destination, options:.withoutOverwriting)
    }

    public func remove() throws {
        guard installed != nil, destination.resolvingSymlinksInPath().path == destination.standardizedFileURL.path
        else { throw BridgeError.invalidConfig }
        try FileManager.default.removeItem(at:destination)
    }
}
