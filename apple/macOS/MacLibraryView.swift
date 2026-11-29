import AppKit
import SwiftUI
import UniformTypeIdentifiers

private let macSortOptions: [(key: String, l10nKey: String)] = [
    ("updated_desc", "sort_updated_desc"),
    ("created_desc", "sort_created_desc"),
    ("title_asc", "sort_title_asc"),
    ("author_asc", "sort_author_asc"),
]

private var macSupportedImportTypes: [UTType] {
    var types: [UTType] = [.plainText, .pdf]
    if let epub = UTType(filenameExtension: "epub") {
        types.append(epub)
    }
    return types
}

enum MacLibrarySidebarItem: Hashable {
    case all
    case shelf(String)
}

struct MacLibraryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @ObservedObject var vm: LibraryViewModel
    var isReaderOpen: Bool
    var activeReaderTitle: String
    var onOpenBook: (BookSummaryDto) -> Void
    @Binding var showFileImporter: Bool

    @State private var selectedSidebar: MacLibrarySidebarItem = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isDropTargeted = false

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 152, maximum: 192), spacing: 24, alignment: .top)]
    }

    private var allSnapshot: [BookSummaryDto] {
        vm.allBooksSnapshot.isEmpty ? vm.books : vm.allBooksSnapshot
    }

    private var selectedSidebarTitle: String {
        switch selectedSidebar {
        case .all:
            return L10n.string("mac_sidebar_all_books")
        case .shelf(let grp):
            return grp
        }
    }

    private var bookCountSubtitle: String {
        let count = vm.books.count
        if count == 1 {
            return L10n.string("mac_book_count_single")
        }
        return L10n.format("mac_books_count_fmt", count)
    }

    private func countFor(_ item: MacLibrarySidebarItem) -> Int {
        switch item {
        case .all:
            return allSnapshot.count
        case .shelf(let grp):
            return allSnapshot.filter { $0.groupName == grp }.count
        }
    }

    private var isRefreshingActivity: Bool {
        vm.isImporting || vm.isSyncing
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 192, ideal: 220, max: 260)
        } detail: {
            detailCanvas
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(isReaderOpen ? activeReaderTitle : selectedSidebarTitle)
        .navigationSubtitle(isReaderOpen ? "" : bookCountSubtitle)
        .toolbar {
            if !isReaderOpen {
                ToolbarItemGroup(placement: .automatic) {
                    macToolbarSearchField

                    Menu {
                        ForEach(macSortOptions, id: \.key) { opt in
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
                    .menuIndicator(.hidden)
                    .help(L10n.string("library_sort"))

                    Button {
                        vm.syncWebDav()
                    } label: {
                        MacSyncToolbarIcon(isSpinning: vm.isSyncing)
                    }
                    .disabled(vm.isSyncing)
                    .help(L10n.string("library_quick_sync"))

                    Button {
                        showFileImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help(L10n.string("library_add_books"))

                    Button {
                        openSettings()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .help(L10n.string("nav_settings"))
                }
            }
        }
        .onAppear {
            syncSidebarFromVmGroup()
        }
        .onChange(of: vm.groupFilter) { _ in
            syncSidebarFromVmGroup()
        }
        .onChange(of: selectedSidebar) { newSelection in
            switch newSelection {
            case .shelf(let grp):
                if vm.groupFilter != grp {
                    vm.onGroupFilterSelected(grp)
                }
            case .all:
                if vm.groupFilter != nil {
                    vm.onGroupFilterSelected(nil)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerTriggerSync)) { _ in
            if !isReaderOpen {
                vm.syncWebDav()
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: macSupportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                vm.importUrls(urls)
            }
        }
        .sheet(item: Binding(
            get: { vm.editingBook.map { MacIdentifiableBook($0) } },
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
            get: { vm.deletingBook.map { MacIdentifiableBook($0) } },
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
    }

    private func syncSidebarFromVmGroup() {
        if let grp = vm.groupFilter {
            if selectedSidebar != .shelf(grp) {
                selectedSidebar = .shelf(grp)
            }
        } else if case .shelf = selectedSidebar {
            selectedSidebar = .all
        }
    }

    private var sidebarContent: some View {
        List(selection: $selectedSidebar) {
            Section(L10n.string("mac_sidebar_shelves")) {
                sidebarRow(
                    title: L10n.string("mac_sidebar_all_books"),
                    icon: "books.vertical",
                    count: countFor(.all)
                )
                .tag(MacLibrarySidebarItem.all)

                ForEach(vm.groups, id: \.self) { grp in
                    sidebarRow(title: grp, icon: "folder", count: countFor(.shelf(grp)))
                        .tag(MacLibrarySidebarItem.shelf(grp))
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func sidebarRow(title: String, icon: String, count: Int) -> some View {
        HStack {
            Label(title, systemImage: icon)
                .lineLimit(1)
            Spacer(minLength: 6)
            if count > 0 {
                Text("\(count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var macToolbarSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(
                "",
                text: Binding(
                    get: { vm.searchQuery },
                    set: { vm.onSearchQueryChanged($0) }
                ),
                prompt: Text(L10n.string("library_search_placeholder"))
            )
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .frame(width: 176)

            if !vm.searchQuery.isEmpty {
                Button {
                    vm.onSearchQueryChanged("")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.string("library_clear_search"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
                )
        )
    }

    private var detailCanvas: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            if vm.books.isEmpty && !vm.isLoading {
                emptyStateView
            } else {
                gridBooksView
            }

            // Sleek pull-to-refresh style floating circular indicator (zero layout jump)
            VStack {
                if isRefreshingActivity {
                    MacFloatingRefreshIndicator()
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isRefreshingActivity)
            .allowsHitTesting(false)

            // Smooth GPU-composited trailing Book Details panel (zero LazyVGrid reflow stutter)
            if let splitBook = vm.previewBook {
                HStack(spacing: 0) {
                    Color.black.opacity(0.001)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.20)) {
                                vm.previewBook = nil
                            }
                        }

                    HStack(spacing: 0) {
                        Divider()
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
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.20)) {
                                    vm.previewBook = nil
                                }
                            }
                        )
                    }
                    .frame(width: 316)
                    .background(.regularMaterial)
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 14, x: -4, y: 0)
                }
                .transition(.move(edge: .trailing))
                .zIndex(25)
            }

            if isDropTargeted {
                dropOverlayView
                    .zIndex(30)
            }

            if let downloadingId = vm.downloadingBookId,
               let downloadingBook = allSnapshot.first(where: { $0.bookId == downloadingId })
            {
                downloadingOverlay(for: downloadingBook)
                    .zIndex(35)
            }
        }
        .animation(.easeOut(duration: 0.22), value: vm.previewBook?.bookId)
        .readerToast(message: $vm.snackbarMessage, duration: 2.6, bottomPadding: 18)
    }

    private var gridBooksView: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 28) {
                ForEach(vm.books, id: \.bookId) { book in
                    MacBookGridCard(
                        book: book,
                        isInspected: vm.previewBook?.bookId == book.bookId,
                        onOpen: { vm.openOrDownloadBook(book, onReady: onOpenBook) },
                        onDetails: {
                            withAnimation(.easeOut(duration: 0.22)) {
                                vm.openPreview(book)
                            }
                        },
                        onEdit: { vm.editingBook = book },
                        onDelete: { vm.startDeleteBook(book) }
                    )
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: vm.books.map(\.bookId))
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 32)
        }
    }

    private var emptyStateView: some View {
        let hasActiveFilter = !vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedSidebar != .all
        return VStack(spacing: 12) {
            Spacer()
            Image(systemName: "books.vertical")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_title" : "library_empty_title"))
                .font(.title3.weight(.semibold))
            Text(L10n.string(hasActiveFilter ? "library_empty_filtered_desc" : "library_empty_desc"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if !hasActiveFilter {
                Button {
                    showFileImporter = true
                } label: {
                    Label(L10n.string("library_empty_import_btn"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 6)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dropOverlayView: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(Color.accentColor)
                .padding(24)
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(L10n.string("mac_drop_to_import"))
                    .font(.headline)
            }
        }
        .allowsHitTesting(false)
    }

    private func downloadingOverlay(for book: BookSummaryDto) -> some View {
        let total = vm.downloadTotalBytes.flatMap { $0 > 0 ? $0 : nil }
        let fraction: Double? = total.map { min(1.0, max(0.0, Double(vm.downloadBytes) / Double($0))) }
        return ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(book.title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(L10n.string("downloading_from_cloud"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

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
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                    Spacer()

                    if let fraction {
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                    }
                }
            }
            .padding(20)
            .frame(width: 280)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                    )
            )
            .shadow(color: Color.black.opacity(0.22), radius: 18, y: 6)
        }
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

private struct MacSyncToolbarIcon: View {
    let isSpinning: Bool
    @State private var angle: Double = 0

    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .rotationEffect(.degrees(angle))
            .onAppear {
                updateSpin(isSpinning)
            }
            .onChange(of: isSpinning) { spinning in
                updateSpin(spinning)
            }
    }

    private func updateSpin(_ spinning: Bool) {
        if spinning {
            angle = 0
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                angle = 360
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                angle = 0
            }
        }
    }
}

private struct MacFloatingRefreshIndicator: View {
    var body: some View {
        ProgressView()
            .progressViewStyle(.circular)
            .controlSize(.small)
            .frame(width: 32, height: 32)
            .background(
                Circle()
                    .fill(.regularMaterial)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
            )
    }
}

private struct MacIdentifiableBook: Identifiable {
    let book: BookSummaryDto
    var id: String { book.bookId }
    init(_ book: BookSummaryDto) { self.book = book }
}

private struct MacBookGridCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    let isInspected: Bool
    var onOpen: () -> Void
    var onDetails: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                BookCoverView(book: book)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: BookCoverFramesKey.self,
                                value: [book.bookId: geo.frame(in: .named("readerRootSpace"))]
                            )
                        }
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isInspected
                                    ? Color.accentColor
                                    : (isHovering ? Color.primary.opacity(0.22) : Color.clear),
                                lineWidth: isInspected ? 2.5 : 1
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.34 : 0.13),
                        radius: 6,
                        x: 0,
                        y: 3
                    )
                    .scaleEffect(isHovering ? 1.02 : 1.0)
                    .animation(.easeOut(duration: 0.14), value: isHovering)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture(perform: onOpen)

                if isHovering {
                    Menu {
                        contextMenuItems
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Circle().fill(Color.black.opacity(0.45)))
                            )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(8)
                    .transition(.opacity)
                }
            }

            // Strictly fixed-height metadata block so every book in the same row aligns identically.
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)

                Text(book.author.isEmpty ? " " : book.author)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                progressFooter
                    .frame(height: 14)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 2)
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            contextMenuItems
        }
    }

    @ViewBuilder
    private var progressFooter: some View {
        let hasProgress = book.progressFraction > 0.001
        let frac = min(1.0, max(0.0, book.progressFraction))
        if hasProgress {
            HStack(spacing: 6) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                        Capsule(style: .continuous)
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: max(4, geo.size.width * CGFloat(frac)))
                    }
                }
                .frame(height: 3.5)

                Text("\(Int((frac * 100).rounded()))%")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else {
            Text(L10n.string("mac_book_unread"))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button {
            onOpen()
        } label: {
            Label(L10n.string("mac_book_open"), systemImage: "book.open")
        }
        Button {
            onDetails()
        } label: {
            Label(L10n.string("library_action_details"), systemImage: "info.circle")
        }
        Button {
            onEdit()
        } label: {
            Label(L10n.string("library_action_edit"), systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) {
            onDelete()
        } label: {
            Label(L10n.string("library_action_delete"), systemImage: "trash")
        }
    }
}
