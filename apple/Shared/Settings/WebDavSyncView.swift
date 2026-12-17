import SwiftUI

struct WebDavSyncView: View {
    @StateObject private var vm = WebDavViewModel()
    @State private var showS3Advanced = false
    var onLibraryChanged: () -> Void

    var body: some View {
        content
            // Applies to the macOS tab, which keeps its @StateObject between
            // visits: unsaved edits must not survive leaving the screen.
            .onAppear { vm.reloadFromPersisted() }
    }

    private var content: some View {
        Group {
            if vm.loaded {
                Form {
            Section {
                Toggle(isOn: Binding(
                    get: { vm.config.enabled },
                    set: { vm.setCloudSyncEnabled($0) }
                )) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "icloud.fill", color: .cyan)
                        Text(L10n.string("sync_enable_cloud"))
                    }
                }

                let activeCfg = vm.persistedConfig ?? vm.config
                let backendName = L10n.string(activeCfg.backend == "s3" ? "sync_provider_s3" : "sync_provider_webdav")
                let endpointHint: String = {
                    if activeCfg.backend == "s3" {
                        let ep = activeCfg.s3Endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                        let bk = activeCfg.s3Bucket.trimmingCharacters(in: .whitespacesAndNewlines)
                        return [ep, bk].filter { !$0.isEmpty }.joined(separator: " / ")
                    }
                    return activeCfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                }()
                // Same predicate as Save (`configComplete`), applied to the
                // persisted configuration. "Paused" used to mean "any field was
                // filled", so a half-filled form showed as configured while Save
                // stayed disabled -- the status and the button disagreed.
                // Same predicate as Save, applied to the persisted configuration:
                // "Paused" used to mean "any field was filled", so a half-filled
                // form showed as configured while Save stayed disabled.
                let hasConfiguredBackend = WebDavViewModel.isComplete(activeCfg)
                let backendDetail = endpointHint.isEmpty ? backendName : "\(backendName) · \(endpointHint)"
                let isPersistedEnabled = vm.persistedConfig?.enabled == true
                let statusText: String = {
                    if isPersistedEnabled {
                        return L10n.format("sync_active_backend_fmt", backendDetail)
                    }
                    if hasConfiguredBackend {
                        return L10n.format("translation_paused_service_fmt", backendName)
                    }
                    return L10n.string("translation_unconfigured_status")
                }()
                HStack(spacing: 8) {
                    Circle()
                        .fill(isPersistedEnabled ? Color.green : Color.secondary.opacity(0.55))
                        .frame(width: 8, height: 8)
                    Text(statusText)
                    .font(.footnote.weight(.medium))
                    .foregroundColor(isPersistedEnabled ? .primary : .secondary)
                }
            }

            Section(L10n.string("sync_backend_title")) {
                Picker(
                    L10n.string("sync_backend_title"),
                    selection: Binding(
                        get: { vm.config.backend == "s3" ? "s3" : "webdav" },
                        set: { newVal in
                            vm.config.backend = newVal
                        }
                    )
                ) {
                    Text(L10n.string("sync_provider_webdav")).tag("webdav")
                    Text(L10n.string("sync_provider_s3")).tag("s3")
                }
                .pickerStyle(.segmented)
                .padding(.vertical, 2)

                if vm.config.backend == "s3" {
                    syncField(
                        title: L10n.string("sync_s3_endpoint_label"),
                        placeholder: "https://<account>.r2.cloudflarestorage.com",
                        text: $vm.config.s3Endpoint,
                        isUrl: true,
                        isRequired: true
                    )
                    // Not required: an empty bucket uses DEFAULT_S3_BUCKET. The
                    // label shows that value, so the effective bucket is visible
                    // without a parenthetical.
                    syncField(
                        title: vm.config.s3Bucket.trimmingCharacters(in: .whitespaces).isEmpty
                            ? "reader"
                            : L10n.string("sync_s3_bucket_label"),
                        placeholder: "reader",
                        text: $vm.config.s3Bucket
                    )
                    syncField(
                        title: L10n.string("sync_s3_access_key_label"),
                        placeholder: L10n.string("sync_s3_access_key_label"),
                        text: $vm.config.s3AccessKey,
                        isRequired: true
                    )
                    syncField(
                        title: L10n.string("sync_s3_secret_key_label"),
                        placeholder: L10n.string("sync_s3_secret_key_label"),
                        text: $vm.config.s3SecretKey,
                        isSecure: true,
                        isRequired: true
                    )
                    DisclosureRow(
                        L10n.string("sync_s3_advanced_title"),
                        isExpanded: $showS3Advanced
                    ) {
                        syncField(
                            title: L10n.string("sync_s3_region_label"),
                            placeholder: "auto",
                            text: $vm.config.s3Region
                        )
                        syncField(
                            title: L10n.string("sync_root_path_label"),
                            placeholder: "/Reader",
                            text: $vm.config.rootPath
                        )
                        Toggle(
                            L10n.string("sync_s3_path_style_label"),
                            isOn: Binding(
                                get: { vm.config.s3PathStyle },
                                set: { newVal in
                                    vm.config.s3PathStyle = newVal
                                }
                            )
                        )
                    }
                } else {
                    syncField(
                        title: L10n.string("sync_server_url_label"),
                        placeholder: "https://host/dav",
                        text: $vm.config.serverUrl,
                        isUrl: true
                    )
                    syncField(
                        title: L10n.string("sync_username_label"),
                        placeholder: L10n.string("sync_username_label"),
                        text: $vm.config.username
                    )
                    syncField(
                        title: L10n.string("sync_password_label"),
                        placeholder: L10n.string("sync_password_label"),
                        text: $vm.config.password,
                        isSecure: true
                    )
                    syncField(
                        title: L10n.string("sync_root_path_label"),
                        placeholder: "/Reader",
                        text: $vm.config.rootPath
                    )
                }
            }
            .disabled(!vm.config.enabled)

            Section(L10n.string("sync_vocabulary_label")) {
                Toggle(isOn: Binding(
                    get: { vm.config.syncVocabulary },
                    set: { newValue in
                        vm.updateAndPersistConfig { $0.syncVocabulary = newValue }
                    }
                )) {
                    Text(L10n.string("sync_vocabulary_label"))
                }
                .disabled(!vm.config.enabled)
            }

            Section {
                let btnHeight: CGFloat = isMacOS ? 34 : 44
                let btnRadius: CGFloat = isMacOS ? 8 : 12
                // Blocked while a required field is blank, matching the browser:
                // a Save that can only fail reads as broken rather than conditional.
                let saveAllowed = vm.config.enabled && vm.configComplete && !vm.busy
                Button {
                    vm.save(onSynced: onLibraryChanged)
                } label: {
                    HStack(spacing: 8) {
                        Color.clear.frame(width: 16, height: 16)
                        Text(L10n.string("action_save"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if vm.activeAction == .save {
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
                .buttonStyle(WebDavCompactButtonStyle())
                .disabled(!saveAllowed)
                .opacity(saveAllowed ? 1.0 : 0.45)
                .animation(nil, value: vm.activeAction)
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                #endif
            }
                }
                #if os(macOS)
                .formStyle(.grouped)
                .toggleStyle(.switch)
                .tint(.accentColor)
                #endif
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(L10n.string("cloud_sync_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .opaqueNavigationBar(grouped: true)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(L10n.string("cloud_sync_title"))
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        #endif
        .readerToast(message: $vm.toastMessage, duration: 2.5, bottomPadding: 18)
    }

    private var isMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var secondaryActionFill: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.primary.opacity(0.08)
        #endif
    }

    /// A labelled field, optionally marked as required.
    ///
    /// The marker exists because Save stays disabled until the required fields
    /// are filled; without it the disabled button has no visible cause.
    @ViewBuilder
    private func syncField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isSecure: Bool = false,
        isUrl: Bool = false,
        isRequired: Bool = false
    ) -> some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 2) {
                Text(title)
                if isRequired { Text("*").foregroundStyle(.red) }
            }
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
            }
        }
        .padding(.vertical, 3)
        #else
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Text(title)
                if isRequired { Text("*").foregroundColor(.red) }
            }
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

    private func binding(_ keyPath: WritableKeyPath<WebDavConfigDto, Bool>) -> Binding<Bool> {
        Binding(
            get: { vm.config[keyPath: keyPath] },
            set: { newVal in
                vm.updateAndPersistConfig { $0[keyPath: keyPath] = newVal }
            }
        )
    }
}

private struct WebDavCompactButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.80 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Simple horizontal wrapping container compatible with iOS 16+ and macOS 14+.
struct FlowWrapLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[(view: LayoutSubview, size: CGSize)]] = []
        var currentRow: [(view: LayoutSubview, size: CGSize)] = []
        var currentX: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > bounds.width {
                rows.append(currentRow)
                currentRow = []
                currentX = 0
            }
            currentRow.append((view, size))
            currentX += size.width + spacing
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        var currentY = bounds.minY
        for row in rows {
            let rowHeight = row.map { $0.size.height }.max() ?? 0
            var x = bounds.minX
            for item in row {
                let y = currentY + (rowHeight - item.size.height) / 2
                item.view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            currentY += rowHeight + spacing
        }
    }
}
