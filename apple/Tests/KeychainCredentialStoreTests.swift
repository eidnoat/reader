import XCTest
@testable import Reader

final class KeychainCredentialStoreTests: XCTestCase {
    /// In-memory stand-in for the keychain so the merge/migration logic runs without prompts.
    private final class FakeBackend: AccountDataBackend {
        var items: [String: Data]
        private(set) var reads: [String] = []

        init(_ items: [String: Data] = [:]) {
            self.items = items
        }

        func read(account: String) -> Data? {
            reads.append(account)
            return items[account]
        }

        func write(_ data: Data, account: String) {
            items[account] = data
        }

        func delete(account: String) {
            items.removeValue(forKey: account)
        }

        func seed(_ value: String, account: String) {
            items[account] = Data(value.utf8)
        }
    }

    private func store(_ backend: FakeBackend) -> KeychainCredentialStore {
        KeychainCredentialStore(backend: backend)
    }

    // MARK: - Fresh install

    func testEmptyBackendLoadsEmptySecrets() {
        let backend = FakeBackend()
        XCTAssertEqual(store(backend).load(), KeychainCredentialStore.Secrets())
        XCTAssertTrue(backend.items.isEmpty, "Empty load must not create an entry")
    }

    func testSaveAndLoadRoundTrip() {
        let backend = FakeBackend()
        let secrets = KeychainCredentialStore.Secrets(password: "pw", s3SecretKey: "sk")
        store(backend).save(secrets)

        XCTAssertEqual(store(backend).load(), secrets)
    }

    // MARK: - Upgrade from legacy layout

    func testMigratesLegacyWebdavPasswordIntoCombinedEntry() {
        let backend = FakeBackend()
        backend.seed("old-password", account: KeychainCredentialStore.Account.legacyWebdav)

        let loaded = store(backend).load()

        XCTAssertEqual(loaded, KeychainCredentialStore.Secrets(password: "old-password", s3SecretKey: ""))
        XCTAssertNil(backend.items[KeychainCredentialStore.Account.legacyWebdav], "Legacy entry must be removed")
        XCTAssertNotNil(backend.items[KeychainCredentialStore.Account.combined])
    }

    func testMigratesLegacyS3SecretIntoCombinedEntry() {
        let backend = FakeBackend()
        backend.seed("old-s3", account: KeychainCredentialStore.Account.legacyS3Secret)

        let loaded = store(backend).load()

        XCTAssertEqual(loaded, KeychainCredentialStore.Secrets(password: "", s3SecretKey: "old-s3"))
        XCTAssertNil(backend.items[KeychainCredentialStore.Account.legacyS3Secret])
    }

    func testMigratesBothLegacyEntries() {
        let backend = FakeBackend()
        backend.seed("old-password", account: KeychainCredentialStore.Account.legacyWebdav)
        backend.seed("old-s3", account: KeychainCredentialStore.Account.legacyS3Secret)

        let loaded = store(backend).load()

        XCTAssertEqual(loaded, KeychainCredentialStore.Secrets(password: "old-password", s3SecretKey: "old-s3"))
        XCTAssertEqual(Set(backend.items.keys), [KeychainCredentialStore.Account.combined])
    }

    func testMigrationRunsOnlyOnFirstLoad() {
        let backend = FakeBackend()
        backend.seed("old-password", account: KeychainCredentialStore.Account.legacyWebdav)
        let sut = store(backend)

        _ = sut.load()
        backend.reads.removeAll()
        _ = sut.load()

        XCTAssertEqual(backend.reads, [KeychainCredentialStore.Account.combined],
                       "After migration a load must touch the combined entry only")
    }

    // MARK: - Corrupt / partial data

    func testCorruptCombinedEntryFallsBackToLegacyData() {
        let backend = FakeBackend()
        backend.seed("not json", account: KeychainCredentialStore.Account.combined)
        backend.seed("old-password", account: KeychainCredentialStore.Account.legacyWebdav)
        backend.seed("old-s3", account: KeychainCredentialStore.Account.legacyS3Secret)

        let loaded = store(backend).load()

        XCTAssertEqual(loaded, KeychainCredentialStore.Secrets(password: "old-password", s3SecretKey: "old-s3"))
    }

    func testCorruptCombinedEntryWithoutLegacyDataYieldsEmptySecrets() {
        let backend = FakeBackend()
        backend.seed("not json", account: KeychainCredentialStore.Account.combined)

        XCTAssertEqual(store(backend).load(), KeychainCredentialStore.Secrets())
    }

    // MARK: - Overwrite / clear

    func testSaveReplacesLegacyEntries() {
        let backend = FakeBackend()
        backend.seed("old-password", account: KeychainCredentialStore.Account.legacyWebdav)
        backend.seed("old-s3", account: KeychainCredentialStore.Account.legacyS3Secret)

        let fresh = KeychainCredentialStore.Secrets(password: "new", s3SecretKey: "new-s3")
        store(backend).save(fresh)

        XCTAssertEqual(Set(backend.items.keys), [KeychainCredentialStore.Account.combined])
        XCTAssertEqual(store(backend).load(), fresh)
    }

    func testSaveEmptySecretsClearsEverything() {
        let backend = FakeBackend()
        store(backend).save(KeychainCredentialStore.Secrets(password: "pw", s3SecretKey: "sk"))
        backend.seed("stale", account: KeychainCredentialStore.Account.legacyWebdav)

        store(backend).save(KeychainCredentialStore.Secrets())

        XCTAssertTrue(backend.items.isEmpty)
    }

    func testClearRemovesCombinedAndLegacyEntries() {
        let backend = FakeBackend()
        store(backend).save(KeychainCredentialStore.Secrets(password: "pw", s3SecretKey: "sk"))
        backend.seed("stale", account: KeychainCredentialStore.Account.legacyWebdav)

        store(backend).clear()

        XCTAssertTrue(backend.items.isEmpty)
    }
}
