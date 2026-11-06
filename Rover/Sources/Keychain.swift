import Foundation
import Security

/// API tokens, kept in the login Keychain on this Mac only. Never logged.
nonisolated enum Keychain {
    static let service = (Bundle.main.bundleIdentifier ?? "rover") + ".tokens"

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        delete(account)
        let status = SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable: false,
            kSecValueData: Data(value.utf8),
        ] as CFDictionary, nil)
        return status == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        var result: AnyObject?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
        ] as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func delete(_ account: String) {
        SecItemDelete([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ] as CFDictionary)
    }
}
