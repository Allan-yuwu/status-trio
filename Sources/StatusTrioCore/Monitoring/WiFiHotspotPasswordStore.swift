import Foundation
import Security

/// Stores the Wi-Fi password of the designated personal hotspot in the
/// user's login Keychain, never in preferences or diagnostics.
///
/// The account is the same fingerprint used by `WakeWiFiSelection`, so a
/// display name is never written to the Keychain either.
enum WiFiHotspotPasswordStore {
    private static let service = "com.lingsmbp.StatusTrio.hotspot"

    private static func account(for name: String) -> String {
        WakeWiFiSelection.id(for: name)
    }

    private static func query(for name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: name)
        ]
    }

    static func password(for name: String) -> String? {
        var query = query(for: name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8),
              !password.isEmpty
        else { return nil }
        return password
    }

    /// Passing `nil` or an empty string removes the stored password.
    @discardableResult
    static func setPassword(_ password: String?, for name: String) -> Bool {
        let query = self.query(for: name)
        guard let password, !password.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(password.utf8)
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            return SecItemUpdate(
                query as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            ) == errSecSuccess
        }
        var add = query
        add[kSecValueData as String] = data
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
