import Foundation
#if os(iOS)
import UIKit
#endif

#if os(iOS)
@MainActor
final class IosBackgroundTaskToken {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        if id != .invalid {
            let current = id
            id = .invalid
            UIApplication.shared.endBackgroundTask(current)
        }
    }
}
#endif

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
    private let useBackgroundTask: Bool
    private let syncBook: @Sendable (String) async -> Void
    private var slots: [String: BookSlot] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        debounceNanoseconds: UInt64 = 500_000_000,
        useBackgroundTask: Bool = true,
        syncBook: @escaping @Sendable (String) async -> Void
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.useBackgroundTask = useBackgroundTask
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
            Task.detached {
                await self.drain(bookId: bookId)
            }
        }
    }

    var hasActiveSyncs: Bool {
        !slots.isEmpty
    }

    func waitUntilIdle() async {
        if slots.isEmpty { return }
        await withCheckedContinuation { continuation in
            if slots.isEmpty {
                continuation.resume()
            } else {
                idleWaiters.append(continuation)
            }
        }
    }

    private func notifyIdleIfEmpty() {
        guard slots.isEmpty, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for w in waiters {
            w.resume()
        }
    }

    private func drain(bookId: String) async {
        #if os(iOS)
        let bgToken: IosBackgroundTaskToken? = useBackgroundTask
            ? await MainActor.run { IosBackgroundTaskToken(name: "reader.bookStateSync") }
            : nil
        defer {
            if let bgToken {
                Task { @MainActor in
                    bgToken.end()
                }
            }
        }
        #endif
        while true {
            guard var slot = slots[bookId] else {
                notifyIdleIfEmpty()
                return
            }
            if !slot.pending {
                let pendingCallbacks = slot.callbacks
                slots.removeValue(forKey: bookId)
                notifyIdleIfEmpty()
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

                guard var afterWait = slots[bookId] else {
                    notifyIdleIfEmpty()
                    return
                }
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
    private var activeTask: Task<SyncOutcomeDto?, Error>? = nil
    private var lastSyncUptime: TimeInterval? = nil

    func recordFullSyncCompleted(partialFailure: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if partialFailure {
            let shortCooldown: TimeInterval = 10
            lastSyncUptime = now - max(0, WebDavActions.foregroundSyncCooldown - shortCooldown)
        } else {
            lastSyncUptime = now
        }
    }

    func runOrJoin(
        joinIfInFlight: Bool,
        cooldown: TimeInterval,
        operation: @escaping @Sendable () async throws -> SyncOutcomeDto?
    ) async throws -> (executed: Bool, outcome: SyncOutcomeDto?) {
        if let existing = activeTask {
            guard joinIfInFlight else { return (false, nil) }
            let outcome = try await existing.value
            return (true, outcome)
        }
        if cooldown > 0 {
            let now = ProcessInfo.processInfo.systemUptime
            if let last = lastSyncUptime, now - last < cooldown {
                return (false, nil)
            }
        }
        let task = Task<SyncOutcomeDto?, Error> {
            try await operation()
        }
        activeTask = task
        do {
            let outcome = try await task.value
            activeTask = nil
            if let outcome {
                recordFullSyncCompleted(partialFailure: !outcome.failures.isEmpty)
            }
            return (true, outcome)
        } catch {
            activeTask = nil
            throw error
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

    /// Off state for cloud sync: no stored configuration and no credentials.
    static func emptyConfig() -> WebDavConfigDto {
        WebDavConfigDto(
            enabled: false,
            backend: "webdav",
            serverUrl: "",
            username: "",
            password: "",
            rootPath: "/",
            s3Endpoint: "",
            s3Region: "auto",
            s3Bucket: "",
            s3AccessKey: "",
            s3SecretKey: "",
            s3PathStyle: true,
            syncProgress: true,
            syncBookmarks: true,
            syncNotes: true,
            syncShelf: true,
            syncVocabulary: true,
            syncBooks: true,
            conflictPolicy: "silent"
        )
    }

    static func effectiveS3Bucket(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "reader" : trimmed
    }

    static func isSyncConfigured(_ cfg: WebDavConfigDto) -> Bool {
        if cfg.backend == "s3" {
            return !cfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !cfg.s3AccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !cfg.s3SecretKey.isEmpty
        }
        return !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func syncTargetLabel(_ cfg: WebDavConfigDto) -> String {
        if cfg.backend == "s3" {
            let bucket = effectiveS3Bucket(cfg.s3Bucket)
            let endpoint = cfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            return endpoint.isEmpty ? bucket : "\(endpoint)/\(bucket)"
        }
        return cfg.serverUrl
    }

    static func loadConfig() async throws -> WebDavConfigDto {
        let cfg = try await ReaderEngineHolder.shared.engine().loadWebdavSettings()
        let hasWebDavAccount = !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !cfg.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasS3Account = !cfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !cfg.s3AccessKey.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty
        let creds = KeychainCredentialStore.shared.loadCredentials()
        var loaded = cfg
        loaded.password = hasWebDavAccount ? creds.password : ""
        loaded.s3SecretKey = hasS3Account ? creds.s3SecretKey : ""
        // Cloud sync has only two states: active (enabled + complete) or off.
        // Any legacy disabled/incomplete record is treated as off and cleaned up.
        guard loaded.enabled, isSyncConfigured(loaded) else {
            let hasStored = cfg.enabled || hasWebDavAccount || hasS3Account
                || !cfg.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || cfg.rootPath != "/" || cfg.backend != "webdav"
                || !creds.password.isEmpty || !creds.s3SecretKey.isEmpty
            if hasStored {
                KeychainCredentialStore.shared.clearSyncCredentials()
                try? await ReaderEngineHolder.shared.engine().clearWebdavSettings()
            }
            return emptyConfig()
        }
        return loaded
    }

    static func saveConfig(_ cfg: WebDavConfigDto) async throws {
        KeychainCredentialStore.shared.saveCredentials(password: cfg.password, s3SecretKey: cfg.s3SecretKey)
        var sanitized = cfg
        sanitized.password = ""
        sanitized.s3SecretKey = ""
        try await ReaderEngineHolder.shared.engine().saveWebdavSettings(cfg: sanitized)
    }

    /// Deletes the stored configuration and sync credentials (translation secrets stay).
    static func clearConfig() async throws {
        KeychainCredentialStore.shared.clearSyncCredentials()
        try await ReaderEngineHolder.shared.engine().clearWebdavSettings()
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

    private static func loadTranslationSyncParams() -> (TranslationSecretsDto, String?, String?) {
        let ts = KeychainCredentialStore.shared.loadTranslationSecrets()
        let dto = TranslationSecretsDto(
            apiKey: ts.apiKey,
            extraHeaders: ts.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
        )
        return (
            dto,
            ts.syncKeyB64.isEmpty ? nil : ts.syncKeyB64,
            ts.syncSaltB64.isEmpty ? nil : ts.syncSaltB64
        )
    }

    private static func handleTranslationSyncOutcome(_ outcome: SyncOutcomeDto) {
        if outcome.translationClearedFromRemote {
            KeychainCredentialStore.shared.clearTranslationSecrets()
            return
        }
        if let unlocked = outcome.translationUnlockedSecrets {
            KeychainCredentialStore.shared.saveTranslationSecrets(
                KeychainCredentialStore.TranslationSecretsData(
                    apiKey: unlocked.apiKey,
                    extraHeaders: unlocked.extraHeaders.map {
                        KeychainCredentialStore.TranslationHeaderSecret(name: $0.name, value: $0.value)
                    }
                )
            )
        }
    }

    static func syncNow() async throws -> SyncOutcomeDto {
        let (_, outcome) = try await foregroundGate.runOrJoin(joinIfInFlight: true, cooldown: 0) {
            let cfg = try await loadConfig()
            let (secrets, syncKey, syncSalt) = loadTranslationSyncParams()
            let res = try await ReaderEngineHolder.shared.engine().syncWebdavWithTranslation(
                cfg: cfg,
                secrets: secrets,
                syncKeyB64: syncKey,
                syncSaltB64: syncSalt
            )
            handleTranslationSyncOutcome(res)
            return res
        }
        guard let outcome else {
            throw NSError(domain: "Reader.WebDAV", code: 2, userInfo: [NSLocalizedDescriptionKey: "Sync returned no outcome"])
        }
        return outcome
    }

    static func runManualFullSync() async throws -> SyncOutcomeDto? {
        let (_, outcome) = try await foregroundGate.runOrJoin(joinIfInFlight: true, cooldown: 0) {
            let cfg = try await loadConfig()
            guard cfg.enabled, isSyncConfigured(cfg) else {
                return nil
            }
            let (secrets, syncKey, syncSalt) = loadTranslationSyncParams()
            let res = try await ReaderEngineHolder.shared.engine().syncWebdavWithTranslation(
                cfg: cfg,
                secrets: secrets,
                syncKeyB64: syncKey,
                syncSaltB64: syncSalt
            )
            handleTranslationSyncOutcome(res)
            return res
        }
        return outcome
    }

    static func syncIfEnabled() async -> SyncOutcomeDto? {
        let result = try? await foregroundGate.runOrJoin(joinIfInFlight: true, cooldown: 0) {
            guard let cfg = try? await loadConfig(),
                  cfg.enabled,
                  isSyncConfigured(cfg)
            else { return nil }
            let (secrets, syncKey, syncSalt) = loadTranslationSyncParams()
            guard let res = try? await ReaderEngineHolder.shared.engine().syncWebdavWithTranslation(
                cfg: cfg,
                secrets: secrets,
                syncKeyB64: syncKey,
                syncSaltB64: syncSalt
            ) else { return nil }
            handleTranslationSyncOutcome(res)
            return res
        }
        return result?.outcome
    }

    /// Lightweight library-only sync (index/metadata/covers/files, without per-book state scan).
    static func syncLibraryIfEnabled() async -> SyncOutcomeDto? {
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              isSyncConfigured(cfg)
        else { return nil }
        let (secrets, syncKey, syncSalt) = loadTranslationSyncParams()
        guard let res = try? await ReaderEngineHolder.shared.engine().syncWebdavLibraryWithTranslation(
            cfg: cfg,
            secrets: secrets,
            syncKeyB64: syncKey,
            syncSaltB64: syncSalt
        ) else { return nil }
        handleTranslationSyncOutcome(res)
        return res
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

    static func awaitPendingBookStateSyncs(timeoutSeconds: TimeInterval = 2.5) async {
        let hasActive = await bookStateCoalescer.hasActiveSyncs
        if !hasActive { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await bookStateCoalescer.waitUntilIdle()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeoutSeconds) * 1_000_000_000))
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Debounced, coalesced single-book state sync after reader-local bookmark/highlight/note edits.
    static func triggerDebouncedBookStateSync(bookId: String, onSynced: (@MainActor @Sendable () -> Void)? = nil) {
        Task {
            await bookStateCoalescer.trigger(bookId: bookId, debounced: true, onSynced: onSynced)
        }
    }

    /// Lightweight global vocabulary mastery status sync (`vocab_status.json` only).
    static func syncVocabStatusIfEnabled() async {
        // Vocabulary always syncs; the toggle is gone and the core forces the flag.
        guard let cfg = try? await loadConfig(),
              cfg.enabled,
              isSyncConfigured(cfg)
        else { return }
        _ = try? await ReaderEngineHolder.shared.engine().syncWebdavVocabStatus(cfg: cfg)
    }

    static func triggerVocabStatusSync() {
        Task {
            await syncVocabStatusIfEnabled()
        }
    }

    /// Cooldown-throttled full sync for cold launch & foreground resume (only called outside reading).
    static func triggerForegroundSyncIfNeeded(
        cooldown: TimeInterval = foregroundSyncCooldown,
        onRemoteChanges: (@MainActor @Sendable () -> Void)? = nil
    ) {
        Task.detached(priority: .utility) {
            let result = try? await foregroundGate.runOrJoin(joinIfInFlight: false, cooldown: cooldown) {
                guard let cfg = try? await loadConfig(),
                      cfg.enabled,
                      isSyncConfigured(cfg)
                else { return nil }
                let (secrets, syncKey, syncSalt) = loadTranslationSyncParams()
                guard let res = try? await ReaderEngineHolder.shared.engine().syncWebdavWithTranslation(
                    cfg: cfg,
                    secrets: secrets,
                    syncKeyB64: syncKey,
                    syncSaltB64: syncSalt
                ) else { return nil }
                handleTranslationSyncOutcome(res)
                return res
            }
            if let outcome = result?.outcome, hasRemoteChanges(outcome), let onRemoteChanges {
                await MainActor.run {
                    onRemoteChanges()
                }
            }
        }
    }

    static func isCloudSyncEnabled() async -> Bool {
        // loadConfig merges the Keychain secret before checking completeness;
        // loadWebdavSettings alone has the secret field stripped, which made S3
        // look unconfigured here.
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
