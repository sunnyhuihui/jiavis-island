import Foundation
import CFNetwork
import Network
import Security

/// Private deployments have no public hostname. Keep ATS intact for URLSession.
/// Use Network.framework with a single paired CA, Apple's SSL hostname & date
/// validation, TLS 1.3, and no redirects or system trust-store changes.
final class RelayTLS: @unchecked Sendable {
    private let queue = DispatchQueue(label:"app.jiavis.island.pinned")
    private let host: String
    private let port: NWEndpoint.Port
    private let anchor: Data
    private var idle: NWConnection?

    init(_ endpoint: URL, anchor: Data) throws {
        guard let host = endpoint.host, let number = UInt16(exactly:endpoint.port ?? 443),
              number > 0, let port = NWEndpoint.Port(rawValue:number), endpoint.scheme == "https" else {
            throw RelayFailure.invalid
        }
        self.host = host
        self.port = port
        self.anchor = anchor
    }

    deinit { idle?.cancel() }

    private func connect() -> NWConnection {
        if let cached = idle {
            idle = nil
            if case .ready = cached.state { return cached }
            cached.cancel()
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv13)
        sec_protocol_options_add_tls_application_protocol(options,"http/1.1")
        sec_protocol_options_set_verify_block(options,{ [host,anchor] _, chain, accept in
            let trust = sec_trust_copy_ref(chain).takeRetainedValue()
            guard let ca = SecCertificateCreateWithData(nil,anchor as CFData),
                  SecTrustSetAnchorCertificates(trust,[ca] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust,true) == errSecSuccess,
                  SecTrustSetPolicies(trust,SecPolicyCreateSSL(true,host as CFString)) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(trust,false) == errSecSuccess else { accept(false); return }
            accept(SecTrustEvaluateWithError(trust,nil))
        },queue)
        let connection = NWConnection(host:NWEndpoint.Host(host),port:port,using:NWParameters(tls:tls))
        connection.start(queue:queue)
        return connection
    }

    func perform(_ request: URLRequest) async throws -> (Data,Int,String?) {
        guard let url = request.url, let method = request.httpMethod, url.host == host,
              url.port ?? 443 == port.rawValue, url.scheme == "https" else { throw RelayFailure.invalid }
        // HTTP/1.0 requests let the edge frame large responses by EOF (never chunked).
        // Responses with an explicit length reuse the connection on the normal polling path.
        let message = CFHTTPMessageCreateRequest(nil,method as CFString,url as CFURL,kCFHTTPVersion1_0).takeRetainedValue()
        for (key,value) in request.allHTTPHeaderFields ?? [:] {
            CFHTTPMessageSetHeaderFieldValue(message,key as CFString,value as CFString)
        }
        CFHTTPMessageSetHeaderFieldValue(message,"Host" as CFString,host as CFString)
        CFHTTPMessageSetHeaderFieldValue(message,"Connection" as CFString,"keep-alive" as CFString)
        if let body = request.httpBody {
            CFHTTPMessageSetBody(message,body as CFData)
            CFHTTPMessageSetHeaderFieldValue(message,"Content-Length" as CFString,String(body.count) as CFString)
        }
        guard let data = CFHTTPMessageCopySerializedMessage(message)?.takeRetainedValue() as Data? else { throw RelayFailure.invalid }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let transfer = Exchange(self.connect()) { result, reusable in
                    if let reusable {
                        self.idle?.cancel()
                        self.idle = reusable
                    }
                    continuation.resume(with:result)
                }
                self.queue.asyncAfter(deadline:.now()+10) { [weak transfer] in transfer?.fail() }
                transfer.send(data)
            }
        }
    }

    /// Each exchange owns its connection until a complete, bounded reply is
    /// received. Never automatically replay a post after a disconnect.
    private final class Exchange: @unchecked Sendable {
        typealias Complete = (Result<(Data,Int,String?),Error>,NWConnection?) -> Void
        let connection: NWConnection
        var complete: Complete?
        var bytes = Data()
        let response = CFHTTPMessageCreateEmpty(nil,false).takeRetainedValue()
        init(_ connection: NWConnection, _ complete: @escaping Complete) {
            self.connection = connection
            self.complete = complete
        }

        func send(_ data: Data) {
            connection.send(content:data,completion:.contentProcessed { error in
                if error == nil { self.receive() } else { self.fail() }
            })
        }

        func fail() {
            guard let complete else { return }
            self.complete = nil
            connection.cancel()
            complete(.failure(RelayFailure.unavailable),nil)
        }

        func header(_ name: String) -> String? {
            CFHTTPMessageCopyHeaderFieldValue(response,name as CFString)?.takeRetainedValue() as String?
        }

        func receive() {
            guard complete != nil else { return }
            connection.receive(minimumIncompleteLength:1,maximumLength:64*1024) { data,_,end,error in
                guard self.complete != nil else { return }
                if let data { self.bytes.append(data) }
                guard error == nil, self.bytes.count < 320000 else { self.fail(); return }
                self.parse(end)
            }
        }

        func parse(_ end: Bool) {
            if !CFHTTPMessageIsHeaderComplete(response) {
                guard let boundary = bytes.range(of:Data("\r\n\r\n".utf8)) else {
                    if end || bytes.count > 16384 { fail() } else { receive() }
                    return
                }
                let count = bytes.distance(from:bytes.startIndex,to:boundary.upperBound)
                guard count <= 16384, bytes.withUnsafeBytes({ raw in
                    CFHTTPMessageAppendBytes(response,raw.bindMemory(to:UInt8.self).baseAddress!,count)
                }), CFHTTPMessageIsHeaderComplete(response), header("Transfer-Encoding") == nil else { fail(); return }
                bytes.removeFirst(count)
            }
            let status = CFHTTPMessageGetResponseStatusCode(response)
            let length = status == 304 ? 0 : header("Content-Length").flatMap { Int($0) }
            if let length {
                guard length >= bytes.count, length <= 300000 else { fail(); return }
                if length != bytes.count {
                    if end { fail() } else { receive() }
                    return
                }
            } else if !end { receive(); return }
            let reuse = !end && length != nil && header("Connection")?.lowercased() == "keep-alive"
            if !reuse { connection.cancel() }
            let done = complete
            complete = nil
            done?(.success((Data(bytes),status,header("ETag"))),reuse ? connection : nil)
        }
    }
}
