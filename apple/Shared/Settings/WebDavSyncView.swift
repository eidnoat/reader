import SwiftUI

private let conflictPolicyOptions: [(key: String, l10nKey: String)] = [
    ("silent", "conflict_silent"),
    ("prompt", "conflict_prompt"),
    ("send", "conflict_send"),
    ("receive", "conflict_receive"),
]

struct WebDavSyncView: View {
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var vm = WebDavViewModel()
    var onLibraryChanged: () -> Void

    private var activeConflict: ProgressConflictDto? {
        vm.conflicts.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if vm.busy {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(AppTheme.primary(colorScheme))
                }

                // Sync items & conflict resolution card at top (matching Android WebDavScreen)
                settingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.string("sync_content_title"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.onSurface(colorScheme))

                        Toggle(L10n.string("sync_item_progress"), isOn: binding(\.syncProgress))
                        Toggle(L10n.string("sync_item_bookmarks"), isOn: binding(\.syncBookmarks))
                        Toggle(L10n.string("sync_item_notes"), isOn: binding(\.syncNotes))
                        Toggle(L10n.string("sync_item_shelf"), isOn: binding(\.syncShelf))
                        Toggle(L10n.string("sync_item_books"), isOn: binding(\.syncBooks))

                        Text(L10n.string("sync_conflict_policy_title"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.onSurface(colorScheme))
                            .padding(.top, 4)

                        FlowWrapLayout(spacing: 8) {
                            ForEach(conflictPolicyOptions, id: \.key) { item in
                                let selected = vm.config.conflictPolicy == item.key
                                Button {
                                    vm.updateAndPersistConfig { $0.conflictPolicy = item.key }
                                } label: {
                                    Text(L10n.string(item.l10nKey))
                                        .font(.caption.weight(selected ? .bold : .regular))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(selected ? AppTheme.primary(colorScheme) : AppTheme.surfaceHigh(colorScheme))
                                        )
                                        .foregroundColor(selected ? AppTheme.onPrimary(colorScheme) : AppTheme.onSurface(colorScheme))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .toggleStyle(.switch)
                }

                // Enable WebDAV card below
                settingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.string("sync_enable_webdav"), isOn: binding(\.enabled))
                            .toggleStyle(.switch)

                        VStack(alignment: .leading, spacing: 10) {
                            labeledField(L10n.string("sync_server_url_label"), text: $vm.config.serverUrl, isSecure: false)
                            labeledField(L10n.string("sync_username_label"), text: $vm.config.username, isSecure: false)
                            labeledField(L10n.string("sync_password_label"), text: $vm.config.password, isSecure: true)
                            labeledField(L10n.string("sync_root_path_label"), text: $vm.config.rootPath, isSecure: false)

                            FlowWrapLayout(spacing: 10) {
                                Button(L10n.string("action_save")) {
                                    vm.save()
                                }
                                .buttonStyle(.bordered)
                                .disabled(!vm.config.enabled || vm.busy)

                                Button(L10n.string("sync_test_btn")) {
                                    vm.testConnection()
                                }
                                .buttonStyle(.bordered)
                                .disabled(!vm.config.enabled || vm.busy)

                                Button(L10n.string("sync_now_btn")) {
                                    vm.syncNow(onSynced: onLibraryChanged)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.primary(colorScheme))
                                .foregroundColor(AppTheme.onPrimary(colorScheme))
                                .disabled(!vm.config.enabled || vm.busy)
                            }
                            .padding(.top, 4)
                        }
                        .disabled(!vm.config.enabled)
                        .opacity(vm.config.enabled ? 1.0 : 0.45)
                    }
                }
            }
            .padding(.horizontal, ReaderEngineHolder.isTabletLike ? 24 : 16)
            .padding(.vertical, 12)
        }
        .background(AppTheme.background(colorScheme).ignoresSafeArea())
        .navigationTitle(L10n.string("cloud_sync_title"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .overlay(alignment: .bottom) {
            if let toast = vm.toastMessage {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.primary(colorScheme))
                    )
                    .foregroundColor(AppTheme.onPrimary(colorScheme))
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

    @ViewBuilder
    private func labeledField(_ title: String, text: Binding<String>, isSecure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
            if isSecure {
                SecureField(title, text: text)
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField(title, text: text)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    #endif
            }
        }
    }

    @ViewBuilder
    private func settingsCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(AppTheme.surface(colorScheme))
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
