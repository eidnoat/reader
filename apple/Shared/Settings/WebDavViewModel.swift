import Foundation

@MainActor
final class WebDavViewModel: ObservableObject {
    @Published var config = WebDavConfigDto(
        enabled: false,
        serverUrl: "",
        username: "",
        password: "",
        rootPath: "/",
        syncProgress: true,
        syncBookmarks: true,
        syncNotes: true,
        syncShelf: true,
        syncBooks: true,
        conflictPolicy: "silent"
    )
    @Published var loaded = false
    @Published var busy = false
    @Published var toastMessage: String?
    @Published var conflicts: [ProgressConflictDto] = []

    init() {
        Task {
            if let cfg = try? await WebDavActions.loadConfig() {
                self.config = cfg
            }
            self.loaded = true
        }
    }

    func updateAndPersistConfig(_ mutate: (inout WebDavConfigDto) -> Void) {
        mutate(&config)
        let snapshot = config
        Task {
            try? await WebDavActions.saveConfig(snapshot)
        }
    }

    func save() {
        runAction(labelKey: "sync_label_save") {
            try await WebDavActions.saveConfig(self.config)
            return L10n.string("sync_saved")
        }
    }

    func testConnection() {
        runAction(labelKey: "sync_label_test") {
            try await ReaderEngineHolder.shared.engine().testWebdavConnection(cfg: self.config)
            return L10n.string("sync_test_ok")
        }
    }

    func syncNow(onSynced: @escaping () -> Void = {}) {
        runAction(labelKey: "sync_label_sync", onSuccess: onSynced) {
            try await WebDavActions.saveConfig(self.config)
            let outcome = try await WebDavActions.syncNow()
            self.conflicts = outcome.conflicts
            var msg = L10n.format(
                "sync_done_fmt",
                Int(outcome.totalBooks),
                Int(outcome.booksAdded),
                Int(outcome.filesUploaded),
                Int(outcome.statesUploaded),
                Int(outcome.statesDownloaded)
            )
            if !outcome.failures.isEmpty {
                msg += L10n.format("sync_done_failures_fmt", outcome.failures.count)
            }
            return msg
        }
    }

    func resolveConflict(_ conflict: ProgressConflictDto, useRemote: Bool, onResolved: @escaping () -> Void = {}) {
        runAction(labelKey: "sync_label_conflict", onSuccess: onResolved) {
            try await ReaderEngineHolder.shared.engine().resolveSyncConflict(
                cfg: self.config,
                bookId: conflict.bookId,
                useRemote: useRemote
            )
            self.conflicts.removeAll { $0.bookId == conflict.bookId }
            return L10n.string(useRemote ? "sync_applied_cloud" : "sync_applied_local")
        }
    }

    private func runAction(
        labelKey: String,
        onSuccess: (() -> Void)? = nil,
        block: @escaping () async throws -> String
    ) {
        guard !busy else { return }
        busy = true
        Task {
            defer { self.busy = false }
            let label = L10n.string(labelKey)
            do {
                let message = try await block()
                self.toastMessage = message
                onSuccess?()
            } catch {
                self.toastMessage = L10n.format("sync_failed_fmt", label, error.localizedDescription)
            }
        }
    }
}
