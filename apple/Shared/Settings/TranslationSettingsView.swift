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
    @State private var region = ""
    @State private var apiKey = ""
    @State private var headers: [KeychainCredentialStore.TranslationHeaderSecret] = []
    @State private var defaultTargetLang = "zh-Hans"
    @State private var testedOkForDraft = false
    @State private var testFeedback: String? = nil
    @State private var testFeedbackIsError = false

    @State private var showHeaders = false
    @State private var showClearAlert = false
    @State private var clearCloudAlso = false

    private var canEnableSwitch: Bool {
        savedConfig?.lastTestOk == true || testedOkForDraft
    }

    private var formEnabled: Bool {
        enabled || savedConfig?.lastTestOk != true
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
            draftRegion: region,
            draftApiKey: apiKey,
            draftHeadersSignature: headerSig(headers)
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { enabled },
                    set: { next in
                        enabled = next
                        guard let cur = savedConfig, cur.lastTestOk else { return }
                        Task {
                            var updated = cur
                            updated.enabled = next
                            updated.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                            let engine = try? ReaderEngineHolder.shared.engine()
                            _ = try? await engine?.translationSaveConfig(cfg: updated)
                            if cloudSyncEnabled, let wd = try? await WebDavActions.loadConfig() {
                                let secDto = TranslationSecretsDto(
                                    apiKey: savedSecrets.apiKey,
                                    extraHeaders: savedSecrets.extraHeaders.map {
                                        TranslationHeaderDto(name: $0.name, value: $0.value)
                                    }
                                )
                                _ = try? await engine?.translationSyncConfig(
                                    webdavCfg: wd,
                                    secrets: secDto,
                                    syncKeyB64: nil,
                                    syncSaltB64: nil
                                )
                            }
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

                let activeProviderLabel: String = {
                    guard let sc = savedConfig else { return "" }
                    if sc.preset == "azure" {
                        let baseName = L10n.string("translation_preset_azure")
                        let reg = sc.region.trimmingCharacters(in: .whitespacesAndNewlines)
                        return reg.isEmpty ? baseName : "\(baseName) (\(reg))"
                    } else {
                        let baseName = L10n.string("translation_preset_openai")
                        let mod = sc.model.trimmingCharacters(in: .whitespacesAndNewlines)
                        return mod.isEmpty ? baseName : "\(baseName) · \(mod)"
                    }
                }()
                let isActive = savedConfig.map { TranslationHelpers.isTranslationAvailable($0, apiKey: savedSecrets.apiKey) } ?? false
                HStack(spacing: 8) {
                    Circle()
                        .fill(isActive ? Color.green : Color.secondary.opacity(0.55))
                        .frame(width: 8, height: 8)
                    Text(
                        isActive
                            ? L10n.format("translation_active_service_fmt", activeProviderLabel)
                            : (savedConfig?.lastTestOk == true
                                ? L10n.format("translation_paused_service_fmt", activeProviderLabel)
                                : L10n.string("translation_unconfigured_status"))
                    )
                    .font(.footnote.weight(.medium))
                    .foregroundColor(isActive ? .primary : .secondary)
                }
            }

            Section(L10n.string("translation_service_section")) {
                Picker(
                    L10n.string("translation_preset_title"),
                    selection: Binding(
                        get: { preset },
                        set: { next in
                            guard next != preset else { return }
                            preset = next
                            if next == "azure" {
                                if baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || baseUrl.trimmingCharacters(in: .whitespacesAndNewlines) == TranslationHelpers.openAiDefaultBaseUrl {
                                    baseUrl = TranslationHelpers.azureDefaultBaseUrl
                                }
                                if region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    region = "eastasia"
                                }
                            } else if next == "openai" && baseUrl.trimmingCharacters(in: .whitespacesAndNewlines) == TranslationHelpers.azureDefaultBaseUrl {
                                baseUrl = ""
                            }
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    )
                ) {
                    Text(L10n.string("translation_preset_openai")).tag("openai")
                    Text(L10n.string("translation_preset_azure")).tag("azure")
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
                    prompt: Text(preset == "azure" ? TranslationHelpers.azureDefaultBaseUrl : TranslationHelpers.openAiDefaultBaseUrl)
                )
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

                if preset == "azure" {
                    TextField(
                        L10n.string("translation_region_label"),
                        text: Binding(
                            get: { region },
                            set: {
                                region = $0
                                testedOkForDraft = false
                                testFeedback = nil
                            }
                        ),
                        prompt: Text("eastasia")
                    )
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                } else {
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
                }

                SecureField(
                    L10n.string(preset == "azure" ? "translation_azure_key_label" : "translation_api_key_optional_label"),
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
                    let canTest = !busy
                        && !baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && (preset == "azure"
                            ? !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            : !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button(L10n.string("translation_test_btn")) {
                        Task { await runConnectionTest() }
                    }
                    .disabled(!canTest)

                    Spacer()

                    let saveAllowed = !busy && TranslationHelpers.canSaveDraft(
                        draftPreset: preset,
                        draftBaseUrl: baseUrl,
                        draftModel: model,
                        draftApiKey: apiKey,
                        testedOkForCurrentDraft: testedOkForDraft || !connectionChanged
                    )
                    Button(L10n.string("action_save")) {
                        Task {
                            await performSave(syncKeyB64: "", syncSaltB64: "")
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

            Section {
                Button(L10n.string("translation_clear_config_btn"), role: .destructive) {
                    clearCloudAlso = false
                    showClearAlert = true
                }
                .disabled(
                    busy
                        || !(savedConfig?.lastTestOk == true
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

    private func reload() async {
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let cfg = try? await engine.translationLoadConfig()
        let sec = KeychainCredentialStore.shared.loadTranslationSecrets()
        let cloudOn = await WebDavActions.isCloudSyncEnabled()

        savedConfig = cfg
        savedSecrets = sec
        cloudSyncEnabled = cloudOn
        enabled = cfg?.enabled ?? false
        preset = cfg?.preset == "azure" ? "azure" : "openai"
        baseUrl = cfg?.baseUrl ?? ""
        model = cfg?.model ?? ""
        region = cfg?.region ?? ""
        apiKey = sec.apiKey
        headers = sec.extraHeaders
        defaultTargetLang = (cfg?.defaultTargetLang.isEmpty == false ? cfg?.defaultTargetLang : nil) ?? "zh-Hans"
        testedOkForDraft = cfg?.lastTestOk ?? false
        testFeedback = nil
        testFeedbackIsError = false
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
                model: preset == "azure" ? "" : model.trimmingCharacters(in: .whitespacesAndNewlines),
                region: preset == "azure" ? region.trimmingCharacters(in: .whitespacesAndNewlines) : "",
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
                model: preset == "azure" ? "" : model.trimmingCharacters(in: .whitespacesAndNewlines),
                region: preset == "azure" ? region.trimmingCharacters(in: .whitespacesAndNewlines) : "",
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
            testFeedback = nil
            testFeedbackIsError = false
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
