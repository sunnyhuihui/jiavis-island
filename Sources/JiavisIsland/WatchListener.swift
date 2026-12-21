import Foundation
import Network
import Security
import IslandCore

/// A single address, a single Watch and an ephemeral certificate. No service advertisement.
final class WatchListener {
    enum Failure: Error { case unavailable, identity }
    private let listener: NWListener
    private var clients = [ObjectIdentifier:NWConnection]()
    private var waiting = Set<ObjectIdentifier>()
    private(set) var certificate: Data
    var ready: () -> Void = {}
    var failed: () -> Void = {}
    var request: (NearbyWatch.Request, @escaping (NearbyWatch.Response) -> Void) -> Void = { _,send in
        send(.init(.disconnected))
    }

    static var supported: Bool {
        #if compiler(>=6.0)
        if #available(macOS 15, *) { return FileManager.default.isExecutableFile(atPath:"/usr/bin/openssl") }
        #endif
        return false
    }

    static var addresses: [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(first) }
        var result = [String]()
        for pointer in sequence(first:first,next:{ $0.pointee.ifa_next }) {
            let info = pointer.pointee
            guard String(cString:info.ifa_name).hasPrefix("en"), info.ifa_flags & UInt32(IFF_UP) != 0,
                  let addr = info.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
            var name = [CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(addr,socklen_t(addr.pointee.sa_len),&name,socklen_t(name.count),nil,0,NI_NUMERICHOST) == 0
            else { continue }
            let value = String(cString:name)
            if NearbyWatch.isPrivate(value) { result.append(value) }
        }
        return result
    }

    /// Generated off the main queue. No system trust settings or login keychain writes.
    private static func identity(for address: String) throws -> SecIdentity {
        #if compiler(>=6.0)
        guard #available(macOS 15, *), supported, NearbyWatch.isPrivate(address) else { throw Failure.unavailable }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jiavis-watch-" + UUID().uuidString)
        try LocalData.ensure(dir)
        defer { try? FileManager.default.removeItem(at:dir) }
        let password = UUID().uuidString
        func openssl(_ args: [String]) throws {
            let task = Process()
            task.executableURL = URL(fileURLWithPath:"/usr/bin/openssl")
            task.currentDirectoryURL = dir
            task.environment = ["HOME":dir.path, "PATH":"/usr/bin:/bin", "JIAVIS_P12":password]
            task.arguments = args
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw Failure.identity }
        }
        try openssl(["req","-new","-x509","-newkey","rsa:2048","-sha256","-passout","env:JIAVIS_P12","-days","1",
                     "-subj","/CN=Jarvis Nearby","-addext","subjectAltName=IP:" + address,
                     "-keyout","key.pem","-out","cert.pem"])
        try openssl(["pkcs12","-export","-in","cert.pem","-inkey","key.pem",
                     "-passin","env:JIAVIS_P12","-passout","env:JIAVIS_P12","-out","temporary.p12"])
        let data = try Data(contentsOf:dir.appendingPathComponent("temporary.p12"))
        var items: CFArray?
        let options: [String:Any] = [kSecImportExportPassphrase as String:password,kSecImportToMemoryOnly as String:true]
        guard SecPKCS12Import(data as CFData,options as CFDictionary,&items) == errSecSuccess,
              let result = (items as? [[String:Any]])?.first?[kSecImportItemIdentity as String],
              CFGetTypeID(result as CFTypeRef) == SecIdentityGetTypeID() else { throw Failure.identity }
        return result as! SecIdentity
        #else
        throw Failure.unavailable
        #endif
    }

    init(address: String) throws {
        let identity = try Self.identity(for:address)
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity,&cert) == errSecSuccess, let cert,
              let local = sec_identity_create(identity) else { throw Failure.identity }
        certificate = SecCertificateCopyData(cert) as Data
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions,local)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions,.TLSv12)
        let params = NWParameters(tls:tls)
        params.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(address),port:NWEndpoint.Port(rawValue:UInt16(NearbyWatch.port))!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using:params)
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.ready()
            case .failed, .waiting: self?.failed()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, self.clients.count < 6,
                  case .hostPort(.ipv4(let ip),_) = connection.endpoint,
                  NearbyWatch.isPrivate("\(ip)".components(separatedBy:"%")[0]) else { connection.cancel(); return }
            self.clients[ObjectIdentifier(connection)] = connection
            connection.stateUpdateHandler = { [weak self,weak connection] state in
                guard let connection else { return }
                switch state {
                case .failed, .cancelled: self?.close(connection)
                default: break
                }
            }
            connection.start(queue:.main)
            self.receive(connection,Data())
            DispatchQueue.main.asyncAfter(deadline:.now()+6) { [weak self,weak connection] in
                if let self, let connection, !self.waiting.contains(ObjectIdentifier(connection)) { self.close(connection) }
            }
        }
        listener.start(queue:.main)
    }

    func stop() {
        listener.cancel()
        for client in clients.values { client.cancel() }
        clients.removeAll()
        waiting.removeAll()
    }

    private func close(_ connection: NWConnection) {
        waiting.remove(ObjectIdentifier(connection))
        if clients.removeValue(forKey:ObjectIdentifier(connection)) != nil { connection.cancel() }
    }

    // One bounded POST per connection. No transfer coding, pipelining, paths, files or redirects.
    private func receive(_ connection: NWConnection, _ prefix: Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self,weak connection] data,_,ended,error in
            guard let self, let connection, self.clients[ObjectIdentifier(connection)] != nil else { return }
            guard let data, error == nil, prefix.count + data.count <= 8192 else { self.close(connection); return }
            let bytes = prefix + data
            guard let split = bytes.range(of:Data("\r\n\r\n".utf8)) else {
                if ended { self.close(connection) } else { self.receive(connection,bytes) }
                return
            }
            let lines = String(decoding:bytes[..<split.lowerBound],as:UTF8.self).lowercased().components(separatedBy:"\r\n")
            let length = lines.filter { $0.hasPrefix("content-length:") }
            guard lines.first == "post /jarvis/v1 http/1.1", length.count == 1,
                  !lines.contains(where:{ $0.hasPrefix("transfer-encoding:") }),
                  let amount = Int(length[0].dropFirst(15).trimmingCharacters(in:.whitespaces)),
                  (1...1024).contains(amount) else { self.close(connection); return }
            let body = bytes[split.upperBound...]
            if body.count < amount && !ended { self.receive(connection,bytes); return }
            guard body.count == amount, let message = try? JSONDecoder().decode(NearbyWatch.Request.self,from:body)
            else { self.close(connection); return }
            if message.since != nil {
                self.waiting.insert(ObjectIdentifier(connection))
                DispatchQueue.main.asyncAfter(deadline:.now()+NearbyWatch.wait+5) { [weak self,weak connection] in
                    if let connection { self?.close(connection) }
                }
            }
            self.request(message) { [weak self] response in
                guard let self, self.clients[ObjectIdentifier(connection)] != nil,
                      let payload = try? JSONEncoder().encode(response) else { return }
                let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
                connection.send(content:Data(header.utf8) + payload,completion:.contentProcessed { [weak self] _ in
                    self?.close(connection)
                })
            }
        }
    }
}
