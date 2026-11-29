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

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var langManager = AppLanguageManager.shared
    var onBack: () -> Void
    var onLibraryChanged: () -> Void

    @State private var ttsStats: TtsCacheStatsDto? = nil
    @State private var fonts: [CustomAssetDto] = []
    @State private var textures: [CustomAssetDto] = []
    @State private var webdav: WebDavConfigDto? = nil
    @State private var defaultSettings: ViewSettingsState? = nil
    @State private var statusMessage: String? = nil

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
                    let flowLabel = L10n.string(ds.readingFlow == "scrolled" ? "settings_flow_scrolled" : "settings_flow_paginated")
                    let themeLabel = themePresetLabel(ds.themePreset)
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
                    let provider = L10n.string("sync_provider_webdav")
                    let summary: String = {
                        if let wd = webdav, wd.enabled, !wd.serverUrl.isEmpty {
                            return L10n.format("settings_cloud_sync_enabled_fmt", provider, wd.serverUrl, wd.rootPath)
                        } else if let wd = webdav, !wd.serverUrl.isEmpty {
                            return L10n.format("settings_cloud_sync_saved_fmt", provider, wd.serverUrl)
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
        .navigationBarTitleDisplayMode(.large)
        #endif
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) {
                Button(action: onBack) {
                    Label(L10n.string("action_back"), systemImage: "chevron.left")
                }
            }
            #else
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                        Text(L10n.string("action_back"))
                    }
                }
            }
            #endif
        }
        .task { await reload() }
    }

    private func reload() async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        ttsStats = try? await engine.getTtsCacheStats()
        fonts = (try? await engine.listCustomAssets(kind: "font")) ?? []
        textures = (try? await engine.listCustomAssets(kind: "texture")) ?? []
        webdav = try? await WebDavActions.loadConfig()
        if let raw = try? engine.getViewSettingsJson(isTablet: ReaderEngineHolder.isTabletLike, bookId: nil) {
            defaultSettings = ViewSettingsState.fromJson(raw)
        }
    }
}

struct DefaultReadingLayoutView: View {
    @Environment(\.colorScheme) private var colorScheme
    private let isTablet = ReaderEngineHolder.isTabletLike
    private var globalScope: String { isTablet ? "global:tablet" : "global:phone" }

    @State private var settings = ReaderEngineHolder.isTabletLike
        ? ViewSettingsState.defaultForTablet()
        : ViewSettingsState()
    @State private var customFonts: [CustomAssetDto] = []
    @State private var customTextures: [CustomAssetDto] = []
    @State private var toastMessage: String? = nil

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
        #endif
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        Capsule(style: .continuous)
                            .fill(.regularMaterial)
                            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
                    )
                    .padding(.bottom, 16)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                            if toastMessage == toast { toastMessage = nil }
                        }
                    }
            }
        }
        .task {
            guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
            if let raw = try? engine.getViewSettingsJson(isTablet: isTablet, bookId: nil) {
                settings = ViewSettingsState.fromJson(raw)
            }
            customFonts = (try? await engine.listCustomAssets(kind: "font")) ?? []
            customTextures = (try? await engine.listCustomAssets(kind: "texture")) ?? []
        }
    }

    private func updateGlobal(_ transform: (inout ViewSettingsState) -> Void) {
        transform(&settings)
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
                let name = url.lastPathComponent.isEmpty ? "custom.\(kind)" : url.lastPathComponent
                let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)_\(name)")
                defer { try? FileManager.default.removeItem(at: tmpFile) }
                let data = try Data(contentsOf: url)
                try data.write(to: tmpFile, options: .atomic)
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
