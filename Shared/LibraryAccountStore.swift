import Foundation
import Security

/// The signed-in account, in the keychain, for Siri to look titles up with before the page has started.
enum LibraryAccountStore {
    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "library-account", kSecAttrAccount: "current",
    ]

    static var current: LibraryAccount? {
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(LibraryAccount.self, from: data)
    }

    static func keep(_ account: LibraryAccount?) {
        guard account != current else { return }
        SecItemDelete(item as CFDictionary)
        guard let account, let data = try? JSONEncoder().encode(account) else { return }
        // Siri can ask with the phone locked, and it stays on this device.
        let added = item.merging([
            kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        let status = SecItemAdd(added as CFDictionary, nil)
        if status != errSecSuccess { AppLog.warn("siri", "the account wasn't kept: \(status)") }
    }
}
