import Foundation
import Security

/// Keychain-backed credential store for cloud sync secrets (mirrors Android SecureCredentialStore).
final class KeychainCredentialStore {
    static let shared = KeychainCredentialStore()

    private let service = "com.eidnoat.reader.credentials"
    private let legacyService = "com.eidnoat.reader.webdav"
    /// Single Keychain item holding all cloud sync & translation secrets as one JSON object.
    private let credentialsAccount = "sync_credentials"
    // Legacy per-field items, migrated into `credentialsAccount` on first load.
    private let legacyTranslationSecretsAccount = "translation_secrets"
    private let legacyWebdavAccount = "webdav_password"
    private let legacyS3SecretAccount = "s3_secret_key"

    private struct Credentials: Codable {
        var webdavPassword: String = ""
        var s3SecretKey: String = ""
        var translationSecrets: TranslationSecretsData? = nil
    }

    private init() {}

    private func loadUnifiedBlob() -> Credentials? {
        let json = loadSecret(account: credentialsAccount)
        if !json.isEmpty,
           let data = json.data(using: .utf8),
           let creds = try? JSONDecoder().decode(Credentials.self, from: data) {
            return creds
        }
        // Migrate unified blob or legacy per-field items from legacyService ("com.eidnoat.reader.webdav").
        let legacyUnified = loadSecret(account: credentialsAccount, serviceOverride: legacyService)
        if !legacyUnified.isEmpty,
           let data = legacyUnified.data(using: .utf8),
           var creds = try? JSONDecoder().decode(Credentials.self, from: data) {
            if creds.translationSecrets == nil {
                let legTr = loadSecret(account: legacyTranslationSecretsAccount, serviceOverride: legacyService)
                if !legTr.isEmpty,
                   let trData = legTr.data(using: .utf8),
                   let tr = try? JSONDecoder().decode(TranslationSecretsData.self, from: trData) {
                    creds.translationSecrets = tr
                }
            }
            saveUnifiedBlob(creds)
            clearLegacyServiceItems()
            return creds
        }
        let legPwd = loadSecret(account: legacyWebdavAccount, serviceOverride: legacyService)
        let legS3 = loadSecret(account: legacyS3SecretAccount, serviceOverride: legacyService)
        let legTrJson = loadSecret(account: legacyTranslationSecretsAccount, serviceOverride: legacyService)
        let legTr = legTrJson.data(using: .utf8).flatMap { try? JSONDecoder().decode(TranslationSecretsData.self, from: $0) }
        if !legPwd.isEmpty || !legS3.isEmpty || legTr != nil {
            let migrated = Credentials(webdavPassword: legPwd, s3SecretKey: legS3, translationSecrets: legTr)
            saveUnifiedBlob(migrated)
            clearLegacyServiceItems()
            return migrated
        }
        return nil
    }

    private func clearLegacyServiceItems() {
        clearSecret(account: credentialsAccount, serviceOverride: legacyService)
        clearSecret(account: legacyTranslationSecretsAccount, serviceOverride: legacyService)
        clearSecret(account: legacyWebdavAccount, serviceOverride: legacyService)
        clearSecret(account: legacyS3SecretAccount, serviceOverride: legacyService)
    }

    private func saveUnifiedBlob(_ creds: Credentials) {
        let hasTranslation = creds.translationSecrets.map { !isEmptyTranslationSecrets($0) } ?? false
        if creds.webdavPassword.isEmpty && creds.s3SecretKey.isEmpty && !hasTranslation {
            clearSecret(account: credentialsAccount)
            return
        }
        var normalized = creds
        if !hasTranslation {
            normalized.translationSecrets = nil
        }
        guard let data = try? JSONEncoder().encode(normalized),
              let json = String(data: data, encoding: .utf8)
        else { return }
        saveSecret(json, account: credentialsAccount)
    }

    private func isEmptyTranslationSecrets(_ s: TranslationSecretsData) -> Bool {
        s.apiKey.isEmpty && s.extraHeaders.isEmpty && s.syncKeyB64.isEmpty && s.syncSaltB64.isEmpty
    }

    func loadCredentials() -> (password: String, s3SecretKey: String) {
        if let creds = loadUnifiedBlob() {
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
        var blob = loadUnifiedBlob() ?? Credentials()
        blob.webdavPassword = password
        blob.s3SecretKey = s3SecretKey
        saveUnifiedBlob(blob)
    }

    func clear() {
        clearSecret(account: legacyWebdavAccount)
        clearSecret(account: legacyS3SecretAccount)
        var blob = loadUnifiedBlob() ?? Credentials()
        blob.webdavPassword = ""
        blob.s3SecretKey = ""
        saveUnifiedBlob(blob)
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
        if let existing = loadUnifiedBlob()?.translationSecrets {
            return existing
        }
        // Migrate legacy separate translation_secrets Keychain item into unified JSON.
        let legacyJson = loadSecret(account: legacyTranslationSecretsAccount)
        guard !legacyJson.isEmpty,
              let data = legacyJson.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TranslationSecretsData.self, from: data)
        else {
            return TranslationSecretsData()
        }
        saveTranslationSecrets(decoded)
        clearSecret(account: legacyTranslationSecretsAccount)
        return decoded
    }

    func saveTranslationSecrets(_ secrets: TranslationSecretsData) {
        clearSecret(account: legacyTranslationSecretsAccount)
        var blob = loadUnifiedBlob() ?? Credentials()
        if blob.webdavPassword.isEmpty && blob.s3SecretKey.isEmpty {
            let legacyPwd = loadSecret(account: legacyWebdavAccount)
            let legacyS3 = loadSecret(account: legacyS3SecretAccount)
            if !legacyPwd.isEmpty || !legacyS3.isEmpty {
                blob.webdavPassword = legacyPwd
                blob.s3SecretKey = legacyS3
                clearSecret(account: legacyWebdavAccount)
                clearSecret(account: legacyS3SecretAccount)
            }
        }
        blob.translationSecrets = isEmptyTranslationSecrets(secrets) ? nil : secrets
        saveUnifiedBlob(blob)
    }

    func clearTranslationSecrets() {
        clearSecret(account: legacyTranslationSecretsAccount)
        guard var blob = loadUnifiedBlob() else { return }
        blob.translationSecrets = nil
        saveUnifiedBlob(blob)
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

    private func loadSecret(account: String, serviceOverride: String? = nil) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceOverride ?? service,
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

    private func clearSecret(account: String, serviceOverride: String? = nil) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceOverride ?? service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
