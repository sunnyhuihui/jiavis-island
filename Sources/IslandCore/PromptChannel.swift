import Darwin
import CryptoKit
import Foundation

/// Local, one-shot, length-bounded messages. No TCP listener, spool file, polling timer or
/// executable supplied in a request. Both endpoints verify the user and the sibling executable.
public enum PromptChannel {
    private static let maxBytes = 64 * 1024

    static func path(_ root: URL) -> String {
        let direct = root.appendingPathComponent("Reply.sock").path
        if direct.utf8.count < 104 { return direct }
        let suffix = SHA256.hash(data:Data(direct.utf8)).prefix(12).map { String(format:"%02x",$0) }.joined()
        return FileManager.default.temporaryDirectory.appendingPathComponent("jiavis-\(suffix).sock").path
    }

    static func address(_ path: String, _ operation: (UnsafePointer<sockaddr>,socklen_t) -> Int32) -> Bool {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue:addr.sun_path) else { return false }
        let length = MemoryLayout<sockaddr_un>.size
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(length)
        withUnsafeMutableBytes(of:&addr.sun_path) { $0.copyBytes(from:bytes) }
        return withUnsafePointer(to:&addr) { p in
            p.withMemoryRebound(to:sockaddr.self,capacity:1) { operation($0,socklen_t(length)) == 0 }
        }
    }

    static func prepare(_ fd: Int32, timeout: Int) {
        _ = fcntl(fd,F_SETFD,FD_CLOEXEC)
        var value: Int32 = 1
        var sendTimeout = timeval(tv_sec:1,tv_usec:0)
        var receiveTimeout = timeval(tv_sec:timeout,tv_usec:0)
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&value,socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&sendTimeout,socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&receiveTimeout,socklen_t(MemoryLayout<timeval>.size))
    }

    private static func executable(_ pid: pid_t) -> URL? {
        var path = [CChar](repeating:0,count:4096)
        guard proc_pidpath(pid,&path,UInt32(path.count)) > 0 else { return nil }
        return URL(fileURLWithPath:String(cString:path)).resolvingSymlinksInPath()
    }

    static func trusted(_ fd: Int32, expected: URL) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0, pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(fd,&uid,&gid) == 0, uid == geteuid(),
              getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&length) == 0, pid > 0 else { return false }
        return executable(pid)?.path == expected.resolvingSymlinksInPath().path
    }

    static func send<T: Encodable>(_ message: T, to fd: Int32) -> Bool {
        guard var data = try? JSONEncoder().encode(message), data.count < maxBytes else { return false }
        data.append(10)
        return data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return false }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.send(fd,base.advanced(by:offset),buffer.count-offset,0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }

    static func read<T: Decodable>(_ type: T.Type, from fd: Int32, seconds: TimeInterval) -> T? {
        var data = Data()
        var buffer = [UInt8](repeating:0,count:8192)
        let end = Date().addingTimeInterval(seconds)
        while data.count < maxBytes && Date() < end {
            let count = recv(fd,&buffer,buffer.count,0)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            data.append(buffer,count:count)
            if data.last == 10 && data.count <= maxBytes { return try? JSONDecoder().decode(type,from:data) }
        }
        return nil
    }

    public static func exchange(_ request: AgentRequest, root: URL) -> AgentDecision? {
        guard let dir = executable(getpid())?.deletingLastPathComponent() else { return nil }
        let app = dir.lastPathComponent == "Helpers" ? dir.deletingLastPathComponent().appendingPathComponent("MacOS") : dir
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let timeout = request.step == nil ? Int(AgentRequest.lifetime) + 2 : 2
        prepare(fd,timeout:timeout)
        guard address(path(root),{ connect(fd,$0,$1) }), trusted(fd,expected:app.appendingPathComponent("jiavis-island")),
              send(request,to:fd), let reply = read(AgentDecision.self,from:fd,seconds:TimeInterval(timeout)),
              request.accepts(reply) else { return nil }
        return reply
    }
}

public final class PromptServer {
    private let queue = DispatchQueue(label:"app.jiavis.island.replies",qos:.userInitiated)
    private let root: URL
    private let helper: URL
    private let received: (AgentRequest) -> Void
    private let finished: (UUID) -> Void
    private var listener: DispatchSourceRead?
    private struct Connection {
        let fd: Int32
        let source: DispatchSourceRead
        let request: AgentRequest
    }
    private var active = [UUID:Connection]()
    private var reads = 0

    public init(root: URL, helper: URL, received: @escaping (AgentRequest) -> Void, finished: @escaping (UUID) -> Void) {
        self.root = root
        self.helper = helper.resolvingSymlinksInPath()
        self.received = received
        self.finished = finished
    }

    public func start() -> Bool {
        queue.sync {
            guard listener == nil, (try? LocalData.ensure(root)) != nil else { return false }
            let path = PromptChannel.path(root)
            var prior = stat()
            if lstat(path,&prior) == 0 {
                // Don't replace a file, a symlink or a socket owned by a live instance.
                guard prior.st_uid == geteuid(), prior.st_mode & S_IFMT == S_IFSOCK else { return false }
                let probe = socket(AF_UNIX,SOCK_STREAM,0)
                guard probe >= 0 else { return false }
                defer { close(probe) }
                guard !PromptChannel.address(path,{ connect(probe,$0,$1) }), errno == ECONNREFUSED,
                      unlink(path) == 0 else { return false }
            }
            let fd = socket(AF_UNIX,SOCK_STREAM,0)
            guard fd >= 0 else { return false }
            guard fcntl(fd,F_SETFL,O_NONBLOCK) == 0, fcntl(fd,F_SETFD,FD_CLOEXEC) == 0,
                  PromptChannel.address(path,{ Darwin.bind(fd,$0,$1) }) else { close(fd); return false }
            guard chmod(path,0o600) == 0, listen(fd,16) == 0 else { close(fd); unlink(path); return false }
            let source = DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
            source.setEventHandler { [weak self] in self?.acceptOne(fd) }
            source.setCancelHandler { close(fd) }
            listener = source
            source.resume()
            return true
        }
    }

    private func acceptOne(_ listenerFD: Int32) {
        let fd = accept(listenerFD,nil,nil)
        guard fd >= 0 else { return }
        guard active.count + reads < 32, fcntl(fd,F_SETFL,0) == 0, PromptChannel.trusted(fd,expected:helper) else {
            close(fd)
            return
        }
        PromptChannel.prepare(fd,timeout:2)
        reads += 1
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            let value = PromptChannel.read(AgentRequest.self,from:fd,seconds:2)
            queue.async { [self] in
                reads -= 1
                guard listener != nil, let value, value.deadline > Date(), active[value.id] == nil else { close(fd); return }
                watch(fd,request:value)
            }
        }
    }

    private func watch(_ fd: Int32, request: AgentRequest) {
        let id = request.id
        let source = DispatchSource.makeReadSource(fileDescriptor:fd,queue:queue)
        source.setEventHandler { [weak self] in self?.finish(id,nil) } // EOF or unexpected second message
        source.setCancelHandler { close(fd) }
        active[id] = Connection(fd:fd,source:source,request:request)
        source.resume()
        DispatchQueue.main.async { [received] in received(request) }
        if request.step == nil {
            queue.asyncAfter(deadline:.now() + max(0,request.deadline.timeIntervalSinceNow)) { [weak self] in
                self?.finish(id,nil)
            }
        }
    }

    public func respond(_ reply: AgentDecision, completion: @escaping (Bool) -> Void = { _ in }) {
        queue.async { [self] in
            let sent = finish(reply.id,reply)
            DispatchQueue.main.async { completion(sent) }
        }
    }

    @discardableResult private func finish(_ id: UUID, _ reply: AgentDecision?) -> Bool {
        guard let connection = active.removeValue(forKey:id) else { return false }
        let sent = reply.map { connection.request.accepts($0) && PromptChannel.send($0,to:connection.fd) } ?? false
        connection.source.cancel()
        DispatchQueue.main.async { [finished] in finished(id) }
        return sent
    }

    public func stop() {
        queue.sync {
            guard let listener else { return }
            listener.cancel()
            self.listener = nil
            unlink(PromptChannel.path(root))
            for id in Array(active.keys) { finish(id,nil) }
        }
    }
}
