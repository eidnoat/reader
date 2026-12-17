import Foundation

enum WebDavAction: Equatable {
    case save
    case test
    case sync
    case disable
}

@MainActor
final class WebDavViewModel: ObservableObject {
    @Published var config = WebDavActions.emptyConfig()
    @Published var persistedConfig: WebDavConfigDto? = nil
    @Published var loaded = false
    @Published var activeAction: WebDavAction? = nil
    @Published var toastMessage: String?

    var busy: Bool { activeAction != nil }

    /// One predicate for Save, the status line and cleanup: S3 needs endpoint +
    /// access key + secret; WebDAV needs a server URL. Bucket is excluded
    /// because `effective_s3_bucket` falls back to "reader".
    var configComplete: Bool { WebDavActions.isSyncConfigured(config) }

    init() {
        Task {
            if let cfg = try? await WebDavActions.loadConfig() {
                self.config = cfg
                if cfg.enabled {
                    self.persistedConfig = cfg
                } else {
                    self.persistedConfig = nil
                }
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
        config = persistedConfig ?? WebDavActions.emptyConfig()
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        if enabled {
            config.enabled = true
        }
    }

    /// Turning sync off deletes the stored configuration and credentials, then
    /// resets the whole form (including the selected provider) to defaults.
    ///
    /// State only changes after the clear succeeds so a failed write cannot
    /// leave the screen claiming sync is off while the old config still syncs.
    func disableCloudSync() {
        runAction(.disable, labelKey: "sync_label_turn_off") {
            try await WebDavActions.clearConfig()
            self.config = WebDavActions.emptyConfig()
            self.persistedConfig = nil
            return L10n.string("sync_disabled")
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
            // Saving already succeeded; a sync/network failure must not be
            // reported as a failed save, or the user retries a stored config.
            let outcome: SyncOutcomeDto
            do {
                outcome = try await WebDavActions.syncNow()
            } catch {
                return L10n.format("sync_saved_sync_failed_fmt", error.localizedDescription)
            }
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
