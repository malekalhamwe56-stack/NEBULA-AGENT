// Added in this copy of Mobile Dive (Apache 2.0). See NOTICE.
import Foundation
import Security

/// The owner's own key for Anthropic's API. It stays in this phone's Keychain
/// and goes only to api.anthropic.com. A Claude plan can't be used here:
/// Anthropic keeps that sign-in for its own apps.
enum ClaudeVault {
    static let start = "sk-ant-"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MobileDive") + ".anthropic",
         kSecAttrAccount as String: "key"]
    }
    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix(start), key.utf8.count < 400 else { throw GlideError.account("That isn’t a Claude API key.") }
        let fields: [String: Any] = [kSecValueData as String: Data(key.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw GlideError.account("Unlock your phone to save the key.") }
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlideError.account("Couldn’t remove the saved key. Unlock your iPhone and try again.")
        }
    }
    static var saved: Bool { read() != nil }

    /// Asks for the list of models, which costs nothing.
    static func accepts(_ key: String) async throws -> Bool {
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: ClaudeWire.request("models?limit=1", key: key))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return true
        case 401, 403: return false
        default: throw GlideError("Claude is busy. Wait a minute and try again.")
        }
    }
}
