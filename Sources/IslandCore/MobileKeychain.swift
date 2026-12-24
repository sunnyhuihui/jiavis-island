import Foundation
import Security

/// Service and account are app-local. No access group, iCloud sync or exported defaults.
public enum MobileKeychain {
    private static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"app.jiavis.island.mobile.v1",
         kSecAttrAccount as String:"paired-peer",
         kSecAttrSynchronizable as String:false]
    }
    public static func save(_ value: Data) -> Bool {
        var attributes: [String:Any] = [kSecValueData as String:value]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #else
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let updated = SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if updated == errSecSuccess { return true }
        guard updated == errSecItemNotFound else { return false }
        return SecItemAdd(query.merging(attributes,uniquingKeysWith:{ a,_ in a }) as CFDictionary,nil) == errSecSuccess
    }
    public static func load() -> Data? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess else { return nil }
        return result as? Data
    }
    @discardableResult public static func clear() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
