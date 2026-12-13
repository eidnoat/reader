import Foundation
import Security

/// Keychain-backed credential store for cloud sync secrets (mirrors Android SecureCredentialStore).
final class KeychainCredentialStore {
    static let shared = KeychainCredentialStore()

    private let service = "com.eidnoat.reader.webdav"
    /// Single Keychain item holding all cloud sync secrets as one JSON object.
    private let credentialsAccount = "sync_credentials"
    /// Separate Keychain item for translation secrets & derived sync key.
    private let translationSecretsAccount = "translation_secrets"
    // Legacy per-field items, migrated into `credentialsAccount` on first load.
    private let legacyWebdavAccount = "webdav_password"
    private let legacyS3SecretAccount = "s3_secret_key"

    private struct Credentials: Codable {
        var webdavPassword: String = ""
        var s3SecretKey: String = ""
    }

    private init() {}

    func loadCredentials() -> (password: String, s3SecretKey: String) {
        let json = loadSecret(account: credentialsAccount)
        if !json.isEmpty,
           let data = json.data(using: .utf8),
           let creds = try? JSONDecoder().decode(Credentials.self, from: data) {
            return (creds.webdavPassword, creds.s3SecretKey)
        }
        // Migrate legacy two-item layout.
        let legacy = Credentials(
            webdavPassword: loadSecret(account: legacyWebdavAccount),
            s3SecretKey: loadSecret(account: legacyS3SecretAccount)
        )
        if !legacy.webdavPassword.isEmpty || !legacy.s3SecretKey.isEmpty {
            saveCredentials(password: legacy.webdavPassword, s3SecretKey: legacy.s3SecretKey)
        }
        return (legacy.webdavPassword, legacy.s3SecretKey)
    }

    func saveCredentials(password: String, s3SecretKey: String) {
        clearSecret(account: legacyWebdavAccount)
        clearSecret(account: legacyS3SecretAccount)
        let creds = Credentials(webdavPassword: password, s3SecretKey: s3SecretKey)
        guard !(password.isEmpty && s3SecretKey.isEmpty),
              let data = try? JSONEncoder().encode(creds),
              let json = String(data: data, encoding: .utf8)
        else {
            clearSecret(account: credentialsAccount)
            return
        }
        saveSecret(json, account: credentialsAccount)
    }

    func clear() {
        clearSecret(account: credentialsAccount)
        clearSecret(account: legacyWebdavAccount)
        clearSecret(account: legacyS3SecretAccount)
    }

    struct TranslationHeaderSecret: Codable, Equatable {
        var name: String
        var value: String
    }

    struct TranslationSecretsData: Codable, Equatable {
        var apiKey: String = ""
        var extraHeaders: [TranslationHeaderSecret] = []
        var syncKeyB64: String = ""
        var syncSaltB64: String = ""
    }

    func loadTranslationSecrets() -> TranslationSecretsData {
        let json = loadSecret(account: translationSecretsAccount)
        guard !json.isEmpty,
              let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TranslationSecretsData.self, from: data)
        else {
            return TranslationSecretsData()
        }
        return decoded
    }

    func saveTranslationSecrets(_ secrets: TranslationSecretsData) {
        if secrets.apiKey.isEmpty
            && secrets.extraHeaders.isEmpty
            && secrets.syncKeyB64.isEmpty
            && secrets.syncSaltB64.isEmpty
        {
            clearSecret(account: translationSecretsAccount)
            return
        }
        guard let data = try? JSONEncoder().encode(secrets),
              let json = String(data: data, encoding: .utf8)
        else { return }
        saveSecret(json, account: translationSecretsAccount)
    }

    func clearTranslationSecrets() {
        clearSecret(account: translationSecretsAccount)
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
        if status != errSecSuccess {
            // Delete any stale item (including items whose ACL was bound to an earlier ad-hoc build)
            // before re-adding so the current binary owns the Keychain item.
            SecItemDelete(baseQuery as CFDictionary)
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                var fallbackQuery = baseQuery
                fallbackQuery[kSecValueData as String] = data
                SecItemAdd(fallbackQuery as CFDictionary, nil)
            }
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
