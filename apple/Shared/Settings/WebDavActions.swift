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
            _ = await WebDavActions.syncLibraryIfEnabled()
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

actor BookStateSyncCoalescer {
    private struct BookSlot {
        var running = false
        var pending = false
        var immediate = false
        var generation: UInt64 = 0
        var delayTask: Task<Void, Never>? = nil
        var callbacks: [@MainActor @Sendable () -> Void] = []
    }

    private let debounceNanoseconds: UInt64
    private let syncBook: @Sendable (String) async -> Void
    private var slots: [String: BookSlot] = [:]

    init(
        debounceNanoseconds: UInt64 = 500_000_000,
        syncBook: @escaping @Sendable (String) async -> Void
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.syncBook = syncBook
    }

    func trigger(
        bookId: String,
        debounced: Bool,
        onSynced: (@MainActor @Sendable () -> Void)? = nil
    ) {
        var slot = slots[bookId] ?? BookSlot()
        slot.pending = true
        if !debounced {
            slot.immediate = true
        }
        slot.generation &+= 1
        if let onSynced {
            slot.callbacks.append(onSynced)
        }
        slot.delayTask?.cancel()
        slot.delayTask = nil

        let shouldStart = !slot.running
        if shouldStart {
            slot.running = true
        }
        slots[bookId] = slot

        if shouldStart {
            Task.detached(priority: .utility) {
                await self.drain(bookId: bookId)
            }
        }
    }

    private func drain(bookId: String) async {
        while true {
            guard var slot = slots[bookId] else { return }
            if !slot.pending {
                let pendingCallbacks = slot.callbacks
                slots.removeValue(forKey: bookId)
                if !pendingCallbacks.isEmpty {
                    await MainActor.run {
                        for cb in pendingCallbacks {
                            cb()
                        }
                    }
                }
                return
            }

            let waitNs = slot.immediate ? 0 : debounceNanoseconds
            let sleepGen = slot.generation
            slot.pending = false
            slot.immediate = false

            if waitNs > 0 {
                let sleeper = Task<Void, Never> {
                    try? await Task.sleep(nanoseconds: waitNs)
                }
                slot.delayTask = sleeper
                slots[bookId] = slot
                await sleeper.value

                guard var afterWait = slots[bookId] else { return }
                if afterWait.generation == sleepGen {
                    afterWait.delayTask = nil
                    slots[bookId] = afterWait
                }
                if afterWait.pending {
                    continue
                }
            } else {
                slots[bookId] = slot
            }

            await syncBook(bookId)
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
    private static let bookStateCoalescer = BookStateSyncCoalescer { bookId in
        _ = await syncBookStateIfEnabled(bookId: bookId)
    }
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

    /// Lightweight library-only sync (index/metadata/covers/files, without per-book state scan).
    static func syncLibraryIfEnabled() async -> SyncOutcomeDto? {
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              isSyncConfigured(cfg)
        else { return nil }
        return try? await ReaderEngineHolder.shared.engine().syncWebdavLibrary(cfg: cfg)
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
        Task {
            await bookStateCoalescer.trigger(bookId: bookId, debounced: false, onSynced: onSynced)
        }
    }

    /// Debounced, coalesced single-book state sync after reader-local bookmark/highlight/note edits.
    static func triggerDebouncedBookStateSync(bookId: String, onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        Task {
            await bookStateCoalescer.trigger(bookId: bookId, debounced: true, onSynced: onSynced)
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

    /// Debounced, coalesced background sync after local edits (imports, covers, metadata).
    static func triggerBackgroundSync(onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        Task {
            await coalescer.trigger(onSynced: onSynced)
        }
    }
}
