import Foundation
import Security

/// API tokens, in iCloud Keychain so connecting once covers the Mac and the iPhone
/// (end-to-end encrypted by iCloud). Shared through one access group with Rover's
/// widget and share extension. Never logged.
nonisolated enum Keychain {
    static let service = "rover.tokens"

    /// `$(AppIdentifierPrefix)…rover.shared`, from Info.plist, so it follows the team in Config.xcconfig.
    /// Nil in a build without the entitlement (tests), which keeps tokens in this app's own items.
    static let accessGroup: String? = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "RoverKeychainGroup") as? String,
              !group.isEmpty, !group.hasPrefix("$(") else { return nil }
        return group
    }()

    private static func query(_ account: String) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup] = accessGroup }
        return query
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        deleteSynced(account)
        var item = query(account)
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecAttrSynchronizable] = accessGroup != nil
        item[kSecValueData] = Data(value.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ account: String) -> String? {
        var lookup = query(account)
        lookup[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        lookup[kSecReturnData] = true
        var result: AnyObject?
        if SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            return String(decoding: data, as: UTF8.self)
        }
        return moveFromLoginKeychain(account)
    }

    static func delete(_ account: String) {
        deleteSynced(account)
        #if os(macOS)
        SecItemDelete(legacyQuery(account) as CFDictionary)
        #endif
    }

    private static func deleteSynced(_ account: String) {
        var item = query(account)
        item[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        SecItemDelete(item as CFDictionary)
    }

    #if os(macOS)
    /// Before iCloud sync, the Mac kept tokens in its login Keychain under the bundle ID.
    private static func legacyQuery(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: (Bundle.main.bundleIdentifier ?? "rover") + ".tokens",
         kSecAttrAccount: account]
    }
    #endif

    /// Copies a token from the Mac's login Keychain into iCloud Keychain, and removes the old
    /// copy only once the new one reads back.
    private static func moveFromLoginKeychain(_ account: String) -> String? {
        #if os(macOS)
        var lookup = legacyQuery(account)
        lookup[kSecReturnData] = true
        var result: AnyObject?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let token = String(decoding: data, as: UTF8.self)
        guard accessGroup != nil, set(token, for: account) else { return token }
        var check = query(account)
        check[kSecAttrSynchronizable] = kSecAttrSynchronizableAny
        check[kSecReturnData] = true
        var copied: AnyObject?
        if SecItemCopyMatching(check as CFDictionary, &copied) == errSecSuccess, (copied as? Data) == data {
            SecItemDelete(legacyQuery(account) as CFDictionary)
        }
        return token
        #else
        return nil
        #endif
    }
}
