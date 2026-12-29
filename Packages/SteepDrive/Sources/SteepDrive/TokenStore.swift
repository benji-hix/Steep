import Foundation
import Security

struct Tokens: Codable, Equatable, Sendable {
    var refresh: String
    var access: String
    var expires: Date
}

/// Where the sign-in is kept: the Keychain in the app, memory in tests.
public struct TokenStore: Sendable {
    var load: @Sendable () throws -> Tokens?
    /// Nil removes the sign-in.
    var save: @Sendable (Tokens?) throws -> Void

    struct KeychainError: Error { let status: OSStatus }

    /// Readable once the phone has been unlocked after a restart, so a sync in
    /// the background can use it, and never copied to another device.
    public static func keychain(service: String = "com.benji.Steep.drive") -> TokenStore {
        let item: @Sendable () -> [CFString: Any] = {
            [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "google"]
        }
        return TokenStore(
            load: {
                var query = item()
                query[kSecReturnData] = true
                var found: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &found)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess, let data = found as? Data else { throw KeychainError(status: status) }
                return try JSONDecoder().decode(Tokens.self, from: data)
            },
            save: { tokens in
                guard let tokens else {
                    let status = SecItemDelete(item() as CFDictionary)
                    guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
                    return
                }
                let values: [CFString: Any] = [
                    kSecValueData: try JSONEncoder().encode(tokens),
                    kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                ]
                var status = SecItemUpdate(item() as CFDictionary, values as CFDictionary)
                if status == errSecItemNotFound {
                    status = SecItemAdd(item().merging(values) { $1 } as CFDictionary, nil)
                }
                guard status == errSecSuccess else { throw KeychainError(status: status) }
            }
        )
    }
}
