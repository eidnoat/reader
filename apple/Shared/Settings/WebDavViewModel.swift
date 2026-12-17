import Foundation

enum WebDavAction: Equatable {
    case save
    case test
    case sync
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
        syncVocabulary: true,
        syncBooks: true,
        conflictPolicy: "silent"
    )
    @Published var persistedConfig: WebDavConfigDto? = nil
    @Published var loaded = false
    @Published var activeAction: WebDavAction? = nil
    @Published var toastMessage: String?

    var busy: Bool { activeAction != nil }

    /// True when every field the chosen backend cannot default is filled.
    ///
    /// Mirrors the browser settings page: Bucket is excluded because
    /// `reader_model::sync::effective_s3_bucket` falls back to "reader", and the
    /// WebDAV backend needs a server URL instead of an endpoint and keys.
    var configComplete: Bool { Self.isComplete(config) }

    /// The same test applied to an already-persisted configuration, so the status
    /// line and the Save button can never disagree.
    static func isComplete(_ cfg: WebDavConfigDto) -> Bool {
        func filled(_ value: String?) -> Bool {
            !(value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if cfg.backend == "s3" {
            return filled(cfg.s3Endpoint) && filled(cfg.s3AccessKey) && filled(cfg.s3SecretKey)
        }
        return filled(cfg.serverUrl)
    }

    init() {
        Task {
            if let cfg = try? await WebDavActions.loadConfig() {
                self.config = cfg
                self.persistedConfig = cfg
            }
            self.loaded = true
        }
    }

    /// Reverts unsaved edits to the last persisted configuration.
    ///
    /// The macOS settings screen hosts this view in a TabView, so its
    /// `@StateObject` outlives a visit: without this, a half-edited form came
    /// back on the next visit looking like stored configuration. iOS pushes the
    /// view and reloads anyway; making it explicit keeps both platforms the same.
    func reloadFromPersisted() {
        if let persisted = persistedConfig {
            config = persisted
        }
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        if enabled {
            config.enabled = true
            return
        }
        config.enabled = false
        if var persisted = persistedConfig, persisted.enabled {
            persisted.enabled = false
            persistedConfig = persisted
            Task {
                try? await WebDavActions.saveConfig(persisted)
            }
        }
    }

    func updateAndPersistConfig(_ mutate: (inout WebDavConfigDto) -> Void) {
        mutate(&config)
        let snapshot = config
        Task {
            try? await WebDavActions.saveConfig(snapshot)
        }
    }

    func save(onSynced: @escaping () -> Void = {}) {
        runAction(.save, labelKey: "sync_label_save", onSuccess: onSynced) {
            var draft = self.config
            draft.enabled = true
            try await ReaderEngineHolder.shared.engine().testWebdavConnection(cfg: draft)
            try await WebDavActions.saveConfig(draft)
            self.config = draft
            self.persistedConfig = draft
            let outcome = try await WebDavActions.syncNow()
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
