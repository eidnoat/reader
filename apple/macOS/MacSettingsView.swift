import SwiftUI

extension Notification.Name {
    static let readerLibraryDidChange = Notification.Name("com.eidnoat.reader.libraryDidChange")
    static let readerTriggerSync = Notification.Name("com.eidnoat.reader.triggerSync")
}

struct MacSettingsView: View {
    @ObservedObject private var langManager = AppLanguageManager.shared
    var onLibraryChanged: () -> Void

    @State private var selectedTab: SettingsTab = .general
    @State private var settingsToken = UUID()

    private enum SettingsTab: Hashable {
        case general
        case layout
        case sync
        case translation
        case storage
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            MacGeneralSettingsTab()
                .tabItem {
                    Label(L10n.string("mac_settings_tab_general"), systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            DefaultReadingLayoutView()
                .tabItem {
                    Label(L10n.string("mac_settings_tab_layout"), systemImage: "textformat.size")
                }
                .tag(SettingsTab.layout)

            WebDavSyncView(onLibraryChanged: onLibraryChanged)
                .tabItem {
                    Label(L10n.string("mac_settings_tab_sync"), systemImage: "icloud")
                }
                .tag(SettingsTab.sync)

            TranslationSettingsView()
                .tabItem {
                    Label(L10n.string("mac_settings_tab_translation"), systemImage: "character.bubble")
                }
                .tag(SettingsTab.translation)

            MacStorageSettingsTab()
                .tabItem {
                    Label(L10n.string("mac_settings_tab_storage"), systemImage: "internaldrive")
                }
                .tag(SettingsTab.storage)
        }
        .frame(width: 620, height: 540)
        .toggleStyle(.switch)
        .tint(.accentColor)
        .id(langManager.language.rawValue)
        .environment(\.locale, langManager.locale)
        .onAppear {
            MacWindowStateTracker.shared.settingsWindowOpened(settingsToken)
        }
        .onDisappear {
            MacWindowStateTracker.shared.settingsWindowClosed(settingsToken)
        }
    }
}

private struct MacGeneralSettingsTab: View {
    @ObservedObject private var langManager = AppLanguageManager.shared

    var body: some View {
        Form {
            Section(L10n.string("settings_section_general")) {
                HStack(spacing: 12) {
                    SettingsRowIcon(systemName: "globe", color: .blue)
                    Picker(L10n.string("settings_language_title"), selection: $langManager.language) {
                        Text(L10n.string("settings_language_system")).tag(AppLanguage.system)
                        Text(L10n.string("settings_language_zh")).tag(AppLanguage.zhHans)
                        Text(L10n.string("settings_language_en")).tag(AppLanguage.en)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct MacStorageSettingsTab: View {
    @State private var ttsStats: TtsCacheStatsDto? = nil
    @State private var translationStats: TranslationCacheStatsDto? = nil
    @State private var statusMessage: String? = nil

    var body: some View {
        Form {
            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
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
                }
                .disabled((translationStats?.entryCount ?? 0) == 0)
            }
        }
        .formStyle(.grouped)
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
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        ttsStats = try? await engine.getTtsCacheStats()
        translationStats = try? await engine.getTranslationCacheStats()
    }
}
