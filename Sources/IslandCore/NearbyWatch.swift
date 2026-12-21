import Foundation
import Security
import CryptoKit

/// Foreground-only connection. Pairing is deliberately short-lived and limited to one local IP.
public struct NearbyWatch: Codable, Sendable, Equatable {
    public static let port = 49731
    public static let wait: TimeInterval = 18
    public let address: String
    public let certificate: Data
    public let token: Data
    public let expires: Date

    public static func isPrivate(_ address: String) -> Bool {
        let parts = address.split(separator:".",omittingEmptySubsequences:false).compactMap { UInt8($0) }
        guard parts.count == 4, parts.map(String.init).joined(separator:".") == address else { return false }
        #if DEBUG
        if address == "127.0.0.1" { return true }
        #endif
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
            (parts[0] == 192 && parts[1] == 168)
    }

    /// Never authorizes a connection by itself. User must match this on the Mac before any data is returned.
    public static func comparison(certificate: Data, token: Data) -> String {
        let hash = SHA256.hash(data:certificate + token)
        let number = hash.prefix(6).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let digits = String(format:"%08d",Int(number % 100_000_000))
        return digits.prefix(4) + " " + digits.suffix(4)
    }
    public var comparison: String { Self.comparison(certificate:certificate,token:token) }

    public struct Request: Codable, Sendable {
        public let token: Data
        public let pairing: Bool
        public let choice: WristChoice?
        public let disconnect: Bool
        public let since: UUID?
        public init(token: Data, pairing: Bool = false, choice: WristChoice? = nil, disconnect: Bool = false, since: UUID? = nil) {
            self.since = since
            self.disconnect = disconnect
            self.token = token; self.pairing = pairing; self.choice = choice
        }
    }

    public struct Response: Codable, Sendable {
        public enum State: String, Codable, Sendable { case comparing, connected, disconnected }
        public let state: State
        public let events: [WristEvent]
        public let revision: UUID?
        public init(_ state: State, events: [WristEvent] = [], revision: UUID? = nil) {
            self.state = state; self.events = events; self.revision = revision
        }
    }

    private static func endpoint(_ address: String) throws -> URL {
        guard isPrivate(address), let url = URL(string:"https://\(address):\(port)/jarvis/v1")
        else { throw URLError(.badURL) }
        return url
    }

    /// Discover the leaf certificate by cancelling the first TLS challenge. No request body or account data.
    public static func pair(_ address: String) async throws -> Self {
        let url = try endpoint(address)
        let delegate = WatchTrust(host:address,pin:nil)
        let session = delegate.session()
        defer { session.invalidateAndCancel() }
        _ = try? await session.data(from:url)
        try Task.checkCancellation()
        guard let pin = delegate.leaf else { throw URLError(.cannotConnectToHost) }
        let secret = SymmetricKey(size:.bits256).withUnsafeBytes { Data($0) }
        let device = Self(address:address,certificate:pin,token:secret,expires:Date() + 8 * 3600)
        let response = try await device.fetch(pairing:true)
        guard response.state == .comparing else { throw URLError(.userAuthenticationRequired) }
        return device
    }

    public func fetch(pairing: Bool = false, choice: WristChoice? = nil, disconnect: Bool = false,
                      since: UUID? = nil) async throws -> Response {
        guard Date() < expires, token.count == 32, !certificate.isEmpty else { return Response(.disconnected) }
        var request = URLRequest(url:try Self.endpoint(address))
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(token:token,pairing:pairing,choice:choice,disconnect:disconnect,since:since))
        let session = WatchTrust(host:address,pin:certificate).session(extra:since == nil ? 0 : Self.wait)
        defer { session.invalidateAndCancel() }
        let (data, result) = try await session.data(for:request)
        guard (result as? HTTPURLResponse)?.statusCode == 200, data.count <= 64 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Response.self,from:data)
    }
}

private final class WatchTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private let pin: Data?
    private let lock = NSLock()
    private var found: Data?
    var leaf: Data? { lock.lock(); defer { lock.unlock() }; return found }
    init(host: String, pin: Data?) { self.host = host; self.pin = pin }

    func session(extra: TimeInterval = 0) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5 + extra
        config.timeoutIntervalForResource = 8 + extra
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration:config,delegate:self,delegateQueue:nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == host, space.port == NearbyWatch.port,
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let cert = chain.first
        else { completionHandler(.cancelAuthenticationChallenge,nil); return }
        let leaf = SecCertificateCopyData(cert) as Data
        if pin == nil {
            lock.lock(); found = leaf; lock.unlock()
        }
        guard let pin, pin == leaf else { completionHandler(.cancelAuthenticationChallenge,nil); return }
        completionHandler(.useCredential,URLCredential(trust:trust))
    }
}
