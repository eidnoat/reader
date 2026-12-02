import Foundation

enum WebDavAction: Equatable {
    case save
    case test
    case sync
    case conflict
}

@MainActor
final class WebDavViewModel: ObservableObject {
    @Published var config = WebDavConfigDto(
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
        syncBooks: true,
        conflictPolicy: "silent"
    )
    @Published var loaded = false
    @Published var activeAction: WebDavAction? = nil
    @Published var toastMessage: String?
    @Published var conflicts: [ProgressConflictDto] = []

    var busy: Bool { activeAction != nil }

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
        runAction(.save, labelKey: "sync_label_save") {
            try await WebDavActions.saveConfig(self.config)
            return L10n.string("sync_saved")
        }
    }

    func testConnection() {
        runAction(.test, labelKey: "sync_label_test") {
            try await ReaderEngineHolder.shared.engine().testWebdavConnection(cfg: self.config)
            return L10n.string("sync_test_ok")
        }
    }

    func syncNow(onSynced: @escaping () -> Void = {}) {
        runAction(.sync, labelKey: "sync_label_sync", onSuccess: onSynced) {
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
        runAction(.conflict, labelKey: "sync_label_conflict", onSuccess: onResolved) {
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
        _ action: WebDavAction,
        labelKey: String,
        onSuccess: (() -> Void)? = nil,
        block: @escaping () async throws -> String
    ) {
        guard activeAction == nil else { return }
        activeAction = action
        Task {
            defer { self.activeAction = nil }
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
