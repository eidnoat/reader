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
    @State private var hasLoadedInitialConfig = false

    private var formEnabled: Bool {
        enabled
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
        Group {
            if hasLoadedInitialConfig {
                Form {
            Section {
                Toggle(isOn: Binding(
                    get: { enabled },
                    set: { next in
                        enabled = next
                        if !next, var cur = savedConfig, cur.enabled {
                            Task {
                                cur.enabled = false
                                cur.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                                let engine = try? ReaderEngineHolder.shared.engine()
                                _ = try? await engine?.translationSaveConfig(cfg: cur)
                                if cloudSyncEnabled, let wd = try? await CloudSyncActions.loadConfig() {
                                    let secDto = TranslationSecretsDto(
                                        apiKey: savedSecrets.apiKey,
                                        extraHeaders: savedSecrets.extraHeaders.map {
                                            TranslationHeaderDto(name: $0.name, value: $0.value)
                                        }
                                    )
                                    _ = try? await engine?.translationSyncConfig(
                                        syncCfg: wd,
                                        secrets: secDto,
                                        syncKeyB64: nil,
                                        syncSaltB64: nil
                                    )
                                }
                                await reload()
                            }
                        }
                    }
                )) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "character.bubble.fill", color: .indigo)
                        Text(L10n.string("translation_enable_switch"))
                    }
                }
                .disabled(busy)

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
                            if next == savedConfig?.preset {
                                apiKey = savedSecrets.apiKey
                            } else {
                                apiKey = ""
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

                translationField(
                    title: L10n.string("translation_base_url_label"),
                    placeholder: preset == "azure" ? TranslationHelpers.azureDefaultBaseUrl : TranslationHelpers.openAiDefaultBaseUrl,
                    text: Binding(
                        get: { baseUrl },
                        set: {
                            baseUrl = $0
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    ),
                    isUrl: true
                )

                if preset == "azure" {
                    translationField(
                        title: L10n.string("translation_region_label"),
                        placeholder: "eastasia",
                        text: Binding(
                            get: { region },
                            set: {
                                region = $0
                                testedOkForDraft = false
                                testFeedback = nil
                            }
                        )
                    )
                } else {
                    translationField(
                        title: L10n.string("translation_model_label"),
                        placeholder: TranslationHelpers.openAiDefaultModel,
                        text: Binding(
                            get: { model },
                            set: {
                                model = $0
                                testedOkForDraft = false
                                testFeedback = nil
                            }
                        )
                    )
                }

                let keyTitle = L10n.string(preset == "azure" ? "translation_azure_key_label" : "translation_api_key_optional_label")
                translationField(
                    title: keyTitle,
                    placeholder: keyTitle,
                    text: Binding(
                        get: { apiKey },
                        set: {
                            apiKey = $0
                            testedOkForDraft = false
                            testFeedback = nil
                        }
                    ),
                    isSecure: true
                )

                // Sits above Optional Request Headers so the target language is configured
                // right alongside the main endpoint credentials.
                Picker(
                    L10n.string("translation_default_lang_title"),
                    selection: Binding(
                        get: { defaultTargetLang },
                        set: { selectDefaultTargetLang($0) }
                    )
                ) {
                    ForEach(TranslationHelpers.commonTargetLangs, id: \.self) { code in
                        Text(TranslationHelpers.targetLangDisplayName(code, isZh: isZhLocale))
                            .tag(code)
                    }
                }
                #if os(macOS)
                .pickerStyle(.menu)
                #else
                .pickerStyle(.navigationLink)
                #endif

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
            }
            .disabled(!formEnabled)

            Section {
                let saveAllowed = !busy && formEnabled && TranslationHelpers.canSaveDraft(
                    draftPreset: preset,
                    draftBaseUrl: baseUrl,
                    draftModel: model,
                    draftApiKey: apiKey,
                    testedOkForCurrentDraft: true
                )
                #if os(macOS)
                let btnHeight: CGFloat = 34
                let btnRadius: CGFloat = 8
                #else
                let btnHeight: CGFloat = 44
                let btnRadius: CGFloat = 12
                #endif
                Button {
                    Task { await performSave() }
                } label: {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 16, height: 16)
                        Text(L10n.string("action_save"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if busy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                                .frame(width: 16, height: 16)
                        } else {
                            Color.clear.frame(width: 16, height: 16)
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: btnHeight)
                    .background(
                        RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                            .fill(Color.accentColor)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: btnRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!saveAllowed)
                .opacity(saveAllowed ? 1.0 : 0.45)
                .animation(nil, value: busy)
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                #endif
            }
                }
                #if os(macOS)
                .formStyle(.grouped)
                #endif
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(L10n.string("translation_settings_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await reload() }
    }

    private func selectDefaultTargetLang(_ code: String) {
        guard code != defaultTargetLang else { return }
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

    private var isZhLocale: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    }

    @ViewBuilder
    private func translationField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isSecure: Bool = false,
        isUrl: Bool = false
    ) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if isSecure {
                SecureField("", text: text, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField("", text: text, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
            }
        }
        .padding(.vertical, 3)
        #else
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            if isSecure {
                SecureField(placeholder, text: text)
            } else if isUrl {
                TextField(placeholder, text: text)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                TextField(placeholder, text: text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .padding(.vertical, 2)
        #endif
    }

    private func reload() async {
        defer { hasLoadedInitialConfig = true }
        guard let engine = try? ReaderEngineHolder.shared.engine() else { return }
        let cfg = try? await engine.translationLoadConfig()
        let hasEndpoint = !(cfg?.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let shouldLoadSecrets = (cfg?.enabled == true) || (cfg?.lastTestOk == true && hasEndpoint)
        let sec = shouldLoadSecrets
            ? KeychainCredentialStore.shared.loadTranslationSecrets()
            : KeychainCredentialStore.TranslationSecretsData()
        let cloudOn = await CloudSyncActions.isCloudSyncEnabled()

        savedConfig = cfg
        savedSecrets = sec
        cloudSyncEnabled = cloudOn
        enabled = cfg?.enabled ?? false
        preset = cfg?.preset == "azure" ? "azure" : "openai"
        baseUrl = cfg?.baseUrl ?? ""
        model = cfg?.model ?? ""
        region = cfg?.region ?? ""
        apiKey = hasEndpoint ? sec.apiKey : ""
        headers = hasEndpoint ? sec.extraHeaders : []
        defaultTargetLang = (cfg?.defaultTargetLang.isEmpty == false ? cfg?.defaultTargetLang : nil) ?? "zh-Hans"
        testedOkForDraft = cfg?.lastTestOk ?? false
        testFeedback = nil
        testFeedbackIsError = false
    }

    private func performSave() async {
        busy = true
        testFeedback = nil
        defer { busy = false }
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let trimmedUrl = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedModel = preset == "azure" ? "" : model.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedRegion = preset == "azure" ? region.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let testCfg = TranslationConfigDto(
                enabled: true,
                preset: preset,
                baseUrl: trimmedUrl,
                model: trimmedModel,
                region: trimmedRegion,
                defaultTargetLang: defaultTargetLang,
                lastTestOk: false,
                syncState: "localOnly",
                updatedAt: 0,
                clearedAt: 0
            )
            let secData = KeychainCredentialStore.TranslationSecretsData(
                apiKey: apiKey,
                extraHeaders: headers.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            )
            let secDto = TranslationSecretsDto(
                apiKey: secData.apiKey,
                extraHeaders: secData.extraHeaders.map { TranslationHeaderDto(name: $0.name, value: $0.value) }
            )
            try await engine.translationTest(cfg: testCfg, secrets: secDto)

            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let dto = TranslationConfigDto(
                enabled: true,
                preset: preset,
                baseUrl: trimmedUrl,
                model: trimmedModel,
                region: trimmedRegion,
                defaultTargetLang: defaultTargetLang,
                lastTestOk: true,
                syncState: cloudSyncEnabled ? "synced" : "localOnly",
                updatedAt: now,
                clearedAt: 0
            )
            KeychainCredentialStore.shared.saveTranslationSecrets(secData)
            _ = try await engine.translationSaveConfig(cfg: dto)
            if cloudSyncEnabled, let wd = try? await CloudSyncActions.loadConfig() {
                _ = try? await engine.translationSyncConfig(
                    syncCfg: wd,
                    secrets: secDto,
                    syncKeyB64: nil,
                    syncSaltB64: nil
                )
            }
            await reload()
            testFeedback = L10n.string("translation_saved_toast")
            testFeedbackIsError = false
        } catch {
            testedOkForDraft = false
            testFeedback = TranslationHelpers.localizedErrorText(error)
            testFeedbackIsError = true
        }
    }
}
