import CryptoKit
import Darwin
import Foundation

/// One user gesture, one connection to the user's existing app server. The CLI's
/// Unix control endpoint speaks WebSocket, not the CLI's newline-delimited stdio.
/// No background server, polling, token, remote endpoint or reconnect.
public final class CodexSocket {
    public enum Failure: Error { case unavailable, rejected, disconnected }
    private let fd: Int32
    private let end = ProcessInfo.processInfo.systemUptime + 3
    private var upgraded = false
    private var sequence = 0
    private var buffer = Data()

    public static func address(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        // The official CLI can publish a user-owned link to a shorter path
        // under the system temporary directory (Darwin's sun_path is small).
        let endpoint = home.appendingPathComponent(".codex/app-server-control/app-server-control.sock")
        var st = stat()
        guard lstat(endpoint.path,&st) == 0, st.st_uid == geteuid() else { return nil }
        let socket = endpoint.resolvingSymlinksInPath().path
        guard lstat(socket,&st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK,
              st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { return nil }
        return socket
    }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard let path = Self.address(home:home) else { throw Failure.unavailable }
        let local = socket(AF_UNIX,SOCK_STREAM,0)
        guard local >= 0 else { throw Failure.unavailable }
        fd = local
        PromptChannel.prepare(local,timeout:1)
        var uid: uid_t = 0, gid: gid_t = 0, pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard PromptChannel.address(path,{ connect(local,$0,$1) }),
              getpeereid(local,&uid,&gid) == 0, uid == geteuid(),
              getsockopt(local,SOL_LOCAL,LOCAL_PEERPID,&pid,&length) == 0, pid > 0,
              let peer = PromptChannel.executable(pid), ["codex","codex-app-server"].contains(peer.lastPathComponent)
        else { throw Failure.unavailable }
        try upgrade()
        upgraded = true
        _ = try call("initialize",["clientInfo":["name":"jiavis_island","version":
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"]])
        try sendJSON(["method":"initialized"])
    }

    deinit {
        if upgraded { try? sendFrame(8,Data([0x03,0xe8])) }
        close(fd)
    }

    public func call(_ method: String, _ params: [String:Any]) throws -> [String:Any] {
        sequence += 1
        try sendJSON(["method":method,"id":sequence,"params":params])
        for _ in 0..<32 {
            let data = try message()
            guard let reply = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                  reply["method"] == nil, reply["id"] as? Int == sequence else { continue }
            if reply["error"] != nil { throw Failure.rejected }
            guard let result = reply["result"] as? [String:Any] else { throw Failure.disconnected }
            return result
        }
        throw Failure.disconnected
    }

    private func upgrade() throws {
        let key = Data((0..<16).map { _ in UInt8.random(in:0...255) }).base64EncodedString()
        let headers = ["GET / HTTP/1.1","Host: localhost","Connection: Upgrade","Upgrade: websocket",
                       "Sec-WebSocket-Version: 13","Sec-WebSocket-Key: " + key,"",""]
        try write(Data(headers.joined(separator:"\r\n").utf8))
        let terminator = Data("\r\n\r\n".utf8)
        while buffer.range(of:terminator) == nil {
            guard buffer.count < 8192 else { throw Failure.disconnected }
            try readMore()
        }
        let header = consume((buffer.range(of:terminator)!.upperBound - buffer.startIndex))
        let lines = String(decoding:header,as:UTF8.self).components(separatedBy:"\r\n")
        // RFC 6455 §4.2.2 specifies this exact SHA-1 based upgrade field.
        let challenge = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
        let accept = Data(Insecure.SHA1.hash(data:challenge)).base64EncodedString()
        guard lines.first?.hasPrefix("HTTP/1.1 101 ") == true,
              lines.contains(where:{ $0.lowercased().replacingOccurrences(of:" ",with:"") == "upgrade:websocket" }),
              lines.contains(where:{ line in
            let pair = line.split(separator:":",maxSplits:1)
            return pair.count == 2 && pair[0].lowercased() == "sec-websocket-accept" &&
                pair[1].trimmingCharacters(in:.whitespaces) == accept
        }) else { throw Failure.disconnected }
    }

    private func sendJSON(_ value: [String:Any]) throws {
        try sendFrame(1,try JSONSerialization.data(withJSONObject:value))
    }

    private func sendFrame(_ opcode: UInt8, _ data: Data) throws {
        let n = data.count
        guard n < 65536 else { throw Failure.disconnected }
        var frame = Data([0x80 | opcode])
        if n < 126 { frame.append(0x80 | UInt8(n)) }
        else { frame.append(contentsOf:[0xfe,UInt8(n >> 8),UInt8(n & 255)]) }
        let mask = (0..<4).map { _ in UInt8.random(in:0...255) }
        frame.append(contentsOf:mask)
        for (i,b) in data.enumerated() { frame.append(b ^ mask[i % 4]) }
        try write(frame)
    }

    private func message() throws -> Data {
        var result = Data()
        var initial = true
        for _ in 0..<64 {
            let header = Array(try bytes(2))
            let opcode = header[0] & 15
            let final = header[0] & 128 != 0
            guard header[0] & 0x70 == 0, header[1] & 0x80 == 0 else { throw Failure.disconnected }
            var n = UInt64(header[1])
            if n >= 126 { n = try bytes(n == 126 ? 2 : 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } }
            guard n <= 262144 - UInt64(result.count) else { throw Failure.disconnected }
            let fragment = try bytes(Int(n))
            if opcode == 9 && final && n <= 125 { try sendFrame(10,fragment); continue }
            if opcode == 10 && final && n <= 125 { continue }
            guard opcode == (initial ? 1 : 0) else { throw Failure.disconnected }
            result.append(fragment)
            if final { return result }
            initial = false
        }
        throw Failure.disconnected
    }

    private func bytes(_ count: Int) throws -> Data {
        while buffer.count < count { try readMore() }
        return consume(count)
    }

    private func consume(_ count: Int) -> Data {
        let part = buffer.prefix(count)
        buffer.removeFirst(count)
        return part
    }

    private func readMore() throws {
        guard ProcessInfo.processInfo.systemUptime < end else { throw Failure.disconnected }
        var bytes = [UInt8](repeating:0,count:8192)
        let count = recv(fd,&bytes,bytes.count,0)
        guard count > 0 else { throw Failure.disconnected }
        buffer.append(bytes,count:count)
    }

    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { p in
            var offset = 0
            while offset < p.count {
                guard ProcessInfo.processInfo.systemUptime < end else { throw Failure.disconnected }
                let count = Darwin.send(fd,p.baseAddress!.advanced(by:offset),p.count-offset,0)
                guard count > 0 else { throw Failure.disconnected }
                offset += count
            }
        }
    }
}
