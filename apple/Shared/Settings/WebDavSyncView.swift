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
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_server_url_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("https://host/dav", text: $vm.config.serverUrl)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("sync_username_label"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField(L10n.string("sync_username_label"), text: $vm.config.username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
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
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
                .padding(.vertical, 2)
            }
            .disabled(!vm.config.enabled)

            Section {
                Button {
                    vm.save()
                } label: {
                    Label(L10n.string("action_save"), systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!vm.config.enabled)

                Button {
                    vm.testConnection()
                } label: {
                    HStack {
                        Label(L10n.string("sync_test_btn"), systemImage: "network")
                        Spacer()
                        if vm.activeAction == .test {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!vm.config.enabled)

                Button {
                    vm.syncNow(onSynced: onLibraryChanged)
                } label: {
                    HStack {
                        Label(L10n.string("sync_now_btn"), systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if vm.activeAction == .sync {
                            ProgressView()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!vm.config.enabled)
            }
            .animation(nil, value: vm.activeAction)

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
        #endif
        .navigationTitle(L10n.string("cloud_sync_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .overlay(alignment: .bottom) {
            if let toast = vm.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        Capsule(style: .continuous)
                            .fill(.regularMaterial)
                            .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
                    )
                    .padding(.bottom, 18)
                    .padding(.horizontal, 16)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                            if vm.toastMessage == toast {
                                vm.toastMessage = nil
                            }
                        }
                    }
            }
        }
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

    private func binding(_ keyPath: WritableKeyPath<WebDavConfigDto, Bool>) -> Binding<Bool> {
        Binding(
            get: { vm.config[keyPath: keyPath] },
            set: { newVal in
                vm.updateAndPersistConfig { $0[keyPath: keyPath] = newVal }
            }
        )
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
