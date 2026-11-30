import CoreGraphics
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct ExportedBookFile: Identifiable {
    let id = UUID()
    let url: URL
    let filename: String
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published var books: [BookSummaryDto] = []
    @Published var allBooksSnapshot: [BookSummaryDto] = []
    @Published var groups: [String] = []
    @Published var searchQuery: String = ""
    @Published var groupFilter: String? = nil
    @Published var sortMode: String = "updated_desc"
    @Published var isLoading: Bool = true
    @Published var isRefreshing: Bool = false
    @Published var isImporting: Bool = false
    @Published var isSyncing: Bool = false
    @Published var cloudSyncEnabled: Bool = false
    @Published var downloadingBookId: String? = nil
    @Published var downloadBytes: Int64 = 0
    @Published var downloadTotalBytes: Int64? = nil
    @Published var snackbarMessage: String? = nil

    @Published var editingBook: BookSummaryDto? = nil
    @Published var deletingBook: BookSummaryDto? = nil
    @Published var previewBook: BookSummaryDto? = nil
    @Published var previewToc: [TocItemDto] = []
    @Published var previewSnippet: String? = nil
    @Published var previewPdfData: (width: Int, height: Int, rgba: Data)? = nil
    @Published var previewLoading: Bool = false
    @Published var previewError: String? = nil
    @Published var pendingExportFile: ExportedBookFile? = nil

    private let legacyGroupDefaultsKey = "reader.library.selected_group"
    private var lastAppliedShelfUpdatedAt: Int64 = 0

    init() {
        if let legacy = UserDefaults.standard.string(forKey: legacyGroupDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty
        {
            groupFilter = legacy
        }
        refreshLibrary(applyRemoteShelfState: true)
    }

    func refreshLibrary(applyRemoteShelfState: Bool = false, animated: Bool = false) {
        Task {
            await performRefreshLibrary(applyRemoteShelfState: applyRemoteShelfState, animated: animated)
        }
    }

    private func performRefreshLibrary(applyRemoteShelfState: Bool = false, animated: Bool = false) async {
        if books.isEmpty {
            isLoading = true
        }
        if applyRemoteShelfState {
            await applyShelfState()
        }
        let querySnapshot = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupSnapshot = groupFilter
        let sortSnapshot = sortMode
        do {
            let engine = try ReaderEngineHolder.shared.engine()
            let fetchedGroups = try await engine.listGroups()
            let effectiveGroup = groupSnapshot.flatMap { fetchedGroups.contains($0) ? $0 : nil }
            let filter = LibraryFilterDto(
                search: querySnapshot.isEmpty ? nil : querySnapshot,
                format: nil,
                status: nil,
                groupName: effectiveGroup,
                sort: sortSnapshot
            )
            let fetchedBooks = try await engine.listBooksFiltered(filter: filter)
            let fetchedAllBooks: [BookSummaryDto]
            if querySnapshot.isEmpty && effectiveGroup == nil {
                fetchedAllBooks = fetchedBooks
            } else {
                fetchedAllBooks = (try? await engine.listBooks(query: nil)) ?? fetchedBooks
            }
            let syncOn = await WebDavActions.isCloudSyncEnabled()

            if animated && !self.books.isEmpty {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    self.books = fetchedBooks
                }
            } else {
                self.books = fetchedBooks
            }
            self.allBooksSnapshot = fetchedAllBooks
            self.groups = fetchedGroups
            if self.groupFilter == groupSnapshot {
                self.groupFilter = effectiveGroup
            }
            self.cloudSyncEnabled = syncOn
            if let pb = self.previewBook, let updated = fetchedBooks.first(where: { $0.bookId == pb.bookId }) {
                self.previewBook = updated
            }
            self.isLoading = false
        } catch {
            self.isLoading = false
            self.snackbarMessage = L10n.format("library_load_failed_fmt", error.localizedDescription)
        }
    }

    private func applyShelfState() async {
        guard let shelf = try? await ReaderEngineHolder.shared.engine().loadShelfState() else { return }
        if shelf.updatedAt == 0 {
            if let legacy = UserDefaults.standard.string(forKey: legacyGroupDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !legacy.isEmpty
            {
                persistShelfState()
            }
            return
        }
        if shelf.updatedAt <= lastAppliedShelfUpdatedAt { return }
        lastAppliedShelfUpdatedAt = shelf.updatedAt
        groupFilter = shelf.selectedGroup
        if let s = shelf.sortMode { sortMode = s }
    }

    private func persistShelfState() {
        let g = groupFilter
        let s = sortMode
        Task {
            if let saved = try? await ReaderEngineHolder.shared.engine().saveShelfState(
                selectedGroup: g,
                sortMode: s,
                isGridView: true
            ) {
                self.lastAppliedShelfUpdatedAt = saved.updatedAt
            }
        }
    }

    func onSearchQueryChanged(_ query: String) {
        searchQuery = query
        refreshLibrary()
    }

    func onGroupFilterSelected(_ group: String?) {
        let normalized = group?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalGroup = (normalized?.isEmpty == false) ? normalized : nil
        if let finalGroup {
            UserDefaults.standard.set(finalGroup, forKey: legacyGroupDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: legacyGroupDefaultsKey)
        }
        groupFilter = finalGroup
        persistShelfState()
        refreshLibrary()
    }

    func onSortModeChanged(_ mode: String) {
        sortMode = mode
        persistShelfState()
        refreshLibrary(animated: true)
    }

    func pullToRefresh() async {
        guard !isSyncing, !isRefreshing else { return }
        isRefreshing = true
        defer { self.isRefreshing = false }
        do {
            let cfg = try await WebDavActions.loadConfig()
            if cfg.enabled && !cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isSyncing = true
                defer { self.isSyncing = false }
                let res = try await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
                WebDavActions.recordFullSyncCompleted()
                var msg = L10n.format(
                    "library_sync_done_fmt",
                    Int(res.booksAdded),
                    Int(res.statesUploaded),
                    Int(res.statesDownloaded)
                )
                if !res.conflicts.isEmpty {
                    msg += L10n.format("library_sync_conflicts_fmt", res.conflicts.count)
                }
                if !res.failures.isEmpty {
                    msg += L10n.format("library_sync_failures_fmt", res.failures.count)
                }
                self.snackbarMessage = msg
                await self.performRefreshLibrary(applyRemoteShelfState: true, animated: true)
            } else {
                await self.performRefreshLibrary(applyRemoteShelfState: false, animated: true)
            }
        } catch {
            self.snackbarMessage = L10n.format("library_sync_failed_fmt", error.localizedDescription)
        }
    }

    func syncWebDav() {
        guard !isSyncing else { return }
        isSyncing = true
        Task {
            defer { self.isSyncing = false }
            do {
                let cfg = try await WebDavActions.loadConfig()
                if !cfg.enabled || cfg.serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.snackbarMessage = L10n.string("library_sync_not_configured")
                    return
                }
                let res = try await ReaderEngineHolder.shared.engine().syncWebdav(cfg: cfg)
                WebDavActions.recordFullSyncCompleted()
                var msg = L10n.format(
                    "library_sync_done_fmt",
                    Int(res.booksAdded),
                    Int(res.statesUploaded),
                    Int(res.statesDownloaded)
                )
                if !res.conflicts.isEmpty {
                    msg += L10n.format("library_sync_conflicts_fmt", res.conflicts.count)
                }
                if !res.failures.isEmpty {
                    msg += L10n.format("library_sync_failures_fmt", res.failures.count)
                }
                self.snackbarMessage = msg
                self.refreshLibrary(applyRemoteShelfState: true)
            } catch {
                self.snackbarMessage = L10n.format("library_sync_failed_fmt", error.localizedDescription)
            }
        }
    }

    func importUrls(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        isImporting = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (Int, String?) in
                guard let engine = try? ReaderEngineHolder.shared.engine() else {
                    return (0, L10n.string("library_unknown_error"))
                }
                let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reader_import", isDirectory: true)
                try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                var count = 0
                var lastErr: String? = nil

                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let filename = url.lastPathComponent.isEmpty ? "book.txt" : url.lastPathComponent
                    let tmpFile = tmpDir.appendingPathComponent("\(UUID().uuidString)_\(filename)")
                    defer { try? FileManager.default.removeItem(at: tmpFile) }
                    do {
                        let data = try Data(contentsOf: url)
                        try data.write(to: tmpFile, options: .atomic)
                        _ = try await engine.importBook(sourcePath: tmpFile.path, originalFilename: filename)
                        count += 1
                    } catch {
                        lastErr = error.localizedDescription
                    }
                }
                return (count, lastErr)
            }.value

            self.isImporting = false
            let (count, err) = outcome
            if count > 0 && err == nil {
                self.snackbarMessage = L10n.format("library_imported_ok_fmt", count)
            } else if count > 0 {
                self.snackbarMessage = L10n.format("library_imported_partial_fmt", count, err ?? "")
            } else {
                self.snackbarMessage = L10n.format("library_import_failed_fmt", err ?? L10n.string("library_unknown_error"))
            }
            self.refreshLibrary()
            if count > 0 { WebDavActions.triggerBackgroundSync() }
        }
    }

    func openOrDownloadBook(_ book: BookSummaryDto, onReady: @escaping (BookSummaryDto) -> Void) {
        if book.hasLocalFile {
            onReady(book)
            return
        }
        guard downloadingBookId == nil else { return }
        downloadingBookId = book.bookId
        downloadBytes = 0
        downloadTotalBytes = book.fileSize > 0 ? Int64(book.fileSize) : nil
        let targetId = book.bookId
        Task {
            let pollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    if let engine = try? ReaderEngineHolder.shared.engine(),
                       let prog = engine.getDownloadProgress(bookId: targetId)
                    {
                        self?.downloadBytes = Int64(prog.downloadedBytes)
                        if let tot = prog.totalBytes, tot > 0 {
                            self?.downloadTotalBytes = Int64(tot)
                        }
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
            defer {
                pollTask.cancel()
                self.downloadingBookId = nil
                self.downloadBytes = 0
                self.downloadTotalBytes = nil
            }
            do {
                let updated = try await WebDavActions.downloadBook(bookId: targetId)
                self.refreshLibrary()
                onReady(updated)
            } catch {
                self.snackbarMessage = L10n.format("download_failed_fmt", error.localizedDescription)
            }
        }
    }

    func updateCover(bookId: String, imageUrl: URL) {
        Task {
            do {
                let scoped = imageUrl.startAccessingSecurityScopedResource()
                defer { if scoped { imageUrl.stopAccessingSecurityScopedResource() } }
                let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).img")
                defer { try? FileManager.default.removeItem(at: tmpFile) }
                let data = try Data(contentsOf: imageUrl)
                try data.write(to: tmpFile, options: .atomic)
                let updated = try await ReaderEngineHolder.shared.engine().updateBookCover(
                    bookId: bookId,
                    imagePath: tmpFile.path
                )
                if self.editingBook?.bookId == bookId { self.editingBook = updated }
                if self.previewBook?.bookId == bookId { self.previewBook = updated }
                self.snackbarMessage = L10n.string("library_cover_updated")
                self.refreshLibrary()
                WebDavActions.triggerBackgroundSync()
            } catch {
                self.snackbarMessage = L10n.format("library_cover_failed_fmt", error.localizedDescription)
            }
        }
    }

    func saveBookMetadata(bookId: String, title: String, author: String, description: String?, groupName: String?) {
        let preservedStatus = books.first(where: { $0.bookId == bookId })?.readingStatus ?? "unread"
        let trimmedDesc = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupName?.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let updated = try await ReaderEngineHolder.shared.engine().updateBookMeta(
                    bookId: bookId,
                    title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                    author: author.trimmingCharacters(in: .whitespacesAndNewlines),
                    description: (trimmedDesc?.isEmpty == false) ? trimmedDesc : nil,
                    groupName: (trimmedGroup?.isEmpty == false) ? trimmedGroup : nil,
                    status: preservedStatus
                )
                self.editingBook = nil
                if self.previewBook?.bookId == bookId { self.previewBook = updated }
                self.snackbarMessage = L10n.string("library_meta_updated")
                self.refreshLibrary()
                WebDavActions.triggerBackgroundSync()
            } catch {
                self.snackbarMessage = L10n.format("library_meta_failed_fmt", error.localizedDescription)
            }
        }
    }

    func exportBook(_ book: BookSummaryDto) {
        Task {
            do {
                if !book.hasLocalFile {
                    if book.hasFileOnRemote {
                        let targetId = book.bookId
                        self.downloadingBookId = targetId
                        self.downloadBytes = 0
                        self.downloadTotalBytes = book.fileSize > 0 ? Int64(book.fileSize) : nil
                        let pollTask = Task {
                            while !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 120_000_000)
                                if let prog = try? await ReaderEngineHolder.shared.engine().getDownloadProgress(bookId: targetId) {
                                    self.downloadBytes = Int64(prog.downloadedBytes)
                                    if let t = prog.totalBytes, t > 0 {
                                        self.downloadTotalBytes = Int64(t)
                                    }
                                }
                            }
                        }
                        defer {
                            pollTask.cancel()
                            self.downloadingBookId = nil
                            self.downloadBytes = 0
                            self.downloadTotalBytes = nil
                        }
                        _ = try await WebDavActions.downloadBook(bookId: targetId)
                        self.refreshLibrary()
                    } else {
                        self.snackbarMessage = L10n.string("library_export_not_downloaded")
                        return
                    }
                }

                let info = try await ReaderEngineHolder.shared.engine().getBookExportInfo(bookId: book.bookId)
                let srcUrl = URL(fileURLWithPath: info.localPath)

                #if os(macOS)
                let panel = NSSavePanel()
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = info.suggestedFilename
                let ext = (info.suggestedFilename as NSString).pathExtension
                if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
                    panel.allowedContentTypes = [utType]
                }
                let response = await panel.begin()
                guard response == .OK, let destUrl = panel.url else { return }
                let fm = FileManager.default
                if fm.fileExists(atPath: destUrl.path) {
                    try fm.removeItem(at: destUrl)
                }
                try fm.copyItem(at: srcUrl, to: destUrl)
                self.snackbarMessage = L10n.format("library_export_success_fmt", destUrl.lastPathComponent)
                #else
                let fm = FileManager.default
                let tempDir = fm.temporaryDirectory.appendingPathComponent("reader_export_\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                let tempFile = tempDir.appendingPathComponent(info.suggestedFilename)
                try fm.copyItem(at: srcUrl, to: tempFile)
                self.pendingExportFile = ExportedBookFile(url: tempFile, filename: info.suggestedFilename)
                #endif
            } catch {
                self.snackbarMessage = L10n.format("library_export_failed_fmt", error.localizedDescription)
            }
        }
    }

    func finishIosExport(file: ExportedBookFile, completed: Bool) {
        let dir = file.url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: dir)
        if pendingExportFile?.id == file.id {
            pendingExportFile = nil
        }
        if completed {
            snackbarMessage = L10n.format("library_export_success_fmt", file.filename)
        }
    }

    func startDeleteBook(_ book: BookSummaryDto) {
        deletingBook = book
        Task {
            let enabled = await WebDavActions.isCloudSyncEnabled()
            if self.deletingBook?.bookId == book.bookId {
                self.cloudSyncEnabled = enabled
            }
        }
    }

    func confirmDeleteBook(_ book: BookSummaryDto, deleteLocalFile: Bool, deleteCloudFile: Bool) {
        // Dismiss the delete sheet immediately instead of waiting for remote WebDAV deletion.
        self.deletingBook = nil
        if self.previewBook?.bookId == book.bookId { self.previewBook = nil }
        if AppleTtsPlayer.shared.state.bookId == book.bookId {
            AppleTtsPlayer.shared.stop()
        }
        #if os(macOS)
        MacOpenBookCache.shared.remove(book.bookId)
        NotificationCenter.default.post(
            name: .readerBookDeleted,
            object: nil,
            userInfo: ["bookId": book.bookId]
        )
        #endif
        Task {
            do {
                try await ReaderEngineHolder.shared.engine().deleteBook(
                    bookId: book.bookId,
                    deleteLocalFile: deleteLocalFile,
                    deleteCloud: deleteCloudFile
                )
                self.refreshLibrary()
                var msg = L10n.format("library_removed_fmt", book.title)
                if deleteCloudFile {
                    do {
                        try await WebDavActions.deleteRemoteBook(bookId: book.bookId)
                        msg = L10n.format("library_removed_with_cloud_fmt", book.title)
                    } catch {
                        msg = L10n.format("library_removed_cloud_queued_fmt", book.title)
                    }
                }
                self.snackbarMessage = msg
            } catch {
                self.snackbarMessage = L10n.format("library_remove_failed_fmt", error.localizedDescription)
            }
        }
    }

    func openPreview(_ book: BookSummaryDto) {
        previewBook = book
        previewToc = []
        previewSnippet = nil
        previewPdfData = nil
        previewLoading = true
        previewError = nil

        Task {
            if !book.hasLocalFile {
                self.previewSnippet = L10n.string("library_cloud_download_hint")
                self.previewLoading = false
                return
            }
            do {
                let engine = try ReaderEngineHolder.shared.engine()
                let toc = (try? await engine.getBookToc(bookId: book.bookId)) ?? []
                var snippet: String? = nil
                var pdf: (Int, Int, Data)? = nil

                switch book.format.uppercased() {
                case "TXT":
                    let xhtml = try await engine.getTxtChapterXhtml(bookId: book.bookId, chapterIndex: 0)
                    snippet = stripHtmlForPreview(xhtml)
                case "EPUB":
                    let spine = try await engine.getEpubSpine(bookId: book.bookId)
                    if let first = spine.first {
                        let res = try await engine.readEpubResource(bookId: book.bookId, href: first)
                        if let raw = String(data: res.bytes, encoding: .utf8) {
                            snippet = stripHtmlForPreview(raw)
                        }
                    }
                case "PDF":
                    let page = try await engine.renderPdfPage(bookId: book.bookId, pageIndex: 0, targetWidthPx: 720)
                    pdf = (Int(page.width), Int(page.height), page.rgbaBytes)
                default:
                    break
                }

                guard self.previewBook?.bookId == book.bookId else { return }
                self.previewToc = toc
                self.previewSnippet = snippet
                self.previewPdfData = pdf
                self.previewLoading = false
            } catch {
                guard self.previewBook?.bookId == book.bookId else { return }
                self.previewLoading = false
                self.previewError = error.localizedDescription
            }
        }
    }
}

func stripHtmlForPreview(_ html: String) -> String {
    var s = html
        .replacingOccurrences(of: "(?is)<script[^>]*>.*?</script>", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "(?is)<style[^>]*>.*?</style>", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "&nbsp;", with: " ")
        .replacingOccurrences(of: "&amp;", with: "&")
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if s.count > 260 {
        s = String(s.prefix(260)) + "…"
    }
    return s
}

func makeCGImageFromRgba(width: Int, height: Int, rgba: Data) -> CGImage? {
    guard width > 0, height > 0, rgba.count >= width * height * 4 else { return nil }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}
