import SwiftUI
import UniformTypeIdentifiers

private let sortOptions: [(key: String, l10nKey: String)] = [
    ("updated_desc", "sort_updated_desc"),
    ("created_desc", "sort_created_desc"),
    ("title_asc", "sort_title_asc"),
    ("author_asc", "sort_author_asc"),
]

private var supportedImportTypes: [UTType] {
    var types: [UTType] = [.plainText, .pdf]
    if let epub = UTType(filenameExtension: "epub") {
        types.append(epub)
    }
    return types
}

struct LibraryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var vm: LibraryViewModel
    var onOpenBook: (BookSummaryDto) -> Void
    var onOpenSettings: () -> Void
    @Binding var showFileImporter: Bool

    @State private var isDropTargeted = false

    private var isMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var gridColumns: [GridItem] {
        let isTablet = ReaderEngineHolder.isTabletLike
        let minCell: CGFloat = isTablet ? 150 : 104
        let spacing: CGFloat = isTablet ? 14 : 12
        return [GridItem(.adaptive(minimum: minCell), spacing: spacing, alignment: .top)]
    }

    var body: some View {
        let pad: CGFloat = ReaderEngineHolder.isTabletLike ? 24 : 14
        ZStack(alignment: .bottom) {
            HStack(spacing: 16) {
                VStack(spacing: 10) {
                    if vm.isImporting || vm.isSyncing {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(AppTheme.primary(colorScheme))
                    }

                    // Clean header without sidebar, without "Bookshelf" label, and without FAB (Android standard)
                    if ReaderEngineHolder.isTabletLike {
                        HStack(spacing: 8) {
                            searchField
                            toolbarActions
                        }
                    } else {
                        VStack(spacing: 6) {
                            HStack {
                                Spacer()
                                toolbarActions
                            }
                            searchField
                        }
                    }

                    if vm.books.isEmpty && !vm.isLoading {
                        emptyState
                    } else if vm.isGridView {
                        ScrollView {
                            LazyVGrid(columns: gridColumns, spacing: 16) {
                                ForEach(vm.books, id: \.bookId) { book in
                                    BookGridCell(
                                        book: book,
                                        onOpen: { vm.openOrDownloadBook(book, onReady: onOpenBook) },
                                        onDetails: { vm.openPreview(book) },
                                        onEdit: { vm.editingBook = book },
                                        onDelete: { vm.startDeleteBook(book) }
                                    )
                                }
                            }
                            .padding(.bottom, 20)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 10) {
                                ForEach(vm.books, id: \.bookId) { book in
                                    BookListRow(
                                        book: book,
                                        onOpen: { vm.openOrDownloadBook(book, onReady: onOpenBook) },
                                        onDetails: { vm.openPreview(book) },
                                        onEdit: { vm.editingBook = book },
                                        onDelete: { vm.startDeleteBook(book) }
                                    )
                                }
                            }
                            .padding(.bottom, 20)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if ReaderEngineHolder.isTabletLike, let splitBook = vm.previewBook {
                    NavigationStack {
                        BookDetailView(
                            book: splitBook,
                            toc: vm.previewToc,
                            snippet: vm.previewSnippet,
                            pdfData: vm.previewPdfData,
                            isLoading: vm.previewLoading,
                            errorMessage: vm.previewError,
                            onOpen: { vm.openOrDownloadBook(splitBook, onReady: onOpenBook) },
                            onEdit: { vm.editingBook = splitBook },
                            onDelete: { vm.startDeleteBook(splitBook) },
                            onDismiss: { vm.previewBook = nil }
                        )
                    }
                    .frame(width: 340)
                    .background(AppTheme.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, pad)
            .padding(.top, ReaderEngineHolder.isTabletLike ? 12 : 4)

            if let downloadingId = vm.downloadingBookId,
               let downloadingBook = vm.books.first(where: { $0.bookId == downloadingId })
            {
                ZStack {
                    Color.black.opacity(0.28).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(downloadingBook.title).font(.headline)
                        Text(L10n.string("downloading_from_cloud")).font(.caption)
                    }
                    .padding(22)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AppTheme.surface(colorScheme))
                    )
                }
            }

            if let toast = vm.snackbarMessage {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.primary(colorScheme))
                    )
                    .foregroundColor(AppTheme.onPrimary(colorScheme))
                    .padding(.bottom, 16)
                    .padding(.horizontal, 16)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                            if vm.snackbarMessage == toast {
                                vm.snackbarMessage = nil
                            }
                        }
                    }
            }
        }
        .background(AppTheme.background(colorScheme).ignoresSafeArea())
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                vm.importUrls(urls)
            }
        }
        .sheet(item: Binding(
            get: { vm.editingBook.map { IdentifiableBook($0) } },
            set: { if $0 == nil { vm.editingBook = nil } }
        )) { wrap in
            EditBookMetaSheet(
                book: wrap.book,
                existingGroups: vm.groups,
                onPickCover: { url in vm.updateCover(bookId: wrap.book.bookId, imageUrl: url) },
                onSave: { t, a, g in vm.saveBookMetadata(bookId: wrap.book.bookId, title: t, author: a, groupName: g) },
                onDismiss: { vm.editingBook = nil }
            )
        }
        .sheet(item: Binding(
            get: { vm.deletingBook.map { IdentifiableBook($0) } },
            set: { if $0 == nil { vm.deletingBook = nil } }
        )) { wrap in
            DeleteBookSheet(
                book: wrap.book,
                showDeleteCloudOption: vm.cloudSyncEnabled,
                onConfirm: { delLocal, delCloud in
                    vm.confirmDeleteBook(wrap.book, deleteLocalFile: delLocal, deleteCloudFile: delCloud)
                },
                onDismiss: { vm.deletingBook = nil }
            )
        }
        .sheet(item: Binding(
            get: {
                if !ReaderEngineHolder.isTabletLike, let pb = vm.previewBook {
                    return IdentifiableBook(pb)
                }
                return nil
            },
            set: { if $0 == nil { vm.previewBook = nil } }
        )) { wrap in
            NavigationStack {
                BookDetailView(
                    book: wrap.book,
                    toc: vm.previewToc,
                    snippet: vm.previewSnippet,
                    pdfData: vm.previewPdfData,
                    isLoading: vm.previewLoading,
                    errorMessage: vm.previewError,
                    onOpen: {
                        vm.previewBook = nil
                        vm.openOrDownloadBook(wrap.book, onReady: onOpenBook)
                    },
                    onEdit: { vm.editingBook = wrap.book },
                    onDelete: { vm.startDeleteBook(wrap.book) },
                    onDismiss: { vm.previewBook = nil }
                )
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
            TextField(
                L10n.string("library_search_placeholder"),
                text: Binding(
                    get: { vm.searchQuery },
                    set: { vm.onSearchQueryChanged($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.subheadline)

            if !vm.searchQuery.isEmpty {
                Button {
                    vm.onSearchQueryChanged("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("library_clear_search"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isMacOS ? 8 : 10)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(AppTheme.surfaceLow(colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(AppTheme.outlineVariant(colorScheme), lineWidth: 1)
                )
        )
    }

    private func toolbarIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: isMacOS ? 15 : 18, weight: .regular))
            .frame(width: isMacOS ? 32 : 38, height: isMacOS ? 32 : 38)
            .contentShape(Rectangle())
    }

    private var toolbarActions: some View {
        HStack(spacing: isMacOS ? 4 : 2) {
            Button {
                vm.syncWebDav()
            } label: {
                toolbarIcon("arrow.triangle.2.circlepath")
                    .opacity(vm.isSyncing ? 0.45 : 1.0)
            }
            .buttonStyle(.plain)
            .disabled(vm.isSyncing)
            .help(L10n.string("library_quick_sync"))

            // Bookshelf group filter dropdown (persisted locally & synced via WebDAV)
            Menu {
                Button {
                    vm.onGroupFilterSelected(nil)
                } label: {
                    if vm.groupFilter == nil {
                        Label(L10n.string("filter_all"), systemImage: "checkmark")
                    } else {
                        Text(L10n.string("filter_all"))
                    }
                }
                if !vm.groups.isEmpty {
                    Divider()
                    ForEach(vm.groups, id: \.self) { grp in
                        Button {
                            vm.onGroupFilterSelected(grp)
                        } label: {
                            if vm.groupFilter == grp {
                                Label(grp, systemImage: "checkmark")
                            } else {
                                Text(grp)
                            }
                        }
                    }
                }
            } label: {
                toolbarIcon(vm.groupFilter != nil ? "folder.fill" : "folder")
            }
            .readerToolbarMenuStyle()
            .help(L10n.string("library_shelf_filter_desc"))

            Menu {
                ForEach(sortOptions, id: \.key) { opt in
                    Button {
                        vm.onSortModeChanged(opt.key)
                    } label: {
                        if vm.sortMode == opt.key {
                            Label(L10n.string(opt.l10nKey), systemImage: "checkmark")
                        } else {
                            Text(L10n.string(opt.l10nKey))
                        }
                    }
                }
            } label: {
                toolbarIcon("arrow.up.arrow.down")
            }
            .readerToolbarMenuStyle()
            .help(L10n.string("library_sort"))

            Button {
                vm.toggleViewMode()
            } label: {
                toolbarIcon(vm.isGridView ? "list.bullet" : "square.grid.2x2")
            }
            .buttonStyle(.plain)
            .help(L10n.string(vm.isGridView ? "library_view_list" : "library_view_grid"))

            // Far-right '...' menu: Add Books & Settings
            Menu {
                Button {
                    showFileImporter = true
                } label: {
                    Label(L10n.string("library_add_books"), systemImage: "plus")
                }
                Button {
                    onOpenSettings()
                } label: {
                    Label(L10n.string("nav_settings"), systemImage: "gearshape")
                }
            } label: {
                toolbarIcon("ellipsis")
            }
            .readerToolbarMenuStyle()
            .help(L10n.string("library_more_actions"))
        }
        .foregroundColor(AppTheme.onSurface(colorScheme))
    }

    private var emptyState: some View {
        let hasActiveFilter = !vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.groupFilter != nil
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 46))
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_title" : "library_empty_title"))
                .font(.title3.weight(.semibold))
                .foregroundColor(AppTheme.onSurface(colorScheme))
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_desc" : "library_empty_desc"))
                .font(.subheadline)
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                .multilineTextAlignment(.center)
            if !hasActiveFilter {
                Button {
                    showFileImporter = true
                } label: {
                    Text(L10n.string("library_empty_import_btn"))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(Capsule(style: .continuous).fill(AppTheme.primary(colorScheme)))
                        .foregroundColor(AppTheme.onPrimary(colorScheme))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let u = item as? URL {
                    url = u
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = nil
                }
                if let url {
                    Task { @MainActor in
                        vm.importUrls([url])
                    }
                }
            }
        }
        return matched
    }
}

private struct IdentifiableBook: Identifiable {
    let book: BookSummaryDto
    var id: String { book.bookId }
    init(_ book: BookSummaryDto) { self.book = book }
}

private struct BookGridCell: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    var onOpen: () -> Void
    var onDetails: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BookCoverView(book: book)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

            HStack(alignment: .top, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(AppTheme.onSurface(colorScheme))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(book.author)
                        .font(.caption2)
                        .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

                bookMenu
            }

            if book.progressFraction > 0.001 {
                ProgressView(value: min(1.0, max(0.0, book.progressFraction)))
                    .tint(AppTheme.primary(colorScheme))
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.surfaceLow(colorScheme))
        )
        .contextMenu { menuItems }
    }

    private var bookMenu: some View {
        Menu {
            menuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.caption)
                .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                .padding(6)
        }
        .readerToolbarMenuStyle()
    }

    @ViewBuilder
    private var menuItems: some View {
        Button(L10n.string("library_action_details"), action: onDetails)
        Button(L10n.string("library_action_edit"), action: onEdit)
        Divider()
        Button(L10n.string("library_action_delete"), role: .destructive, action: onDelete)
    }
}

private struct BookListRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    var onOpen: () -> Void
    var onDetails: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(book: book)
                .frame(width: 58)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(AppTheme.onSurface(colorScheme))
                    .lineLimit(2)
                Text(book.author)
                    .font(.caption)
                    .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(book.format.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(AppTheme.onSurface(colorScheme))
                    if let grp = book.groupName, !grp.isEmpty {
                        Text("· \(grp)")
                            .font(.caption2)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                    }
                    if book.progressFraction > 0.001 {
                        Text("· \(Int(book.progressFraction * 100))%")
                            .font(.caption2)
                            .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Menu {
                Button(L10n.string("library_action_details"), action: onDetails)
                Button(L10n.string("library_action_edit"), action: onEdit)
                Divider()
                Button(L10n.string("library_action_delete"), role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis")
                    .padding(8)
                    .foregroundColor(AppTheme.onSurfaceVariant(colorScheme))
            }
            .readerToolbarMenuStyle()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.surfaceLow(colorScheme))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

private extension View {
    @ViewBuilder
    func readerToolbarMenuStyle() -> some View {
        #if os(macOS)
        self.menuStyle(.borderlessButton)
        #else
        self
        #endif
    }
}
