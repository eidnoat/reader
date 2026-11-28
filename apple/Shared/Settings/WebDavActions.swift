import Foundation

/// Glue between the Rust WebDAV sync engine and the Keychain-backed credential store.
enum WebDavActions {
    private static let lock = NSLock()
    private static var syncRunning = false
    private static var syncPending = false

    static func loadConfig() async throws -> WebDavConfigDto {
        var cfg = try await ReaderEngineHolder.shared.engine().loadWebdavSettings()
        cfg.password = KeychainCredentialStore.shared.loadPassword()
        return cfg
    }

    static func saveConfig(_ cfg: WebDavConfigDto) async throws {
        KeychainCredentialStore.shared.savePassword(cfg.password)
        var sanitized = cfg
        sanitized.password = ""
        try await ReaderEngineHolder.shared.engine().saveWebdavSettings(cfg: sanitized)
    }

    static func syncNow() async throws -> SyncOutcomeDto {
        let cfg = try await loadConfig()
        return try await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
    }

    static func syncIfEnabled() async -> SyncOutcomeDto? {
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return try? await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
    }

    static func isCloudSyncEnabled() async -> Bool {
        guard let cfg = try? await loadConfig() else { return false }
        return cfg.enabled && !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func downloadBook(bookId: String) async throws -> BookSummaryDto {
        let cfg = try await loadConfig()
        return try await ReaderEngineHolder.shared.engine().downloadRemoteBook(cfg: cfg, bookId: bookId)
    }

    static func deleteRemoteBook(bookId: String) async throws {
        let cfg = try await loadConfig()
        guard cfg.enabled, !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "Reader.WebDAV", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cloud sync is not enabled"])
        }
        try await ReaderEngineHolder.shared.engine().deleteRemoteBook(cfg: cfg, bookId: bookId)
    }

    /// Debounced, coalesced background sync after local edits (progress, bookmarks, notes, shelf, covers).
    static func triggerBackgroundSync(onSynced: (() -> Void)? = nil) {
        lock.lock()
        syncPending = true
        if syncRunning {
            lock.unlock()
            return
        }
        syncRunning = true
        lock.unlock()

        Task.detached(priority: .utility) {
            defer {
                lock.lock()
                syncRunning = false
                lock.unlock()
            }
            while true {
                lock.lock()
                let pending = syncPending
                syncPending = false
                lock.unlock()
                if !pending { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                _ = await syncIfEnabled()
            }
            if let onSynced {
                await MainActor.run { onSynced() }
            }
        }
    }
}
