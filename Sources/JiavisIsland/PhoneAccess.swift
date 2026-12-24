import CryptoKit
import Foundation

/// The paired phone and its companion share one revocable set of capabilities.
/// No task data, relay configuration or pairing secret goes into this record.
struct PhoneAccess: Codable, Equatable {
    var titles = false
    var messages = false
    var files = false
    var tasks = false
    var replies = false
    var control = false
    var shortcuts = false
    var completionAlerts = true
    var errorAlerts = true

    static let workbench = Self(titles:true,messages:true,files:true,tasks:true,
                                replies:true,control:true,shortcuts:true)
}

/// Authenticate preferences with a device-specific key. A missing or unrelated
/// record (including pre-0.9.2 installs) never upgrades an existing connection.
struct PhoneGrantStore {
    static let name = "phoneAccess.v1"
    private let defaults: UserDefaults
    private let signingKey: SymmetricKey

    init(key: Data, defaults: UserDefaults) {
        self.defaults = defaults
        signingKey = HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:key),
            info:Data("app.jiavis.island.local-grants.v1".utf8),outputByteCount:32)
    }

    func save(_ value: PhoneAccess) {
        guard let body = try? JSONEncoder().encode(value) else { clear(); return }
        let tag = HMAC<SHA256>.authenticationCode(for:body,using:signingKey)
        defaults.set(Data(tag) + body,forKey:Self.name)
    }

    func load() -> PhoneAccess? {
        guard let data = defaults.data(forKey:Self.name), (33...1024).contains(data.count) else { return nil }
        let body = data.dropFirst(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(data.prefix(32),authenticating:body,using:signingKey)
        else { return nil }
        return try? JSONDecoder().decode(PhoneAccess.self,from:body)
    }

    func clear() { defaults.removeObject(forKey:Self.name) }
}
