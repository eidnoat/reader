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
    var fonts: [CustomAssetDto] = []
    var textures: [CustomAssetDto] = []
    var webdav: WebDavConfigDto? = nil
    var defaultSettings: ViewSettingsState? = nil
}

private struct DefaultLayoutSnapshot {
    var settings: ViewSettingsState
    var customFonts: [CustomAssetDto] = []
    var customTextures: [CustomAssetDto] = []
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
    @State private var fonts: [CustomAssetDto]
    @State private var textures: [CustomAssetDto]
    @State private var webdav: WebDavConfigDto?
    @State private var defaultSettings: ViewSettingsState?
    @State private var statusMessage: String? = nil

    init(onLibraryChanged: @escaping () -> Void) {
        self.onLibraryChanged = onLibraryChanged
        let cached = SettingsViewCache.shared.main
        self._ttsStats = State(initialValue: cached?.ttsStats)
        self._fonts = State(initialValue: cached?.fonts ?? [])
        self._textures = State(initialValue: cached?.textures ?? [])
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
            }

            Section(L10n.string("settings_custom_assets_title")) {
                if fonts.isEmpty && textures.isEmpty {
                    Text(L10n.string("settings_custom_assets_empty"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(fonts + textures, id: \.assetId) { asset in
                        HStack(spacing: 12) {
                            SettingsRowIcon(
                                systemName: asset.kind == "font" ? "textformat" : "photo",
                                color: asset.kind == "font" ? .indigo : .teal
                            )
                            let tag = L10n.string(asset.kind == "font" ? "settings_asset_font_tag" : "settings_asset_texture_tag")
                            Text("[\(tag)] \(asset.name)")
                                .font(.subheadline)
                            Spacer()
                            Button(role: .destructive) {
                                Task {
                                    try? await ReaderEngineHolder.shared.engine().deleteCustomAsset(assetId: asset.assetId)
                                    statusMessage = L10n.format("settings_asset_deleted_fmt", asset.name)
                                    await reload()
                                }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(L10n.string("nav_settings"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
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
            let f = (try? await engine.listCustomAssets(kind: "font")) ?? []
            let t = (try? await engine.listCustomAssets(kind: "texture")) ?? []
            let wd = try? await WebDavActions.loadConfig()
            let ds: ViewSettingsState? = (try? engine.getViewSettingsJson(isTablet: isTablet, bookId: nil))
                .map { ViewSettingsState.fromJson($0) }
            return SettingsMainSnapshot(ttsStats: stats, fonts: f, textures: t, webdav: wd, defaultSettings: ds)
        }.value
        guard let loaded else { return }
        SettingsViewCache.shared.main = loaded
        ttsStats = loaded.ttsStats
        fonts = loaded.fonts
        textures = loaded.textures
        webdav = loaded.webdav
        defaultSettings = loaded.defaultSettings
    }
}

struct DefaultReadingLayoutView: View {
    @Environment(\.colorScheme) private var colorScheme
    private let isTablet = ReaderEngineHolder.isTabletLike
    private var globalScope: String { isTablet ? "global:tablet" : "global:phone" }

    @State private var settings: ViewSettingsState
    @State private var customFonts: [CustomAssetDto]
    @State private var customTextures: [CustomAssetDto]
    @State private var toastMessage: String? = nil

    init() {
        let cached = SettingsViewCache.shared.defaultLayout
        let fallback = ReaderEngineHolder.isTabletLike
            ? ViewSettingsState.defaultForTablet()
            : ViewSettingsState()
        self._settings = State(initialValue: cached?.settings ?? fallback)
        self._customFonts = State(initialValue: cached?.customFonts ?? [])
        self._customTextures = State(initialValue: cached?.customTextures ?? [])
    }

    var body: some View {
        ViewSettingsEditor(
            settings: settings,
            customFonts: customFonts,
            customTextures: customTextures,
            isGlobalDefaultMode: true,
            isTablet: isTablet,
            hasBookOverride: false,
            isTxt: false,
            isPdf: false,
            showInlineHeader: false,
            onUpdateSettings: updateGlobal,
            onImportCustomAsset: importCustomAsset,
            onDeleteCustomAsset: deleteCustomAsset
        )
        .navigationTitle(L10n.string("default_reading_settings_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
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
                let f = (try? await engine.listCustomAssets(kind: "font")) ?? []
                let t = (try? await engine.listCustomAssets(kind: "texture")) ?? []
                return DefaultLayoutSnapshot(settings: parsed, customFonts: f, customTextures: t)
            }.value
            guard let loaded else { return }
            SettingsViewCache.shared.defaultLayout = loaded
            settings = loaded.settings
            customFonts = loaded.customFonts
            customTextures = loaded.customTextures
        }
    }

    private func updateGlobal(_ transform: (inout ViewSettingsState) -> Void) {
        transform(&settings)
        SettingsViewCache.shared.defaultLayout = DefaultLayoutSnapshot(
            settings: settings,
            customFonts: customFonts,
            customTextures: customTextures
        )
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

    private func importCustomAsset(kind: String, url: URL) {
        Task {
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let name = sanitizedAssetImportName(kind: kind, rawName: url.lastPathComponent)
                // The engine derives the stored format from this path's extension, so the
                // fixed-length temp name must carry it instead of the long title.
                let tmpFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(UUID().uuidString).\((name as NSString).pathExtension)")
                defer { try? FileManager.default.removeItem(at: tmpFile) }
                try copyFileStreaming(from: url, to: tmpFile)
                let engine = try ReaderEngineHolder.shared.engine()
                let asset = try await engine.importCustomAsset(kind: kind, sourcePath: tmpFile.path, displayName: name)
                let list = (try? await engine.listCustomAssets(kind: kind)) ?? []
                if kind == "font" {
                    customFonts = list
                    updateGlobal { $0.customFontId = asset.assetId }
                    toastMessage = L10n.format("reader_font_imported_fmt", asset.name)
                } else {
                    customTextures = list
                    updateGlobal { $0.backgroundTextureId = asset.assetId }
                    toastMessage = L10n.format("reader_texture_imported_fmt", asset.name)
                }
            } catch {
                toastMessage = L10n.format("library_import_failed_fmt", error.localizedDescription)
            }
        }
    }

    private func deleteCustomAsset(_ asset: CustomAssetDto) {
        Task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            try? await engine.deleteCustomAsset(assetId: asset.assetId)
            let updated = (try? await engine.listCustomAssets(kind: asset.kind)) ?? []
            if asset.kind == "font" {
                customFonts = updated
                if settings.customFontId == asset.assetId { updateGlobal { $0.customFontId = nil } }
            } else {
                customTextures = updated
                if settings.backgroundTextureId == asset.assetId { updateGlobal { $0.backgroundTextureId = "none" } }
            }
        }
    }
}
