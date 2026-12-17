import CoreGraphics
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Upper bound for import file names in UTF-8 bytes. The engine keeps only the basename but
/// persists it as metadata that is synced and later reused as a suggested export name, so it is
/// capped well below the 255-byte file-name limit of the platforms it travels to.
let maxImportFilenameBytes = 200

private let knownImportExtensions: Set<String> = [".txt", ".epub", ".pdf"]

/// Mirrors the Android import-name sanitizer: replaces path separators and file-illegal
/// characters, infers a missing extension, then caps the stem at `maxBytes - extension length`
/// UTF-8 bytes without splitting a code point.
func sanitizedImportFilename(_ rawName: String, maxBytes: Int = maxImportFilenameBytes) -> String {
    let basename = rawName.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    let mapped = String(basename.trimmingCharacters(in: .whitespacesAndNewlines).map { ch in
        ch.unicodeScalars.contains { $0.value < 0x20 } || "\\:*?\"<>|".contains(ch) ? "_" : ch
    })
    let base = mapped.isEmpty ? "imported_book" : mapped
    let existingExt = knownImportExtensions.first { base.lowercased().hasSuffix($0) }
    let ext = existingExt ?? ".txt"
    let stemSource = existingExt.map { String(base.dropLast($0.count)) } ?? base
    let budget = max(maxBytes - ext.utf8.count, 0)
    var used = 0
    var stem = ""
    for ch in stemSource {
        let bytes = String(ch).utf8.count
        if used + bytes > budget { break }
        stem.append(ch)
        used += bytes
    }
    return (stem.isEmpty ? "imported_book" : stem) + ext
}

/// Name for a custom font/texture import. The Rust engine rejects the file unless the path carries
/// a supported extension, so callers must keep the extension for the temp file; the same name is
/// stored as the asset's display name.
func sanitizedAssetImportName(kind: String, rawName: String, maxBytes: Int = maxImportFilenameBytes) -> String {
    let basename = rawName.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
    let mapped = String(basename.trimmingCharacters(in: .whitespacesAndNewlines).map { ch in
        ch.unicodeScalars.contains { $0.value < 0x20 } || "\\:*?\"<>|".contains(ch) ? "_" : ch
    })
    let fallback = kind == "font" ? ".ttf" : ".png"
    let base = mapped.isEmpty ? "custom\(fallback)" : mapped
    let hasExtension = base.lastIndex(of: ".").map { base.distance(from: base.startIndex, to: $0) > 0 } ?? false
    return truncateFilename(base + (hasExtension ? "" : fallback), maxBytes: maxBytes)
}

/// Truncates `name` to `maxBytes` UTF-8 bytes, keeping a trailing extension when present.
private func truncateFilename(_ name: String, maxBytes: Int) -> String {
    guard name.utf8.count > maxBytes else { return name }
    var keptExt = ""
    var stem = name
    if let dot = name.lastIndex(of: "."), dot > name.startIndex {
        let ext = String(name[dot...])
        let extBody = ext.dropFirst()
        if (1...10).contains(extBody.count), extBody.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            keptExt = ext
            stem = String(name[..<dot])
        }
    }
    let budget = max(maxBytes - keptExt.utf8.count, 0)
    var used = 0
    var out = ""
    for ch in stem {
        let bytes = String(ch).utf8.count
        if used + bytes > budget { break }
        out.append(ch)
        used += bytes
    }
    return out + keptExt
}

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
    /// When true, the library lists every book that does not belong to any shelf.
    @Published var ungroupedFilter: Bool = false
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
    @Published var pendingExportFile: ExportedBookFile? = nil

    private let legacyGroupDefaultsKey = "reader.library.selected_group"

    /// Number of books per shelf, derived from the unfiltered snapshot so the
    /// counts never change with the active search or shelf selection.
    var shelfBookCounts: [String: Int] {
        Dictionary(grouping: allBooksSnapshot, by: { $0.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" })
            .mapValues(\.count)
    }

    /// Unfiltered list backing the sidebar counts. Falls back to `books` before the
    /// first snapshot has been assigned (e.g. while the library is still loading).
    private var countSnapshot: [BookSummaryDto] {
        allBooksSnapshot.isEmpty ? books : allBooksSnapshot
    }

    /// Label of the shelf currently being shown: the selected shelf, "No Shelf",
    /// or "All". Used by the shelf caption above the grid.
    var currentShelfName: String {
        if ungroupedFilter { return L10n.string("filter_ungrouped") }
        if let groupFilter { return groupFilter }
        return L10n.string("filter_all")
    }

    /// Number of books that do not belong to any shelf.
    var ungroupedBookCount: Int {
        countSnapshot.filter {
            ($0.groupName?.trimmingCharacters(in: .whitespacesAndNewlines)).map(\.isEmpty) ?? true
        }.count
    }

    private var lastAppliedShelfUpdatedAt: Int64 = 0
    private var activeDownloadTask: Task<Void, Never>? = nil
    private var cancelledDownloadBookId: String? = nil
    private var searchDebounceTask: Task<Void, Never>? = nil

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
        let ungroupedSnapshot = ungroupedFilter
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
                ungroupedOnly: ungroupedSnapshot,
                sort: sortSnapshot
            )
            let fetchedBooks = try await engine.listBooksFiltered(filter: filter)
            // Always derive the sidebar counts from an unfiltered snapshot; the filtered list
            // must never be used here or the other shelves' counts would drop to zero.
            let fetchedAllBooks: [BookSummaryDto]
            if let snapshot = try? await engine.listBooks(query: nil) {
                fetchedAllBooks = snapshot
            } else {
                fetchedAllBooks = self.allBooksSnapshot.isEmpty ? fetchedBooks : self.allBooksSnapshot
            }
            let syncOn = await CloudSyncActions.isCloudSyncEnabled()

            if animated && !self.books.isEmpty {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    self.books = fetchedBooks
                }
            } else {
                self.books = fetchedBooks
            }
            self.allBooksSnapshot = fetchedAllBooks
            self.groups = fetchedGroups
            if self.groupFilter == groupSnapshot && self.ungroupedFilter == ungroupedSnapshot {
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
        searchDebounceTask?.cancel()
        searchDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self.refreshLibrary()
        }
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
        ungroupedFilter = false
        persistShelfState()
        refreshLibrary()
    }

    /// Selects the pseudo-shelf that lists every book not assigned to any shelf.
    func onUngroupedFilterSelected() {
        UserDefaults.standard.removeObject(forKey: legacyGroupDefaultsKey)
        groupFilter = nil
        ungroupedFilter = true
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
            let cfg = try await CloudSyncActions.loadConfig()
            if cfg.enabled && CloudSyncActions.isSyncConfigured(cfg) {
                isSyncing = true
                defer { self.isSyncing = false }
                let res = try await ReaderEngineHolder.shared.engine().syncCloud(cfg: cfg)
                CloudSyncActions.recordFullSyncCompleted()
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

    func syncCloud() {
        guard !isSyncing else { return }
        isSyncing = true
        Task {
            defer { self.isSyncing = false }
            do {
                guard let res = try await CloudSyncActions.runManualFullSync() else {
                    self.snackbarMessage = L10n.string("library_sync_not_configured")
                    return
                }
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
                    // The engine only reads these bytes and stores the book as `{bookId}.{ext}`,
                    // so a fixed-length temp name keeps long book names (which overflowed the
                    // file-name limit) out of the path.
                    let tmpFile = tmpDir.appendingPathComponent("import_\(UUID().uuidString).tmp")
                    defer { try? FileManager.default.removeItem(at: tmpFile) }
                    do {
                        try copyFileStreaming(from: url, to: tmpFile)
                        let engineName = sanitizedImportFilename(filename)
                        _ = try await engine.importBook(sourcePath: tmpFile.path, originalFilename: engineName)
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
            if count > 0 { CloudSyncActions.triggerBackgroundSync() }
        }
    }

    func cancelDownload() {
        guard let targetId = downloadingBookId else { return }
        cancelledDownloadBookId = targetId
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadingBookId = nil
        downloadBytes = 0
        downloadTotalBytes = nil
        Task {
            try? await ReaderEngineHolder.shared.engine().cancelDownload(bookId: targetId)
        }
    }

    private func downloadBookFromCloud(_ book: BookSummaryDto) async throws -> BookSummaryDto? {
        let targetId = book.bookId
        cancelledDownloadBookId = nil
        downloadingBookId = targetId
        downloadBytes = 0
        downloadTotalBytes = book.fileSize > 0 ? Int64(book.fileSize) : nil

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

        #if os(iOS)
        final class BackgroundTaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var id: UIBackgroundTaskIdentifier = .invalid
            func set(_ newId: UIBackgroundTaskIdentifier) {
                lock.lock()
                id = newId
                lock.unlock()
            }
            func end() {
                lock.lock()
                let current = id
                id = .invalid
                lock.unlock()
                if current != .invalid {
                    Task { @MainActor in
                        UIApplication.shared.endBackgroundTask(current)
                    }
                }
            }
        }
        let bgTask = BackgroundTaskBox()
        bgTask.set(UIApplication.shared.beginBackgroundTask(withName: "DownloadBook") {
            bgTask.end()
        })
        #endif

        defer {
            #if os(iOS)
            bgTask.end()
            #endif
            pollTask.cancel()
            if self.downloadingBookId == targetId {
                self.downloadingBookId = nil
                self.downloadBytes = 0
                self.downloadTotalBytes = nil
            }
            self.activeDownloadTask = nil
        }

        do {
            let updated = try await CloudSyncActions.downloadBook(bookId: targetId)
            if Task.isCancelled || self.cancelledDownloadBookId == targetId {
                return nil
            }
            self.refreshLibrary()
            return updated
        } catch {
            if Task.isCancelled || self.cancelledDownloadBookId == targetId {
                return nil
            }
            throw error
        }
    }

    func openOrDownloadBook(_ book: BookSummaryDto, onReady: @escaping (BookSummaryDto) -> Void) {
        if book.hasLocalFile {
            onReady(book)
            return
        }
        guard downloadingBookId == nil else { return }
        activeDownloadTask = Task {
            do {
                if let updated = try await self.downloadBookFromCloud(book) {
                    onReady(updated)
                }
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
                try copyFileStreaming(from: imageUrl, to: tmpFile)
                let updated = try await ReaderEngineHolder.shared.engine().updateBookCover(
                    bookId: bookId,
                    imagePath: tmpFile.path
                )
                if self.editingBook?.bookId == bookId { self.editingBook = updated }
                if self.previewBook?.bookId == bookId { self.previewBook = updated }
                self.snackbarMessage = L10n.string("library_cover_updated")
                self.refreshLibrary()
                CloudSyncActions.triggerBackgroundSync()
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
                CloudSyncActions.triggerBackgroundSync()
            } catch {
                self.snackbarMessage = L10n.format("library_meta_failed_fmt", error.localizedDescription)
            }
        }
    }

    func exportBook(_ book: BookSummaryDto) {
        if !book.hasLocalFile && downloadingBookId != nil {
            return
        }
        let task = Task {
            do {
                if !book.hasLocalFile {
                    if book.hasFileOnRemote {
                        guard (try await self.downloadBookFromCloud(book)) != nil else {
                            return
                        }
                    } else {
                        self.snackbarMessage = L10n.string("library_export_not_downloaded")
                        return
                    }
                }
                if Task.isCancelled { return }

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
        if !book.hasLocalFile {
            activeDownloadTask = task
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
            let enabled = await CloudSyncActions.isCloudSyncEnabled()
            if self.deletingBook?.bookId == book.bookId {
                self.cloudSyncEnabled = enabled
            }
        }
    }

    func confirmDeleteBook(_ book: BookSummaryDto, deleteLocalFile: Bool, deleteCloudFile: Bool) {
        // Dismiss the delete sheet immediately instead of waiting for remote cloud deletion.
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
                        try await CloudSyncActions.deleteRemoteBook(bookId: book.bookId)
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

func copyFileStreaming(from sourceUrl: URL, to destUrl: URL) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: destUrl.path) {
        try? fm.removeItem(at: destUrl)
    }
    do {
        try fm.copyItem(at: sourceUrl, to: destUrl)
        return
    } catch {
        if fm.fileExists(atPath: destUrl.path) {
            try? fm.removeItem(at: destUrl)
        }
    }
    guard let input = InputStream(url: sourceUrl) else {
        throw CocoaError(.fileReadUnknown)
    }
    guard let output = OutputStream(url: destUrl, append: false) else {
        throw CocoaError(.fileWriteUnknown)
    }
    input.open()
    output.open()
    var succeeded = false
    defer {
        input.close()
        output.close()
        if !succeeded {
            try? fm.removeItem(at: destUrl)
        }
    }
    let chunkSize = 64 * 1024
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    while true {
        let bytesRead = input.read(&buffer, maxLength: chunkSize)
        if bytesRead < 0 {
            throw input.streamError ?? CocoaError(.fileReadUnknown)
        }
        if bytesRead == 0 {
            break
        }
        var offset = 0
        while offset < bytesRead {
            let written = buffer.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return output.write(base.advanced(by: offset), maxLength: bytesRead - offset)
            }
            if written <= 0 {
                throw output.streamError ?? CocoaError(.fileWriteUnknown)
            }
            offset += written
        }
    }
    if input.streamStatus == .error {
        throw input.streamError ?? CocoaError(.fileReadUnknown)
    }
    succeeded = true
}
