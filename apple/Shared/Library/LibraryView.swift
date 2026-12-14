import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

private let sortOptions: [(key: String, l10nKey: String)] = [
    ("updated_desc", "sort_updated_desc"),
    ("created_desc", "sort_created_desc"),
    ("title_asc", "sort_title_asc"),
    ("author_asc", "sort_author_asc"),
]

private var supportedImportTypes: [UTType] {
    var types: [UTType] = [.plainText, .pdf]
    if let epubContainer = UTType("org.idpf.epub-container"), !types.contains(epubContainer) {
        types.append(epubContainer)
    }
    if let epub = UTType(filenameExtension: "epub"), !types.contains(epub) {
        types.append(epub)
    }
    return types
}

struct LibraryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var vm: LibraryViewModel
    var bookZoomNamespace: Namespace.ID
    var onOpenBook: (BookSummaryDto) -> Void
    var onOpenSettings: () -> Void
    var onOpenVocabularyBook: () -> Void = {}
    @Binding var showFileImporter: Bool

    @State private var isDropTargeted = false
    #if os(iOS)
    @State private var showOverflowPopover = false
    @State private var showPadGroupPopover = false
    @State private var showPadSortPopover = false
    #else
    @State private var showMacGroupPopover = false
    @State private var showMacSortPopover = false
    #endif

    private var isMacOS: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var gridColumns: [GridItem] {
        let isTablet = ReaderEngineHolder.isTabletLike
        let minCell: CGFloat = isTablet ? 132 : 94
        let spacing: CGFloat = isTablet ? 26 : 20
        return [GridItem(.adaptive(minimum: minCell), spacing: spacing, alignment: .top)]
    }

    var body: some View {
        #if os(iOS)
        libraryContent
            .toolbar(.hidden, for: .navigationBar)
        #else
        libraryContent
        #endif
    }

    /// Shelf caption (iOS) above the book grid.
    private var libraryGrid: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            // Caption naming the shelf currently shown, e.g. "All(10)".
            LibraryShelfCaption(name: vm.currentShelfName, count: vm.books.count)
            #endif
            LazyVGrid(columns: gridColumns, spacing: ReaderEngineHolder.isTabletLike ? 28 : 24) {
                ForEach(vm.books, id: \.bookId) { book in
                    BookGridCell(
                        book: book,
                        bookZoomNamespace: bookZoomNamespace,
                        onOpen: {
                            #if os(iOS)
                            dismissIosKeyboard()
                            #endif
                            vm.openOrDownloadBook(book, onReady: onOpenBook)
                        },
                        onDetails: { vm.openPreview(book) },
                        onExport: { vm.exportBook(book) },
                        onDelete: { vm.startDeleteBook(book) }
                    )
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: vm.books.map(\.bookId))
            .padding(.horizontal, 4)
            .padding(.top, isMacOS ? 6 : 4)
            .padding(.bottom, isMacOS ? 24 : 34)
        }
    }

    #if os(iOS)
    private var iosSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                L10n.string("library_search_placeholder"),
                text: Binding(
                    get: { vm.searchQuery },
                    set: { vm.onSearchQueryChanged($0) }
                )
            )
            .font(.subheadline)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)

            if !vm.searchQuery.isEmpty {
                Button {
                    vm.onSearchQueryChanged("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("library_clear_search"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(
            Capsule(style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
        )
    }

    private func dismissIosKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var iosCompactOverflowButton: some View {
        Button {
            dismissIosKeyboard()
            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                showOverflowPopover.toggle()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .contentShape(Circle())
                .iosCircleChromeSurface()
        }
        .buttonStyle(LibraryCirclePressStyle())
        .accessibilityLabel(L10n.string("library_more_actions"))
    }

    private var iosPadToolbarActions: some View {
        HStack(spacing: 8) {
            Button {
                dismissIosKeyboard()
                showPadGroupPopover = !showPadGroupPopover
            } label: {
                Image(systemName: vm.groupFilter != nil ? "folder.fill" : "folder")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(vm.groupFilter != nil ? Color.accentColor : Color.primary)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .iosCircleChromeSurface()
            }
            .buttonStyle(LibraryCirclePressStyle())
            .accessibilityLabel(L10n.string("library_shelf_filter_desc"))
            .popover(isPresented: $showPadGroupPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                LibraryShelfFilterList(
                    groups: vm.groups,
                    allBookCount: vm.allBooksSnapshot.count,
                    ungroupedCount: vm.ungroupedBookCount,
                    groupCounts: vm.shelfBookCounts,
                    selectedGroup: vm.groupFilter,
                    ungroupedSelected: vm.ungroupedFilter,
                    onSelect: { grp in
                        showPadGroupPopover = false
                        vm.onGroupFilterSelected(grp)
                    },
                    onSelectUngrouped: {
                        showPadGroupPopover = false
                        vm.onUngroupedFilterSelected()
                    }
                )
                .frame(width: 220)
                .padding(.vertical, 6)
                .readerCompactPopover()
            }

            Button {
                dismissIosKeyboard()
                showPadSortPopover = !showPadSortPopover
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .iosCircleChromeSurface()
            }
            .buttonStyle(LibraryCirclePressStyle())
            .accessibilityLabel(L10n.string("library_sort"))
            .popover(isPresented: $showPadSortPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                LibrarySortList(
                    sortMode: vm.sortMode,
                    onSelect: { mode in
                        showPadSortPopover = false
                        vm.onSortModeChanged(mode)
                    }
                )
                .frame(width: 220)
                .padding(.vertical, 6)
                .readerCompactPopover()
            }

            Button {
                dismissIosKeyboard()
                showFileImporter = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .iosCircleChromeSurface()
            }
            .buttonStyle(LibraryCirclePressStyle())
            .accessibilityLabel(L10n.string("library_add_books"))

            Button {
                dismissIosKeyboard()
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
                    .iosCircleChromeSurface()
            }
            .buttonStyle(LibraryCirclePressStyle())
            .accessibilityLabel(L10n.string("nav_settings"))
        }
    }
    #endif

    private var libraryContent: some View {
        let pad: CGFloat = ReaderEngineHolder.isTabletLike ? 24 : 18
        return ZStack(alignment: .bottom) {
            HStack(spacing: 16) {
                VStack(spacing: 10) {
                    if vm.isImporting || (vm.isSyncing && !vm.isRefreshing) {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .padding(.horizontal, pad)
                    }

                    #if os(macOS)
                    HStack(spacing: 8) {
                        searchField
                        macToolbarActions
                    }
                    .padding(.horizontal, pad)
                    #else
                    HStack(alignment: .center, spacing: 10) {
                        iosSearchBar
                        if ReaderEngineHolder.isTabletLike {
                            iosPadToolbarActions
                        } else {
                            iosCompactOverflowButton
                        }
                    }
                    .padding(.horizontal, pad)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                    #endif

                    if vm.books.isEmpty && !vm.isLoading {
                        ScrollView {
                            emptyState
                                .frame(maxWidth: .infinity, minHeight: 360)
                                .padding(.horizontal, pad)
                        }
                        .clipped()
                        .refreshable {
                            await vm.pullToRefresh()
                        }
                    } else {
                        ScrollView {
                            libraryGrid
                                .padding(.horizontal, pad)
                        }
                        .clipped()
                        #if os(iOS)
                        .ignoresSafeArea(edges: .bottom)
                        #endif
                        .scrollDismissesKeyboard(.interactively)
                        .refreshable {
                            await vm.pullToRefresh()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if ReaderEngineHolder.isTabletLike, let splitBook = vm.previewBook {
                    NavigationStack {
                        BookDetailView(
                            book: splitBook,
                            onOpen: { vm.openOrDownloadBook(splitBook, onReady: onOpenBook) },
                            onEdit: { vm.editingBook = splitBook },
                            onDismiss: { vm.previewBook = nil }
                        )
                    }
                    .frame(width: 340)
                    .background(AppTheme.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.trailing, pad)
                }
            }
            .padding(.top, isMacOS ? 12 : 0)

            if let downloadingId = vm.downloadingBookId,
               let downloadingBook = vm.books.first(where: { $0.bookId == downloadingId })
            {
                let total = vm.downloadTotalBytes.flatMap { $0 > 0 ? $0 : nil }
                let fraction: Double? = total.map { min(1.0, max(0.0, Double(vm.downloadBytes) / Double($0))) }
                ZStack {
                    Color.black.opacity(0.32).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Text(downloadingBook.title)
                            .font(.headline)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        Text(L10n.string("downloading_from_cloud"))
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if let fraction {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                        }

                        HStack {
                            Text(
                                total.map { "\(formatFileSize(vm.downloadBytes)) / \(formatFileSize($0))" }
                                    ?? (vm.downloadBytes > 0 ? formatFileSize(vm.downloadBytes) : "")
                            )
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .monospacedDigit()

                            Spacer()

                            if let fraction {
                                Text("\(Int((fraction * 100).rounded()))%")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }

                        Button(L10n.string("action_cancel"), role: .cancel) {
                            vm.cancelDownload()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(20)
                    .frame(width: 280)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.regularMaterial)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 18, y: 6)
                }
            }

            #if os(iOS)
            if showOverflowPopover {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showOverflowPopover = false
                            }
                        }

                    LibraryOverflowPopoverContent(
                        groups: vm.groups,
                        allBookCount: vm.allBooksSnapshot.count,
                        ungroupedCount: vm.ungroupedBookCount,
                        groupCounts: vm.shelfBookCounts,
                        selectedGroup: vm.groupFilter,
                        ungroupedSelected: vm.ungroupedFilter,
                        sortMode: vm.sortMode,
                        onSelectGroup: { grp in
                            withAnimation(.easeOut(duration: 0.16)) {
                                showOverflowPopover = false
                            }
                            vm.onGroupFilterSelected(grp)
                        },
                        onSelectUngrouped: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showOverflowPopover = false
                            }
                            vm.onUngroupedFilterSelected()
                        },
                        onSelectSort: { mode in
                            withAnimation(.easeOut(duration: 0.16)) {
                                showOverflowPopover = false
                            }
                            vm.onSortModeChanged(mode)
                        },
                        onImportBooks: {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showOverflowPopover = false
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                showFileImporter = true
                            }
                        },
                        onOpenSettings: {
                            withAnimation(.easeOut(duration: 0.12)) {
                                showOverflowPopover = false
                            }
                            onOpenSettings()
                        },
                        onOpenVocabularyBook: {
                            withAnimation(.easeOut(duration: 0.12)) {
                                showOverflowPopover = false
                            }
                            onOpenVocabularyBook()
                        }
                    )
                    .iosFloatingMenuSurface()
                    .padding(.top, 58)
                    .padding(.trailing, pad)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.92, anchor: .topTrailing).combined(with: .opacity),
                        removal: .scale(scale: 0.95, anchor: .topTrailing).combined(with: .opacity)
                    ))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .zIndex(50)
            }
            #endif
        }
        .readerToast(message: $vm.snackbarMessage, duration: 2.6, bottomPadding: 16)
        .background(BookshelfBackdropView(firstBook: vm.books.first))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        #if os(iOS)
        .background(
            IosDocumentPickerPresenter(
                isPresented: $showFileImporter,
                contentTypes: supportedImportTypes,
                allowsMultipleSelection: true
            ) { urls in
                vm.importUrls(urls)
            }
        )
        #else
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            showFileImporter = false
            if case .success(let urls) = result {
                vm.importUrls(urls)
            }
        }
        #endif
        .background(
            Color.clear.sheet(item: Binding(
                get: {
                    if ReaderEngineHolder.isTabletLike || vm.previewBook == nil {
                        return vm.editingBook.map { IdentifiableBook($0) }
                    }
                    return nil
                },
                set: { if $0 == nil { vm.editingBook = nil } }
            )) { wrap in
                EditBookMetaSheet(
                    book: wrap.book,
                    existingGroups: vm.groups,
                    onPickCover: { url in vm.updateCover(bookId: wrap.book.bookId, imageUrl: url) },
                    onSave: { t, a, d, g in vm.saveBookMetadata(bookId: wrap.book.bookId, title: t, author: a, description: d, groupName: g) },
                    onDismiss: { vm.editingBook = nil }
                )
            }
        )
        .background(
            Color.clear.sheet(item: Binding(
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
        )
        .background(
            Color.clear.sheet(item: Binding(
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
                        onOpen: {
                            vm.previewBook = nil
                            vm.openOrDownloadBook(wrap.book, onReady: onOpenBook)
                        },
                        onEdit: { vm.editingBook = wrap.book },
                        onDismiss: { vm.previewBook = nil }
                    )
                }
                .sheet(item: Binding(
                    get: { vm.editingBook.map { IdentifiableBook($0) } },
                    set: { if $0 == nil { vm.editingBook = nil } }
                )) { editWrap in
                    EditBookMetaSheet(
                        book: editWrap.book,
                        existingGroups: vm.groups,
                        onPickCover: { url in vm.updateCover(bookId: editWrap.book.bookId, imageUrl: url) },
                        onSave: { t, a, d, g in vm.saveBookMetadata(bookId: editWrap.book.bookId, title: t, author: a, description: d, groupName: g) },
                        onDismiss: { vm.editingBook = nil }
                    )
                }
            }
        )
        #if os(iOS)
        .background(
            Color.clear.sheet(item: $vm.pendingExportFile) { exported in
                IosBookShareSheet(url: exported.url) { completed in
                    vm.finishIosExport(file: exported, completed: completed)
                }
            }
        )
        #endif
    }

    private var groupFilterMenu: some View {
        #if os(macOS)
        Button {
            showMacGroupPopover.toggle()
        } label: {
            macToolbarIcon(vm.groupFilter != nil ? "folder.fill" : "folder")
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showMacGroupPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                macPopoverOptionRow(
                    title: L10n.string("filter_all"),
                    isSelected: vm.groupFilter == nil
                ) {
                    showMacGroupPopover = false
                    vm.onGroupFilterSelected(nil)
                }
                ForEach(vm.groups, id: \.self) { grp in
                    macPopoverOptionRow(
                        title: grp,
                        isSelected: vm.groupFilter == grp
                    ) {
                        showMacGroupPopover = false
                        vm.onGroupFilterSelected(grp)
                    }
                }
            }
            .padding(6)
        }
        .accessibilityLabel(L10n.string("library_shelf_filter_desc"))
        #else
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
            Image(systemName: vm.groupFilter != nil ? "folder.fill" : "folder")
        }
        .readerToolbarMenuStyle()
        .accessibilityLabel(L10n.string("library_shelf_filter_desc"))
        #endif
    }

    private var sortMenu: some View {
        #if os(macOS)
        Button {
            showMacSortPopover.toggle()
        } label: {
            macToolbarIcon("arrow.up.arrow.down")
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showMacSortPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sortOptions, id: \.key) { opt in
                    macPopoverOptionRow(
                        title: L10n.string(opt.l10nKey),
                        isSelected: vm.sortMode == opt.key
                    ) {
                        showMacSortPopover = false
                        vm.onSortModeChanged(opt.key)
                    }
                }
            }
            .padding(6)
        }
        .accessibilityLabel(L10n.string("library_sort"))
        #else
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
            Image(systemName: "arrow.up.arrow.down")
        }
        .readerToolbarMenuStyle()
        .accessibilityLabel(L10n.string("library_sort"))
        #endif
    }

    #if os(macOS)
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
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(AppTheme.surfaceLow(colorScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(AppTheme.outlineVariant(colorScheme), lineWidth: 1)
                )
        )
    }

    private func macToolbarIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .regular))
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
    }

    private func macPopoverOptionRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 140, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var macToolbarActions: some View {
        HStack(spacing: 4) {
            groupFilterMenu
                .frame(width: 32, height: 32)
                .help(L10n.string("library_shelf_filter_desc"))

            sortMenu
                .frame(width: 32, height: 32)
                .help(L10n.string("library_sort"))

            Button {
                showFileImporter = true
            } label: {
                macToolbarIcon("plus")
            }
            .buttonStyle(.plain)
            .help(L10n.string("library_add_books"))

            Button(action: onOpenSettings) {
                macToolbarIcon("gearshape")
            }
            .buttonStyle(.plain)
            .help(L10n.string("nav_settings"))
        }
        .foregroundColor(AppTheme.onSurface(colorScheme))
    }
    #endif

    private var emptyState: some View {
        let hasActiveFilter = !vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.groupFilter != nil
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 46))
                .foregroundColor(.secondary)
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_title" : "library_empty_title"))
                .font(.title3.weight(.semibold))
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_desc" : "library_empty_desc"))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if !hasActiveFilter {
                Button {
                    showFileImporter = true
                } label: {
                    Text(L10n.string("library_empty_import_btn"))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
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
    var bookZoomNamespace: Namespace.ID
    var onOpen: () -> Void
    var onDetails: () -> Void
    var onExport: () -> Void
    var onDelete: () -> Void

    var body: some View {
        Button(action: onOpen) {
            coverView
        }
        .buttonStyle(BookCover3DPressStyle(isDark: colorScheme == .dark))
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var coverView: some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            BookCoverView(book: book)
                .matchedTransitionSource(id: book.bookId, in: bookZoomNamespace)
        } else {
            BookCoverView(book: book)
        }
        #else
        BookCoverView(book: book)
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: BookCoverFramesKey.self,
                        value: [book.bookId: geo.frame(in: .named("readerRootSpace"))]
                    )
                }
            )
        #endif
    }

    @ViewBuilder
    private var menuItems: some View {
        Button(L10n.string("library_action_details"), action: onDetails)
        Button(L10n.string("library_action_export"), action: onExport)
        Divider()
        Button(L10n.string("library_action_delete"), role: .destructive, action: onDelete)
    }
}

private struct BookCover3DPressStyle: ButtonStyle {
    let isDark: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .shadow(
                color: Color.black.opacity(isDark ? (pressed ? 0.36 : 0.48) : (pressed ? 0.16 : 0.22)),
                radius: pressed ? 7 : 12,
                x: pressed ? 2 : 0,
                y: pressed ? 4 : 7
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.28 : 0.10),
                radius: 3,
                x: 0,
                y: 2
            )
            .scaleEffect(pressed ? 0.97 : 1.0)
            .rotation3DEffect(
                .degrees(pressed ? -7.0 : 0.0),
                axis: (x: 0, y: 1, z: 0),
                anchor: .leading,
                perspective: 0.45
            )
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: pressed)
    }
}

#if os(iOS)
/// Presents UIKit's `UIDocumentPickerViewController` directly so sibling `.sheet` modifiers
/// and swipe-dismissal edge cases never shadow or wedge SwiftUI's file importer on iOS.
struct IosDocumentPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> PickerHostController {
        PickerHostController()
    }

    func updateUIViewController(_ uiViewController: PickerHostController, context: Context) {
        context.coordinator.parent = self
        if isPresented {
            context.coordinator.presentIfNeeded(from: uiViewController)
        } else if context.coordinator.isPresenting, let active = context.coordinator.activePicker, active.presentingViewController != nil {
            active.dismiss(animated: true)
            context.coordinator.finishPresentation(urls: nil)
        }
    }

    final class PickerHostController: UIViewController {
        override func loadView() {
            let v = UIView()
            v.backgroundColor = .clear
            v.isUserInteractionEnabled = false
            self.view = v
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var parent: IosDocumentPickerPresenter
        var isPresenting = false
        weak var activePicker: UIDocumentPickerViewController?
        private var pendingRetryWork: DispatchWorkItem?

        init(parent: IosDocumentPickerPresenter) {
            self.parent = parent
        }

        func presentIfNeeded(from host: UIViewController, allowRetry: Bool = true) {
            guard parent.isPresented, !isPresenting else { return }
            guard host.view.window != nil else {
                if allowRetry {
                    scheduleRetry(from: host, delay: 0.15)
                } else {
                    parent.isPresented = false
                }
                return
            }

            var top = host
            while let presented = top.presentedViewController {
                if presented.isBeingDismissed {
                    if allowRetry {
                        scheduleRetry(from: host, delay: 0.25)
                    } else {
                        parent.isPresented = false
                    }
                    return
                }
                if presented === activePicker {
                    return
                }
                top = presented
            }

            pendingRetryWork?.cancel()
            pendingRetryWork = nil

            let picker = UIDocumentPickerViewController(forOpeningContentTypes: parent.contentTypes, asCopy: true)
            picker.allowsMultipleSelection = parent.allowsMultipleSelection
            picker.delegate = self
            picker.presentationController?.delegate = self

            isPresenting = true
            activePicker = picker
            top.present(picker, animated: true)

            if picker.presentingViewController == nil {
                finishPresentation(urls: nil)
            }
        }

        private func scheduleRetry(from host: UIViewController, delay: TimeInterval) {
            pendingRetryWork?.cancel()
            let work = DispatchWorkItem { [weak self, weak host] in
                guard let self, let host else { return }
                self.pendingRetryWork = nil
                self.presentIfNeeded(from: host, allowRetry: false)
            }
            pendingRetryWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        func finishPresentation(urls: [URL]?) {
            pendingRetryWork?.cancel()
            pendingRetryWork = nil
            let picked = urls
            isPresenting = false
            activePicker = nil
            if parent.isPresented {
                parent.isPresented = false
            }
            if let picked, !picked.isEmpty {
                parent.onPick(picked)
            }
        }

        nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            Task { @MainActor [weak self] in
                self?.finishPresentation(urls: urls)
            }
        }

        nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            Task { @MainActor [weak self] in
                self?.finishPresentation(urls: nil)
            }
        }

        nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            Task { @MainActor [weak self] in
                self?.finishPresentation(urls: nil)
            }
        }
    }
}

private struct IosBookShareSheet: UIViewControllerRepresentable {
    let url: URL
    var onComplete: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onComplete(completed)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

private extension View {
    @ViewBuilder
    func readerToolbarMenuStyle() -> some View {
        #if os(macOS)
        self
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        #else
        self
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    func iosCircleChromeSurface() -> some View {
        self.background(Circle().fill(Color(uiColor: .secondarySystemFill)))
    }

    @ViewBuilder
    func iosFloatingMenuSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if #available(iOS 26.0, *) {
            self
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
                .shadow(color: Color.black.opacity(0.24), radius: 22, y: 10)
        } else {
            self
                .background(
                    shape
                        .fill(.regularMaterial)
                        .overlay(shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                )
                .clipShape(shape)
                .shadow(color: Color.black.opacity(0.20), radius: 20, y: 8)
        }
    }

    @ViewBuilder
    func readerCompactPopover() -> some View {
        if #available(iOS 16.4, *) {
            self.presentationCompactAdaptation(.popover)
        } else {
            self
        }
    }
    #endif
}

#if os(iOS)
private struct LibraryCirclePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
#endif

#if os(iOS)
/// Compact label above the grid naming the shelf in view and how many books it
/// currently shows, e.g. "All(10)".
private struct LibraryShelfCaption: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 0) {
            Text(name)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
            Text("(\(count))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

private struct LibraryOverflowPopoverContent: View {
    let groups: [String]
    let allBookCount: Int
    let ungroupedCount: Int
    let groupCounts: [String: Int]
    let selectedGroup: String?
    let ungroupedSelected: Bool
    let sortMode: String
    var onSelectGroup: (String?) -> Void
    var onSelectUngrouped: () -> Void
    var onSelectSort: (String) -> Void
    var onImportBooks: () -> Void
    var onOpenSettings: () -> Void
    var onOpenVocabularyBook: () -> Void = {}

    @State private var expandedSection: ExpandedSection? = nil

    private enum ExpandedSection {
        case shelf
        case sort
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    expandedSection = (expandedSection == .shelf) ? nil : .shelf
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: selectedGroup != nil || ungroupedSelected ? "folder.fill" : "folder")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(selectedGroup != nil || ungroupedSelected ? Color.accentColor : Color.primary)
                        .frame(width: 20)
                    Text(selectedGroup ?? (ungroupedSelected ? L10n.string("filter_ungrouped") : L10n.string("library_shelf_filter_desc")))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expandedSection == .shelf ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expandedSection == .shelf {
                LibraryShelfFilterList(
                    groups: groups,
                    allBookCount: allBookCount,
                    ungroupedCount: ungroupedCount,
                    groupCounts: groupCounts,
                    selectedGroup: selectedGroup,
                    ungroupedSelected: ungroupedSelected,
                    indentLeading: true,
                    onSelect: onSelectGroup,
                    onSelectUngrouped: onSelectUngrouped
                )
                .clipped()
                .transition(.opacity)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    expandedSection = (expandedSection == .sort) ? nil : .sort
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 20)
                    Text(L10n.string("library_sort"))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expandedSection == .sort ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expandedSection == .sort {
                LibrarySortList(
                    sortMode: sortMode,
                    indentLeading: true,
                    onSelect: onSelectSort
                )
                .clipped()
                .transition(.opacity)
            }

            Divider()
                .padding(.vertical, 4)
                .padding(.horizontal, 12)

            Button(action: onImportBooks) {
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 20)
                    Text(L10n.string("library_add_books"))
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onOpenVocabularyBook) {
                HStack(spacing: 10) {
                    Image(systemName: "book")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 20)
                    Text(L10n.string("nav_vocabulary_book"))
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onOpenSettings) {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 20)
                    Text(L10n.string("nav_settings"))
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 8)
        .frame(width: 240)
        .clipped()
    }
}

private struct LibraryShelfFilterList: View {
    let groups: [String]
    let allBookCount: Int
    let ungroupedCount: Int
    let groupCounts: [String: Int]
    let selectedGroup: String?
    let ungroupedSelected: Bool
    var indentLeading: Bool = false
    var onSelect: (String?) -> Void
    var onSelectUngrouped: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            shelfRow(
                title: L10n.string("filter_all"),
                count: allBookCount,
                isSelected: selectedGroup == nil && !ungroupedSelected
            ) {
                onSelect(nil)
            }
            ForEach(groups, id: \.self) { grp in
                shelfRow(
                    title: grp,
                    count: groupCounts[grp] ?? 0,
                    isSelected: !ungroupedSelected && selectedGroup == grp
                ) {
                    onSelect(grp)
                }
            }
            shelfRow(
                title: L10n.string("filter_ungrouped"),
                count: ungroupedCount,
                isSelected: ungroupedSelected
            ) {
                onSelectUngrouped()
            }
        }
    }

    private func shelfRow(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("\(title)(\(count))")
                    .font(indentLeading ? .subheadline.weight(isSelected ? .semibold : .regular) : .body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 12)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.leading, indentLeading ? 44 : 16)
            .padding(.trailing, 16)
            .padding(.vertical, indentLeading ? 9 : 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LibrarySortList: View {
    let sortMode: String
    var indentLeading: Bool = false
    var onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sortOptions, id: \.key) { opt in
                let isSelected = sortMode == opt.key
                Button {
                    onSelect(opt.key)
                } label: {
                    HStack(spacing: 10) {
                        Text(L10n.string(opt.l10nKey))
                            .font(indentLeading ? .subheadline.weight(isSelected ? .semibold : .regular) : .body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(.leading, indentLeading ? 44 : 16)
                    .padding(.trailing, 16)
                    .padding(.vertical, indentLeading ? 9 : 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
#endif
