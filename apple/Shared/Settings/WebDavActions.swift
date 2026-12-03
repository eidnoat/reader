import Foundation

private actor BackgroundSyncCoalescer {
    private var running = false
    private var pending = false
    private var callbacks: [@MainActor @Sendable () -> Void] = []

    func trigger(onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        pending = true
        if let onSynced {
            callbacks.append(onSynced)
        }
        guard !running else { return }
        running = true
        Task.detached(priority: .utility) {
            await self.drain()
        }
    }

    private func drain() async {
        defer { running = false }
        while pending {
            pending = false
            try? await Task.sleep(nanoseconds: 500_000_000)
            _ = await WebDavActions.syncIfEnabled()
        }
        let pendingCallbacks = callbacks
        callbacks.removeAll()
        if !pendingCallbacks.isEmpty {
            await MainActor.run {
                for cb in pendingCallbacks {
                    cb()
                }
            }
        }
    }
}

private actor ForegroundSyncGate {
    private var inFlight = false
    private var lastSyncUptime: TimeInterval? = nil

    func recordFullSyncCompleted() {
        lastSyncUptime = ProcessInfo.processInfo.systemUptime
    }

    func tryBegin(cooldown: TimeInterval) -> Bool {
        guard !inFlight else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastSyncUptime, now - last < cooldown {
            return false
        }
        inFlight = true
        return true
    }

    func end(recordCooldown: Bool) {
        inFlight = false
        if recordCooldown {
            lastSyncUptime = ProcessInfo.processInfo.systemUptime
        }
    }
}

/// Glue between the Rust WebDAV sync engine and the Keychain-backed credential store.
enum WebDavActions {
    static let foregroundSyncCooldown: TimeInterval = 45

    private static let coalescer = BackgroundSyncCoalescer()
    private static let foregroundGate = ForegroundSyncGate()

    static func isSyncConfigured(_ cfg: WebDavConfigDto) -> Bool {
        if cfg.backend == "s3" {
            return !cfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !cfg.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !cfg.s3AccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !cfg.s3SecretKey.isEmpty
        }
        return !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func syncTargetLabel(_ cfg: WebDavConfigDto) -> String {
        if cfg.backend == "s3" {
            let bucket = cfg.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = cfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            return bucket.isEmpty ? endpoint : "\(endpoint)/\(bucket)"
        }
        return cfg.serverUrl
    }

    static func loadConfig() async throws -> WebDavConfigDto {
        var cfg = try await ReaderEngineHolder.shared.engine().loadWebdavSettings()
        cfg.password = KeychainCredentialStore.shared.loadPassword()
        cfg.s3SecretKey = KeychainCredentialStore.shared.loadS3SecretKey()
        return cfg
    }

    static func saveConfig(_ cfg: WebDavConfigDto) async throws {
        KeychainCredentialStore.shared.savePassword(cfg.password)
        KeychainCredentialStore.shared.saveS3SecretKey(cfg.s3SecretKey)
        var sanitized = cfg
        sanitized.password = ""
        sanitized.s3SecretKey = ""
        try await ReaderEngineHolder.shared.engine().saveWebdavSettings(cfg: sanitized)
    }

    static func recordFullSyncCompleted() {
        Task {
            await foregroundGate.recordFullSyncCompleted()
        }
    }

    static func hasRemoteChanges(_ outcome: SyncOutcomeDto) -> Bool {
        outcome.booksAdded > 0
            || outcome.booksDeleted > 0
            || outcome.metadataUpdated > 0
            || outcome.statesDownloaded > 0
            || outcome.coversSynced > 0
    }

    static func syncNow() async throws -> SyncOutcomeDto {
        let cfg = try await loadConfig()
        let outcome = try await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
        await foregroundGate.recordFullSyncCompleted()
        return outcome
    }

    static func syncIfEnabled() async -> SyncOutcomeDto? {
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              isSyncConfigured(cfg)
        else { return nil }
        guard let outcome = try? await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg) else {
            return nil
        }
        await foregroundGate.recordFullSyncCompleted()
        return outcome
    }

    /// Lightweight single-book state sync (`books/<bookId>/state.json` only) on book open.
    static func syncBookStateIfEnabled(bookId: String) async -> SyncOutcomeDto? {
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              isSyncConfigured(cfg)
        else { return nil }
        return try? await ReaderEngineHolder.shared.engine().syncWebdavBookState(cfg: cfg, bookId: bookId)
    }

    /// Fire-and-forget lightweight single-book state sync for reader exit/backgrounding.
    static func triggerBookStateSync(bookId: String, onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        Task.detached(priority: .utility) {
            _ = await syncBookStateIfEnabled(bookId: bookId)
            if let onSynced {
                await MainActor.run {
                    onSynced()
                }
            }
        }
    }

    /// Cooldown-throttled full sync for cold launch & foreground resume (only called outside reading).
    static func triggerForegroundSyncIfNeeded(
        cooldown: TimeInterval = foregroundSyncCooldown,
        onRemoteChanges: (@MainActor @Sendable () -> Void)? = nil
    ) {
        Task.detached(priority: .utility) {
            guard await foregroundGate.tryBegin(cooldown: cooldown) else { return }
            guard let cfg = try? await loadConfig(),
                  cfg.enabled,
                  isSyncConfigured(cfg)
            else {
                await foregroundGate.end(recordCooldown: false)
                return
            }
            let outcome = try? await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
            await foregroundGate.end(recordCooldown: outcome != nil)
            if let outcome, hasRemoteChanges(outcome), let onRemoteChanges {
                await MainActor.run {
                    onRemoteChanges()
                }
            }
        }
    }

    static func isCloudSyncEnabled() async -> Bool {
        guard let cfg = try? await loadConfig() else { return false }
        return cfg.enabled && isSyncConfigured(cfg)
    }

    static func downloadBook(bookId: String) async throws -> BookSummaryDto {
        let cfg = try await loadConfig()
        return try await ReaderEngineHolder.shared.engine().downloadRemoteBook(cfg: cfg, bookId: bookId)
    }

    static func deleteRemoteBook(bookId: String) async throws {
        let cfg = try await loadConfig()
        guard cfg.enabled, isSyncConfigured(cfg) else {
            throw NSError(domain: "Reader.WebDAV", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cloud sync is not enabled"])
        }
        try await ReaderEngineHolder.shared.engine().deleteRemoteBook(cfg: cfg, bookId: bookId)
    }

    /// Debounced, coalesced background sync after local edits (progress, bookmarks, notes, shelf, covers).
    static func triggerBackgroundSync(onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        Task {
            await coalescer.trigger(onSynced: onSynced)
        }
    }
}
