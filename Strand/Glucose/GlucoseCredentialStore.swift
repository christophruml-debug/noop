import Foundation
import Security
import GlucoseKit

/// LibreLinkUp sign-in data in the Keychain. Readable while the iPhone is locked (after the first
/// unlock), and never part of a backup that could move to another device.
enum GlucoseCredentialStore {
    private static let service = "com.noop.glucose"

    static var credentials: LinkUpCredentials? {
        read(LinkUpCredentials.self, account: "credentials")
    }

    static var session: LinkUpSession? {
        read(LinkUpSession.self, account: "session")
    }

    @discardableResult
    static func save(_ credentials: LinkUpCredentials) -> Bool {
        write(credentials, account: "credentials")
    }

    static func save(session: LinkUpSession?) {
        if let session {
            write(session, account: "session")
        } else {
            SecItemDelete(query("session") as CFDictionary)
        }
    }

    static func clear() {
        SecItemDelete(query("credentials") as CFDictionary)
        SecItemDelete(query("session") as CFDictionary)
    }

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    private static func write<T: Encodable>(_ value: T, account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        SecItemDelete(query(account) as CFDictionary)
        var attributes = query(account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static func read<T: Decodable>(_ type: T.Type, account: String) -> T? {
        var search = query(account)
        search[kSecReturnData as String] = kCFBooleanTrue
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
