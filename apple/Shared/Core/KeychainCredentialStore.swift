import Foundation
import Security

/// Keychain-backed credential store for cloud sync secrets (mirrors Android SecureCredentialStore).
final class KeychainCredentialStore {
    static let shared = KeychainCredentialStore()

    private let service = "com.eidnoat.reader.webdav"
    private let webdavAccount = "webdav_password"
    private let s3SecretAccount = "s3_secret_key"

    private init() {}

    func savePassword(_ password: String) {
        saveSecret(password, account: webdavAccount)
    }

    func loadPassword() -> String {
        loadSecret(account: webdavAccount)
    }

    func saveS3SecretKey(_ secretKey: String) {
        saveSecret(secretKey, account: s3SecretAccount)
    }

    func loadS3SecretKey() -> String {
        loadSecret(account: s3SecretAccount)
    }

    func clear() {
        clearSecret(account: webdavAccount)
        clearSecret(account: s3SecretAccount)
    }

    private func saveSecret(_ secret: String, account: String) {
        if secret.isEmpty {
            clearSecret(account: account)
            return
        }
        guard let data = secret.data(using: .utf8) else { return }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private func loadSecret(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let decoded = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return decoded
    }

    private func clearSecret(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
