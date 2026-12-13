import SwiftUI

struct TranslationSettingsView: View {
    @State private var busy = false
    @State private var cloudSyncEnabled = false
    @State private var savedConfig: TranslationConfigDto? = nil
    @State private var savedSecrets = KeychainCredentialStore.TranslationSecretsData()

    @State private var enabled = false
    @State private var preset = "openai"
    @State private var baseUrl = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var headers: [KeychainCredentialStore.TranslationHeaderSecret] = []
    @State private var defaultTargetLang = "zh-Hans"
    @State private var testedOkForDraft = false
    @State private var testFeedback: String? = nil
    @State private var testFeedbackIsError = false

    @State private var showHeaders = false
    @State private var showPassphraseSheet = false
    @State private var passphraseInput = ""
    @State private var passphraseConfirm = ""
    @State private var pendingSaveAfterPassphrase = false

    @State private var unlockPassphrase = ""
    @State private var showForgotAlert = false
    @State private var showClearAlert = false
    @State private var clearCloudAlso = false

    private var isNeedsUnlock: Bool {
        savedConfig?.syncState == "needsPassphraseUnlock"
    }

    private var canEnableSwitch: Bool {
        !isNeedsUnlock && (savedConfig?.lastTestOk == true || testedOkForDraft)
    }

    private var formEnabled: Bool {
        !isNeedsUnlock && (enabled || savedConfig?.lastTestOk != true)
    }

    private func headerSig(_ list: [KeychainCredentialStore.TranslationHeaderSecret]) -> String {
        list.map { "\($0.name.trimmingCharacters(in: .whitespaces))=\($0.value.trimmingCharacters(in: .whitespaces))" }
            .joined(separator: "|")
    }

    private var connectionChanged: Bool {
        guard let saved = savedConfig else { return true }
        return TranslationHelpers.connectionFieldsChanged(
            saved: saved,
            savedApiKey: savedSecrets.apiKey,
            savedHeadersSignature: headerSig(savedSecrets.extraHeaders),
            draftPreset: preset,
            draftBaseUrl: baseUrl,
            draftModel: model,
            draftApiKey: apiKey,
            draftHeadersSignature: headerSig(headers)
        )
    }

    var body: some View {
        Form {
            if isNeedsUnlock {
                Section(L10n.string("translation_unlock_title")) {
                    Text(L10n.format("translation_unlock_desc_fmt", savedConfig?.model ?? "", savedConfig?.baseUrl ?? ""))
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    SecureField(L10n.string("translation_passphrase_label"), text: $unlockPassphrase)

                    HStack(spacing: 12) {
                        Button(L10n.string("translation_unlock_btn")) {
                            Task { await performUnlock() }
                        }
                        .disabled(busy || unlockPassphrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.string("translation_forgot_passphrase_btn"), role: .destructive) {
                            showForgotAlert = true
                        }
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { enabled },
                    set: { next in
                        enabled = next
                        guard let cur = savedConfig, cur.lastTestOk else { return }
                        Task {
                            var updated = cur
                            updated.enabled = next
                            _ = try? await ReaderEngineHolder.shared.engine().translationSaveConfig(cfg: updated)
                            await reload()
                        }
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "character.bubble.fill", color: .indigo)
                        Text(L10n.string("translation_enable_switch"))
                    }
                }
                .disabled(!canEnableSwitch || busy)
            }

            Section(L10n.string("translation_service_section")) {
                Picker(
                    L10n.string("translation_preset_title"),
                    selection: Binding(
                        get: { preset },
                        set: { next in
                            preset = next
                            if next == "openai" && baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                baseUrl = TranslationHelpers.openAiDefaultBaseUrl
                            }
                            if next == "openai" && model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                model = TranslationHelpers.openAiDefaultModel
                            }
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    )
                ) {
                    Text(L10n.string("translation_preset_openai")).tag("openai")
                    Text(L10n.string("translation_preset_custom")).tag("custom")
                }
                .pickerStyle(.segmented)

                TextField(
                    L10n.string("translation_base_url_label"),
                    text: Binding(
                        get: { baseUrl },
                        set: {
                            baseUrl = $0
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    ),
                    prompt: Text(TranslationHelpers.openAiDefaultBaseUrl)
                )
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

                TextField(
                    L10n.string("translation_model_label"),
                    text: Binding(
                        get: { model },
                        set: {
                            model = $0
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    ),
                    prompt: Text(TranslationHelpers.openAiDefaultModel)
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

                SecureField(
                    L10n.string(preset == "custom" ? "translation_api_key_optional_label" : "translation_api_key_label"),
                    text: Binding(
                        get: { apiKey },
                        set: {
                            apiKey = $0
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    )
                )

                DisclosureRow(L10n.string("translation_headers_title"), isExpanded: $showHeaders) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { idx, item in
                        HStack(spacing: 8) {
                            TextField(
                                L10n.string("translation_header_name"),
                                text: Binding(
                                    get: { headers[idx].name },
                                    set: {
                                        headers[idx].name = $0
                                        testedOkForDraft = false
                                    }
                                )
                            )
                            TextField(
                                L10n.string("translation_header_value"),
                                text: Binding(
                                    get: { headers[idx].value },
                                    set: {
                                        headers[idx].value = $0
                                        testedOkForDraft = false
                                    }
                                )
                            )
                            Button(role: .destructive) {
                                headers.remove(at: idx)
                                testedOkForDraft = false
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    Button {
                        headers.append(KeychainCredentialStore.TranslationHeaderSecret(name: "", value: ""))
                    } label: {
                        Label(L10n.string("translation_header_add"), systemImage: "plus")
                    }
                }

                if let testFeedback {
                    Text(testFeedback)
                        .font(.footnote)
                        .foregroundColor(testFeedbackIsError ? .red : .green)
                }

                HStack(spacing: 12) {
                    Button(L10n.string("translation_test_btn")) {
                        Task { await runConnectionTest() }
                    }
                    .disabled(
                        busy
                            || baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )

                    Spacer()

                    let saveAllowed = !busy && TranslationHelpers.canSaveDraft(
                        draftPreset: preset,
                        draftBaseUrl: baseUrl,
                        draftModel: model,
                        draftApiKey: apiKey,
                        testedOkForCurrentDraft: testedOkForDraft || !connectionChanged
                    )
                    Button(L10n.string("action_save")) {
                        let hasSecrets = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || headers.contains { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            || preset != "custom"
                        if cloudSyncEnabled && hasSecrets && savedSecrets.syncKeyB64.isEmpty {
                            passphraseInput = ""
                            passphraseConfirm = ""
                            pendingSaveAfterPassphrase = true
                            showPassphraseSheet = true
                        } else {
                            Task {
                                await performSave(
                                    syncKeyB64: savedSecrets.syncKeyB64,
                                    syncSaltB64: savedSecrets.syncSaltB64
                                )
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!saveAllowed)
                }
            }
            .disabled(!formEnabled)

            Section(L10n.string("translation_default_lang_title")) {
                Picker(
                    L10n.string("translation_default_lang_title"),
                    selection: Binding(
                        get: { defaultTargetLang },
                        set: { code in
                            defaultTargetLang = code
                            guard let cur = savedConfig, cur.lastTestOk else { return }
                            Task {
                                var updated = cur
                                updated.defaultTargetLang = code
                                updated.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                                _ = try? await ReaderEngineHolder.shared.engine().translationSaveConfig(cfg: updated)
                                await reload()
                            }
                        }
                    )
                ) {
                    ForEach(TranslationHelpers.commonTargetLangs, id: \.self) { code in
                        Text(TranslationHelpers.targetLangDisplayName(code)).tag(code)
                    }
                }
            }

            if cloudSyncEnabled && !isNeedsUnlock && savedConfig?.lastTestOk == true {
                Section(L10n.string("translation_sync_section_title")) {
                    let statusText: String = {
                        switch savedConfig?.syncState {
                        case "synced": return L10n.string("translation_sync_status_synced")
                        case "needsPassphraseSetup": return L10n.string("translation_sync_status_needs_setup")
                        default: return L10n.string("translation_sync_status_local")
                        }
                    }()
                    Text(statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    Button(
                        L10n.string(
                            savedSecrets.syncKeyB64.isEmpty
                                ? "translation_set_passphrase_btn"
                                : "translation_change_passphrase_btn"
                        )
                    ) {
                        passphraseInput = ""
                        passphraseConfirm = ""
                        pendingSaveAfterPassphrase = false
                        showPassphraseSheet = true
                    }
                }
            }

            Section {
                Text(L10n.string("translation_privacy_note"))
                    .font(.footnote)
                    .foregroundColor(.secondary)

                Button(L10n.string("translation_clear_config_btn"), role: .destructive) {
                    clearCloudAlso = false
                    showClearAlert = true
                }
                .disabled(
                    busy
                        || !(savedConfig?.lastTestOk == true
                            || isNeedsUnlock
                            || !(savedConfig?.baseUrl.isEmpty ?? true))
                )
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle(L10n.string("translation_settings_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await reload() }
        .sheet(isPresented: $showPassphraseSheet) {
            passphraseSetupSheet
        }
        .alert(L10n.string("translation_forgot_passphrase_btn"), isPresented: $showForgotAlert) {
            Button(L10n.string("translation_forgot_reset_btn"), role: .destructive) {
                Task {
                    KeychainCredentialStore.shared.clearTranslationSecrets()
                    try? await ReaderEngineHolder.shared.engine().translationClearConfig(clearCloud: false)
                    await reload()
                }
            }
            Button(L10n.string("action_cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("translation_forgot_passphrase_confirm"))
        }
        .alert(L10n.string("translation_clear_config_btn"), isPresented: $showClearAlert) {
            if cloudSyncEnabled {
                Button(L10n.string("translation_clear_cloud_also_btn"), role: .destructive) {
                    Task { await performClear(clearCloud: true) }
                }
            }
            Button(L10n.string("translation_clear_local_only_btn"), role: .destructive) {
                Task { await performClear(clearCloud: false) }
            }
            Button(L10n.string("action_cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("translation_clear_confirm_desc"))
        }
    }

    private var passphraseSetupSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L10n.string("translation_passphrase_dialog_desc"))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    SecureField(L10n.string("translation_passphrase_label"), text: $passphraseInput)
                    SecureField(L10n.string("translation_passphrase_confirm_label"), text: $passphraseConfirm)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 380, minHeight: 220)
            #endif
            .navigationTitle(L10n.string("translation_passphrase_dialog_title"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("action_cancel")) {
                        showPassphraseSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("action_save")) {
                        showPassphraseSheet = false
                        Task { await handlePassphraseConfirm() }
                    }
                    .disabled(passphraseInput.isEmpty || passphraseInput != passphraseConfirm)
                }
            }
        }
    }

    private func reload() async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let cfg = try? await engine.translationLoadConfig()
        let sec = KeychainCredentialStore.shared.loadTranslationSecrets()
        let cloudOn = await WebDavActions.isCloudSyncEnabled()

        savedConfig = cfg
        savedSecrets = sec
        cloudSyncEnabled = cloudOn
        enabled = cfg?.enabled ?? false
        preset = (cfg?.preset.isEmpty == false ? cfg?.preset : nil) ?? "openai"
        baseUrl = cfg?.baseUrl ?? ""
        model = cfg?.model ?? ""
        apiKey = sec.apiKey
        headers = sec.extraHeaders
        defaultTargetLang = (cfg?.defaultTargetLang.isEmpty == false ? cfg?.defaultTargetLang : nil) ?? "zh-Hans"
        testedOkForDraft = cfg?.lastTestOk ?? false
    }

    private func runConnectionTest() async {
        busy = true
        testFeedback = nil
        defer { busy = false }
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let cfg = TranslationConfigDto(
                enabled: true,
                preset: preset,
                baseUrl: baseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                defaultTargetLang: defaultTargetLang,
                lastTestOk: false,
                syncState: "localOnly",
                updatedAt: 0,
                clearedAt: 0
            )
            let sec = TranslationSecretsDto(
                apiKey: apiKey,
                extraHeaders: headers
                    .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .map { TranslationHeaderDto(name: $0.name, value: $0.value) }
            )
            try await engine.translationTest(cfg: cfg, secrets: sec)
            testedOkForDraft = true
            testFeedback = L10n.string("translation_test_passed")
            testFeedbackIsError = false
        } catch {
            testedOkForDraft = false
            testFeedback = TranslationHelpers.localizedErrorText(error)
            testFeedbackIsError = true
        }
    }

    private func performSave(syncKeyB64: String, syncSaltB64: String) async {
        busy = true
        defer { busy = false }
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let nextEnable = (savedConfig?.lastTestOk != true) ? true : enabled
            let dto = TranslationConfigDto(
                enabled: nextEnable,
                preset: preset,
                baseUrl: baseUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                defaultTargetLang: defaultTargetLang,
                lastTestOk: true,
                syncState: cloudSyncEnabled ? "synced" : "localOnly",
                updatedAt: now,
                clearedAt: 0
            )
            let secData = KeychainCredentialStore.TranslationSecretsData(
                apiKey: apiKey,
                extraHeaders: headers.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                syncKeyB64: syncKeyB64,
                syncSaltB64: syncSaltB64
            )
            KeychainCredentialStore.shared.saveTranslationSecrets(secData)
            _ = try await engine.translationSaveConfig(cfg: dto)
            if cloudSyncEnabled, let wd = try? await WebDavActions.loadConfig() {
                let secDto = TranslationSecretsDto(
                    apiKey: secData.apiKey,
                    extraHeaders: secData.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
                )
                _ = try? await engine.translationSyncConfig(
                    webdavCfg: wd,
                    secrets: secDto,
                    syncKeyB64: syncKeyB64.isEmpty ? nil : syncKeyB64,
                    syncSaltB64: syncSaltB64.isEmpty ? nil : syncSaltB64
                )
            }
            testFeedback = L10n.string("translation_saved_toast")
            testFeedbackIsError = false
            await reload()
        } catch {
            testFeedback = TranslationHelpers.localizedErrorText(error)
            testFeedbackIsError = true
        }
    }

    private func handlePassphraseConfirm() async {
        busy = true
        defer { busy = false }
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let derived = try await engine.translationDeriveSyncKey(passphrase: passphraseInput)
            if pendingSaveAfterPassphrase {
                await performSave(syncKeyB64: derived.syncKeyB64, syncSaltB64: derived.syncSaltB64)
            } else {
                var sec = savedSecrets
                sec.syncKeyB64 = derived.syncKeyB64
                sec.syncSaltB64 = derived.syncSaltB64
                KeychainCredentialStore.shared.saveTranslationSecrets(sec)
                if var cur = savedConfig {
                    cur.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                    _ = try? await engine.translationSaveConfig(cfg: cur)
                }
                if let wd = try? await WebDavActions.loadConfig() {
                    let secDto = TranslationSecretsDto(
                        apiKey: sec.apiKey,
                        extraHeaders: sec.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
                    )
                    _ = try? await engine.translationSyncConfig(
                        webdavCfg: wd,
                        secrets: secDto,
                        syncKeyB64: derived.syncKeyB64,
                        syncSaltB64: derived.syncSaltB64
                    )
                }
                await reload()
            }
        } catch {
            testFeedback = TranslationHelpers.localizedErrorText(error)
            testFeedbackIsError = true
        }
    }

    private func performUnlock() async {
        busy = true
        testFeedback = nil
        defer { busy = false }
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let res = try await engine.translationUnlockRemote(passphrase: unlockPassphrase)
            let sec = KeychainCredentialStore.TranslationSecretsData(
                apiKey: res.secrets.apiKey,
                extraHeaders: res.secrets.extraHeaders.map {
                    KeychainCredentialStore.TranslationHeaderSecret(name: $0.name, value: $0.value)
                },
                syncKeyB64: res.syncKeyB64,
                syncSaltB64: res.syncSaltB64
            )
            KeychainCredentialStore.shared.saveTranslationSecrets(sec)
            unlockPassphrase = ""
            await reload()
        } catch {
            testFeedback = TranslationHelpers.localizedErrorText(error)
            testFeedbackIsError = true
        }
    }

    private func performClear(clearCloud: Bool) async {
        busy = true
        defer { busy = false }
        KeychainCredentialStore.shared.clearTranslationSecrets()
        if let engine = try? ReaderEngineHolder.shared.engine() {
            try? await engine.translationClearConfig(clearCloud: clearCloud)
            if clearCloud && cloudSyncEnabled, let wd = try? await WebDavActions.loadConfig() {
                _ = try? await engine.translationSyncConfig(
                    webdavCfg: wd,
                    secrets: nil,
                    syncKeyB64: nil,
                    syncSaltB64: nil
                )
            }
        }
        await reload()
    }
}
