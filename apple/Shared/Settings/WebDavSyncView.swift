import SwiftUI

private let conflictPolicyOptions: [(key: String, l10nKey: String)] = [
    ("silent", "conflict_silent"),
    ("prompt", "conflict_prompt"),
    ("send", "conflict_send"),
    ("receive", "conflict_receive"),
]

struct WebDavSyncView: View {
    @StateObject private var vm = WebDavViewModel()
    var onLibraryChanged: () -> Void

    private var activeConflict: ProgressConflictDto? {
        vm.conflicts.first
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: binding(\.enabled)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "icloud.fill", color: .cyan)
                        Text(L10n.string("sync_enable_webdav"))
                    }
                }
            }

            Section(L10n.string("sync_provider_webdav")) {
                #if os(macOS)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.string("sync_server_url_label"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("", text: $vm.config.serverUrl, prompt: Text("https://host/dav"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.string("sync_username_label"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("", text: $vm.config.username, prompt: Text(L10n.string("sync_username_label")))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.string("sync_password_label"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    SecureField("", text: $vm.config.password, prompt: Text(L10n.string("sync_password_label")))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 3)

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.string("sync_root_path_label"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("", text: $vm.config.rootPath, prompt: Text("/Reader"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.vertical, 3)
                #else
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_server_url_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("https://host/dav", text: $vm.config.serverUrl)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_username_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField(L10n.string("sync_username_label"), text: $vm.config.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_password_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    SecureField(L10n.string("sync_password_label"), text: $vm.config.password)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_root_path_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("/Reader", text: $vm.config.rootPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.vertical, 2)
                #endif
            }
            .disabled(!vm.config.enabled)

            Section {
                let btnHeight: CGFloat = isMacOS ? 34 : 44
                let btnRadius: CGFloat = isMacOS ? 8 : 12
                HStack(spacing: 10) {
                    Button {
                        vm.save()
                    } label: {
                        Text(L10n.string("action_save"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: btnHeight)
                            .background(
                                RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                                    .fill(secondaryActionFill)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: btnRadius, style: .continuous))
                    }
                    .buttonStyle(WebDavCompactButtonStyle())
                    .disabled(!vm.config.enabled)

                    Button {
                        vm.testConnection()
                    } label: {
                        HStack(spacing: 6) {
                            if vm.activeAction == .test {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(L10n.string("sync_test_btn"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: btnHeight)
                        .background(
                            RoundedRectangle(cornerRadius: btnRadius, style: .continuous)
                                .fill(secondaryActionFill)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: btnRadius, style: .continuous))
                    }
                    .buttonStyle(WebDavCompactButtonStyle())
                    .disabled(!vm.config.enabled)

                    Button {
                        vm.syncNow(onSynced: onLibraryChanged)
                    } label: {
                        HStack(spacing: 6) {
                            if vm.activeAction == .sync {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            Text(L10n.string("sync_now_btn"))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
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
                    .disabled(!vm.config.enabled)
                }
                .opacity(vm.config.enabled ? 1.0 : 0.45)
                .animation(nil, value: vm.activeAction)
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                #endif
            }

            Section(L10n.string("sync_content_title")) {
                Toggle(isOn: binding(\.syncProgress)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "book.fill", color: .blue)
                        Text(L10n.string("sync_item_progress"))
                    }
                }
                Toggle(isOn: binding(\.syncBookmarks)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "bookmark.fill", color: .orange)
                        Text(L10n.string("sync_item_bookmarks"))
                    }
                }
                Toggle(isOn: binding(\.syncNotes)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "highlighter", color: .yellow)
                        Text(L10n.string("sync_item_notes"))
                    }
                }
                Toggle(isOn: binding(\.syncShelf)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "books.vertical.fill", color: .indigo)
                        Text(L10n.string("sync_item_shelf"))
                    }
                }
                Toggle(isOn: binding(\.syncBooks)) {
                    HStack(spacing: 12) {
                        SettingsRowIcon(systemName: "doc.fill", color: .green)
                        Text(L10n.string("sync_item_books"))
                    }
                }
            }

            Section(L10n.string("sync_conflict_policy_title")) {
                Picker(
                    L10n.string("sync_conflict_policy_title"),
                    selection: Binding(
                        get: { vm.config.conflictPolicy },
                        set: { newVal in
                            vm.updateAndPersistConfig { $0.conflictPolicy = newVal }
                        }
                    )
                ) {
                    ForEach(conflictPolicyOptions, id: \.key) { item in
                        Text(L10n.string(item.l10nKey)).tag(item.key)
                    }
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(.accentColor)
        #endif
        .navigationTitle(L10n.string("cloud_sync_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(L10n.string("cloud_sync_title"))
                    .font(.headline)
                    .foregroundStyle(.primary)
            }
        }
        #endif
        .readerToast(message: $vm.toastMessage, duration: 2.5, bottomPadding: 18)
        .alert(
            L10n.string("sync_conflict_dialog_title"),
            isPresented: Binding(
                get: { activeConflict != nil },
                set: { _ in }
            ),
            presenting: activeConflict
        ) { conflict in
            Button(L10n.string("sync_use_cloud")) {
                vm.resolveConflict(conflict, useRemote: true, onResolved: onLibraryChanged)
            }
            Button(L10n.string("sync_keep_local"), role: .cancel) {
                vm.resolveConflict(conflict, useRemote: false)
            }
        } message: { conflict in
            Text(
                L10n.format(
                    "sync_conflict_dialog_body_fmt",
                    conflict.title,
                    "\(Int(conflict.local.fraction * 100))%",
                    "\(Int(conflict.remote.fraction * 100))%"
                )
            )
        }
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
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
