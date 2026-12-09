import Foundation
import Security

/// Keychain-backed credential store for cloud sync secrets (mirrors Android SecureCredentialStore).
///
/// All secrets live in a single keychain item so that reading them requires one
/// access-control prompt instead of one per secret.
final class KeychainCredentialStore {
    static let shared = KeychainCredentialStore()

    struct Secrets: Codable, Equatable {
        var password: String
        var s3SecretKey: String

        init(password: String = "", s3SecretKey: String = "") {
            self.password = password
            self.s3SecretKey = s3SecretKey
        }
    }

    enum Account {
        static let combined = "credentials"
        // Legacy single-secret accounts, kept for one-time migration.
        static let legacyWebdav = "webdav_password"
        static let legacyS3Secret = "s3_secret_key"
    }

    private let backend: AccountDataBackend

    convenience init() {
        self.init(backend: KeychainAccountDataBackend(service: "com.eidnoat.reader.webdav"))
    }

    init(backend: AccountDataBackend) {
        self.backend = backend
    }

    func load() -> Secrets {
        if let data = backend.read(account: Account.combined),
           let decoded = try? JSONDecoder().decode(Secrets.self, from: data) {
            return decoded
        }
        return migrateLegacySecrets()
    }

    func save(_ secrets: Secrets) {
        if secrets == Secrets() {
            clear()
            return
        }
        guard let data = try? JSONEncoder().encode(secrets) else { return }
        backend.write(data, account: Account.combined)
        backend.delete(account: Account.legacyWebdav)
        backend.delete(account: Account.legacyS3Secret)
    }

    func clear() {
        backend.delete(account: Account.combined)
        backend.delete(account: Account.legacyWebdav)
        backend.delete(account: Account.legacyS3Secret)
    }

    /// Reads the pre-merge items once, folds them into the combined item, then removes them.
    private func migrateLegacySecrets() -> Secrets {
        let legacy = Secrets(
            password: backend.read(account: Account.legacyWebdav).map { String(decoding: $0, as: UTF8.self) } ?? "",
            s3SecretKey: backend.read(account: Account.legacyS3Secret).map { String(decoding: $0, as: UTF8.self) } ?? ""
        )
        guard legacy != Secrets() else { return Secrets() }
        save(legacy)
        return legacy
    }
}

/// Minimal storage surface the credential store needs, so migration logic can be unit-tested.
protocol AccountDataBackend {
    func read(account: String) -> Data?
    func write(_ data: Data, account: String)
    func delete(account: String)
}

/// Production backend backed by the login keychain.
final class KeychainAccountDataBackend: AccountDataBackend {
    private let service: String

    init(service: String) {
        self.service = service
    }

    func read(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    func write(_ data: Data, account: String) {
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

    func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
