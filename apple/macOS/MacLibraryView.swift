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

private let macSidebarWidth: CGFloat = 216

struct MacLibraryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @ObservedObject var vm: LibraryViewModel
    var isReaderOpen: Bool
    var activeReaderTitle: String
    var onOpenBook: (BookSummaryDto) -> Void
    @Binding var showFileImporter: Bool

    @State private var selectedSidebar: MacLibrarySidebarItem = .all
    @State private var showSidebar: Bool = true
    @State private var isDropTargeted = false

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

    /// Computes a fixed column count from the settled target width so sidebar toggling
    /// performs ONE single smooth layout pass rather than 30 intermediate column-count jumps.
    private func gridColumns(for availableWidth: CGFloat) -> [GridItem] {
        let horizontalPadding: CGFloat = 56
        let spacing: CGFloat = 24
        let idealCardWidth: CGFloat = 172
        let usable = max(idealCardWidth, availableWidth - horizontalPadding)
        let count = max(2, Int(((usable + spacing) / (idealCardWidth + spacing)).rounded(.down)))
        return Array(repeating: GridItem(.flexible(minimum: 136, maximum: 200), spacing: spacing, alignment: .top), count: count)
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let targetContentWidth = max(320, totalWidth - (showSidebar ? macSidebarWidth : 0))

            ZStack(alignment: .leading) {
                // Main bookshelf detail canvas anchored to the trailing edge;
                // width snaps once to target while cards glide smoothly into place without intermediate jitter.
                detailCanvas(availableWidth: targetContentWidth)
                    .frame(width: targetContentWidth, height: geo.size.height)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                // Native macOS translucent sidebar sliding smoothly on GPU
                sidebarPanel
                    .frame(width: macSidebarWidth)
                    .frame(maxHeight: .infinity)
                    .offset(x: showSidebar ? 0 : -macSidebarWidth)
                    .opacity(showSidebar ? 1 : 0)
                    .allowsHitTesting(showSidebar)
                    .zIndex(5)
            }
            .animation(.timingCurve(0.25, 0.85, 0.25, 1.0, duration: 0.24), value: showSidebar)
        }
        .navigationTitle(isReaderOpen ? activeReaderTitle : selectedSidebarTitle)
        .navigationSubtitle(isReaderOpen ? "" : bookCountSubtitle)
        .toolbar {
            if !isReaderOpen {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        withAnimation(.timingCurve(0.25, 0.85, 0.25, 1.0, duration: 0.24)) {
                            showSidebar.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .help(L10n.string("mac_reader_sidebar_toggle"))

                    Button {
                        vm.syncWebDav()
                    } label: {
                        MacSyncToolbarIcon(isSpinning: vm.isSyncing)
                    }
                    .disabled(vm.isSyncing)
                    .help(L10n.string("library_quick_sync"))
                }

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

    private var sidebarPanel: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("mac_sidebar_shelves"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 6)

                    MacSidebarRowButton(
                        title: L10n.string("mac_sidebar_all_books"),
                        icon: "books.vertical",
                        count: countFor(.all),
                        isSelected: selectedSidebar == .all
                    ) {
                        selectedSidebar = .all
                    }

                    ForEach(vm.groups, id: \.self) { grp in
                        MacSidebarRowButton(
                            title: grp,
                            icon: "folder",
                            count: countFor(.shelf(grp)),
                            isSelected: selectedSidebar == .shelf(grp)
                        ) {
                            selectedSidebar = .shelf(grp)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacSidebarVisualEffect().ignoresSafeArea())

            Divider()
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

    private func detailCanvas(availableWidth: CGFloat) -> some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            if vm.books.isEmpty && !vm.isLoading {
                emptyStateView
            } else {
                gridBooksView(availableWidth: availableWidth)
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

    private func gridBooksView(availableWidth: CGFloat) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns(for: availableWidth), spacing: 28) {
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
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: vm.books.map(\.bookId))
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

private struct MacSidebarVisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct MacSidebarRowButton: View {
    let title: String
    let icon: String
    let count: Int
    let isSelected: Bool
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if count > 0 {
                    Text("\(count)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor
                            : (isHovering ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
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
                                value: [book.bookId: geo.frame(in: .global)]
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
