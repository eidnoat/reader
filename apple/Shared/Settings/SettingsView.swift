import SwiftUI
import UniformTypeIdentifiers

struct SettingsRowIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.gradient)
            )
    }
}

private struct SettingsMainSnapshot {
    var ttsStats: TtsCacheStatsDto? = nil
    var translationStats: TranslationCacheStatsDto? = nil
    var translationConfig: TranslationConfigDto? = nil
    var translationApiKey: String = ""
    var webdav: WebDavConfigDto? = nil
    var defaultSettings: ViewSettingsState? = nil
}

private struct DefaultLayoutSnapshot {
    var settings: ViewSettingsState
}

private final class SettingsViewCache: @unchecked Sendable {
    static let shared = SettingsViewCache()
    private let lock = NSLock()
    private var _main: SettingsMainSnapshot? = nil
    private var _defaultLayout: DefaultLayoutSnapshot? = nil

    var main: SettingsMainSnapshot? {
        get { lock.withLock { _main } }
        set { lock.withLock { _main = newValue } }
    }

    var defaultLayout: DefaultLayoutSnapshot? {
        get { lock.withLock { _defaultLayout } }
        set { lock.withLock { _defaultLayout = newValue } }
    }
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var langManager = AppLanguageManager.shared
    var onLibraryChanged: () -> Void

    @State private var ttsStats: TtsCacheStatsDto?
    @State private var translationStats: TranslationCacheStatsDto?
    @State private var translationConfig: TranslationConfigDto?
    @State private var translationApiKey: String = ""
    @State private var webdav: WebDavConfigDto?
    @State private var defaultSettings: ViewSettingsState?
    @State private var statusMessage: String? = nil

    init(onLibraryChanged: @escaping () -> Void) {
        self.onLibraryChanged = onLibraryChanged
        let cached = SettingsViewCache.shared.main
        self._ttsStats = State(initialValue: cached?.ttsStats)
        self._translationStats = State(initialValue: cached?.translationStats)
        self._translationConfig = State(initialValue: cached?.translationConfig)
        self._translationApiKey = State(initialValue: cached?.translationApiKey ?? "")
        self._webdav = State(initialValue: cached?.webdav)
        self._defaultSettings = State(initialValue: cached?.defaultSettings)
    }

    var body: some View {
        Form {
            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            Section(L10n.string("settings_section_general")) {
                HStack(spacing: 12) {
                    SettingsRowIcon(systemName: "globe", color: .blue)
                    Picker(L10n.string("settings_language_title"), selection: $langManager.language) {
                        Text(L10n.string("settings_language_system")).tag(AppLanguage.system)
                        Text(L10n.string("settings_language_zh")).tag(AppLanguage.zhHans)
                        Text(L10n.string("settings_language_en")).tag(AppLanguage.en)
                    }
                    #if os(iOS)
                    .tint(.secondary)
                    #endif
                }

                NavigationLink {
                    DefaultReadingLayoutView()
                } label: {
                    let ds = defaultSettings ?? ViewSettingsState()
                    let flowLabel = L10n.string("settings_flow_paginated")
                    let resolved = resolveReaderPalette(ds, isSystemDark: colorScheme == .dark)
                    let themeLabel = BUILTIN_THEME_PRESETS.contains(where: { $0.id == resolved.id })
                        ? themePresetLabel(resolved.id)
                        : resolved.name
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "textformat.size", color: .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("settings_default_layout_title"))
                            Text(L10n.format("settings_default_layout_desc_fmt", themeLabel, Int(ds.fontSizeSp.rounded()), flowLabel))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.string("settings_cloud_sync_title")) {
                NavigationLink {
                    WebDavSyncView(onLibraryChanged: onLibraryChanged)
                } label: {
                    let isS3 = webdav?.backend == "s3"
                    let provider = L10n.string(isS3 ? "sync_provider_s3" : "sync_provider_webdav")
                    let hasTarget: Bool = {
                        guard let wd = webdav else { return false }
                        return isS3
                            ? !wd.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            : !wd.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }()
                    let summary: String = {
                        if let wd = webdav, wd.enabled, hasTarget {
                            return L10n.format("settings_cloud_sync_enabled_fmt", provider, WebDavActions.syncTargetLabel(wd), wd.rootPath)
                        } else if let wd = webdav, hasTarget {
                            return L10n.format("settings_cloud_sync_saved_fmt", provider, WebDavActions.syncTargetLabel(wd))
                        } else {
                            return L10n.string("settings_cloud_sync_unconfigured")
                        }
                    }()
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "icloud.fill", color: .cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("settings_cloud_sync_btn"))
                            Text(summary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.string("settings_translation_title")) {
                NavigationLink {
                    TranslationSettingsView()
                } label: {
                    let tr = translationConfig
                    let summary: String = {
                        if tr == nil || (tr!.baseUrl.isEmpty && tr!.syncState != "needsPassphraseUnlock") {
                            return L10n.string("settings_translation_unconfigured")
                        } else if tr!.syncState == "needsPassphraseUnlock" {
                            return L10n.string("settings_translation_needs_unlock")
                        } else if tr!.enabled && tr!.lastTestOk && tr!.syncState == "needsPassphraseSetup" {
                            return L10n.string("settings_translation_needs_passphrase")
                        } else if let tr, TranslationHelpers.isTranslationAvailable(tr, apiKey: translationApiKey) {
                            return L10n.format(
                                "settings_translation_enabled_fmt",
                                tr.model,
                                TranslationHelpers.targetLangDisplayName(tr.defaultTargetLang)
                            )
                        } else {
                            return L10n.string("settings_translation_saved_disabled")
                        }
                    }()
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "character.bubble.fill", color: .indigo)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("settings_translation_btn"))
                            Text(summary)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.string("settings_section_storage")) {
                HStack(spacing: 12) {
                    SettingsRowIcon(systemName: "waveform", color: .purple)
                    LabeledContent(L10n.string("settings_tts_cache_title")) {
                        Text(
                            ttsStats.map {
                                L10n.format("settings_tts_cache_stats_fmt", formatFileSize(Int64($0.totalBytes)), Int($0.entryCount))
                            } ?? L10n.string("settings_tts_cache_loading")
                        )
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }

                Button(role: .destructive) {
                    Task {
                        let removed = (try? await ReaderEngineHolder.shared.engine().clearTtsCache()) ?? 0
                        statusMessage = L10n.format("settings_tts_cache_cleared_fmt", Int(removed))
                        await reload()
                    }
                } label: {
                    Text(L10n.string("settings_tts_cache_clear"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled((ttsStats?.entryCount ?? 0) == 0)

                HStack(spacing: 12) {
                    SettingsRowIcon(systemName: "doc.text.magnifyingglass", color: .teal)
                    LabeledContent(L10n.string("settings_translation_cache_title")) {
                        Text(
                            translationStats.map {
                                L10n.format("settings_translation_cache_stats_fmt", formatFileSize(Int64($0.totalBytes)), Int($0.entryCount))
                            } ?? L10n.string("settings_translation_cache_loading")
                        )
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                }

                Button(role: .destructive) {
                    Task {
                        let removed = (try? await ReaderEngineHolder.shared.engine().clearTranslationCache()) ?? 0
                        statusMessage = L10n.format("settings_translation_cache_cleared_fmt", Int(removed))
                        await reload()
                    }
                } label: {
                    Text(L10n.string("settings_translation_cache_clear"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled((translationStats?.entryCount ?? 0) == 0)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(L10n.string("nav_settings"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .opaqueNavigationBar(grouped: true)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(L10n.string("nav_settings"))
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        #endif
        .task { await reload() }
        .task(id: statusMessage) {
            guard let current = statusMessage else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if statusMessage == current {
                withAnimation(.easeOut(duration: 0.2)) {
                    statusMessage = nil
                }
            }
        }
    }

    private func reload() async {
        let isTablet = ReaderEngineHolder.isTabletLike
        let loaded = await Task.detached(priority: .userInitiated) { () -> SettingsMainSnapshot? in
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return nil }
            let stats = try? await engine.getTtsCacheStats()
            let tStats = try? await engine.getTranslationCacheStats()
            let trCfg = try? await engine.translationLoadConfig()
            let trKey = KeychainCredentialStore.shared.loadTranslationSecrets().apiKey
            let wd = try? await WebDavActions.loadConfig()
            let ds: ViewSettingsState? = (try? engine.getViewSettingsJson(isTablet: isTablet, bookId: nil))
                .map { ViewSettingsState.fromJson($0) }
            return SettingsMainSnapshot(
                ttsStats: stats,
                translationStats: tStats,
                translationConfig: trCfg,
                translationApiKey: trKey,
                webdav: wd,
                defaultSettings: ds
            )
        }.value
        guard let loaded else { return }
        SettingsViewCache.shared.main = loaded
        ttsStats = loaded.ttsStats
        translationStats = loaded.translationStats
        translationConfig = loaded.translationConfig
        translationApiKey = loaded.translationApiKey
        webdav = loaded.webdav
        defaultSettings = loaded.defaultSettings
    }
}

struct DefaultReadingLayoutView: View {
    @Environment(\.colorScheme) private var colorScheme
    private let isTablet = ReaderEngineHolder.isTabletLike
    private var globalScope: String { isTablet ? "global:tablet" : "global:phone" }

    @State private var settings: ViewSettingsState
    @State private var toastMessage: String? = nil

    init() {
        let cached = SettingsViewCache.shared.defaultLayout
        let fallback = ReaderEngineHolder.isTabletLike
            ? ViewSettingsState.defaultForTablet()
            : ViewSettingsState()
        self._settings = State(initialValue: cached?.settings ?? fallback)
    }

    var body: some View {
        ViewSettingsEditor(
            settings: settings,
            isGlobalDefaultMode: true,
            isTablet: isTablet,
            isTxt: false,
            isPdf: false,
            showInlineHeader: false,
            onUpdateSettings: updateGlobal
        )
        .navigationTitle(L10n.string("default_reading_settings_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .opaqueNavigationBar(grouped: true)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(L10n.string("default_reading_settings_title"))
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        #endif
        .readerToast(message: $toastMessage, duration: 2.4, bottomPadding: 16)
        .task {
            let tablet = isTablet
            let loaded = await Task.detached(priority: .userInitiated) { () -> DefaultLayoutSnapshot? in
                guard let engine = try? ReaderEngineHolder.shared.engine() else { return nil }
                let parsed: ViewSettingsState = (try? engine.getViewSettingsJson(isTablet: tablet, bookId: nil))
                    .map { ViewSettingsState.fromJson($0) }
                    ?? (tablet ? ViewSettingsState.defaultForTablet() : ViewSettingsState())
                return DefaultLayoutSnapshot(settings: parsed)
            }.value
            guard let loaded else { return }
            SettingsViewCache.shared.defaultLayout = loaded
            settings = loaded.settings
        }
    }

    private func updateGlobal(_ transform: (inout ViewSettingsState) -> Void) {
        transform(&settings)
        SettingsViewCache.shared.defaultLayout = DefaultLayoutSnapshot(settings: settings)
        if var cachedMain = SettingsViewCache.shared.main {
            cachedMain.defaultSettings = settings
            SettingsViewCache.shared.main = cachedMain
        }
        let json = settings.toJson()
        let scope = globalScope
        Task.detached(priority: .utility) {
            try? ReaderEngineHolder.shared.engine().saveViewSettingsJson(scope: scope, json: json)
        }
    }
}
