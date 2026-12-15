import SwiftUI
#if os(macOS)
import AppKit
#endif

enum AppDestination: Hashable {
    case settings
    case vocabularyBook
}

struct BookCoverFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct IdentifiableOpenBook: Identifiable, Equatable {
    let book: BookSummaryDto
    var id: String { book.bookId }
}

struct ReaderRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @ObservedObject private var langManager = AppLanguageManager.shared
    @StateObject private var libraryVM = LibraryViewModel()
    @State private var navPath: [AppDestination] = []
    @State private var openedBook: IdentifiableOpenBook? = nil
    @State private var isDismissingReader: Bool = false
    /// Source position to land on when the next reader opens (vocabulary jumps).
    @State private var pendingOpeningSource: (bookId: String, sectionIndex: Int, locator: String)? = nil
    @State private var didInitialLaunchSync: Bool = false
    @Namespace private var bookZoomNamespace
    @Binding var showFileImporter: Bool
    var pendingOpenUrl: URL? = nil
    var onConsumeOpenUrl: () -> Void = {}

    var body: some View {
        ZStack(alignment: .topLeading) {
            #if os(macOS)
            MacLibraryView(
                vm: libraryVM,
                onOpenBook: { book in
                    MacOpenBookCache.shared.store(book)
                    if !MacWindowMonitorHub.shared.focusReaderWindow(forBookId: book.bookId) {
                        openWindow(id: MacSceneID.reader, value: book.bookId)
                    }
                },
                showFileImporter: $showFileImporter
            )
            #else
            NavigationStack(path: $navPath) {
                LibraryView(
                    vm: libraryVM,
                    bookZoomNamespace: bookZoomNamespace,
                    onOpenBook: { book in
                        openedBook = IdentifiableOpenBook(book: book)
                    },
                    onOpenSettings: {
                        navPath.append(.settings)
                    },
                    onOpenVocabularyBook: {
                        navPath.append(.vocabularyBook)
                    },
                    showFileImporter: $showFileImporter
                )
                .navigationDestination(for: AppDestination.self) { dest in
                    switch dest {
                    case .settings:
                        SettingsView(
                            onLibraryChanged: { libraryVM.refreshLibrary(applyRemoteShelfState: true) }
                        )
                    case .vocabularyBook:
                        VocabularyBookView()
                    }
                }
            }
            .fullScreenCover(item: $openedBook, onDismiss: {
                isDismissingReader = false
                let libVm = libraryVM
                // Refresh & smoothly reorder strictly after the zoom-back-to-cover animation settles.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if openedBook == nil {
                        libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                        triggerForegroundSyncIfAllowed()
                    }
                }
            }) { wrap in
                let libVm = libraryVM
                readerContainer(for: wrap.book, libVm: libVm)
            }
            #endif
        }
        .id(langManager.language.rawValue)
        .environment(\.locale, langManager.locale)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .readerLibraryDidChange)) { _ in
            libraryVM.refreshLibrary(applyRemoteShelfState: true, animated: true)
            triggerForegroundSyncIfAllowed()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            triggerForegroundSyncIfAllowed()
        }
        #else
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                triggerForegroundSyncIfAllowed()
            }
        }
        #endif
        .task {
            guard !didInitialLaunchSync else { return }
            didInitialLaunchSync = true
            triggerForegroundSyncIfAllowed()
        }
        .onChange(of: pendingOpenUrl) { newUrl in
            if let newUrl {
                openedBook = nil
                navPath.removeAll()
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }

    private func triggerForegroundSyncIfAllowed() {
        #if os(macOS)
        guard !MacWindowStateTracker.shared.hasOpenReaderWindows,
              !MacWindowStateTracker.shared.isSettingsWindowOpen
        else { return }
        let libVm = libraryVM
        WebDavActions.triggerForegroundSyncIfNeeded {
            guard !MacWindowStateTracker.shared.hasOpenReaderWindows else { return }
            libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
        }
        #else
        guard openedBook == nil, !isDismissingReader, navPath.isEmpty else { return }
        let libVm = libraryVM
        WebDavActions.triggerForegroundSyncIfNeeded {
            guard openedBook == nil, !isDismissingReader else { return }
            libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
        }
        #endif
    }

    #if os(iOS)
    private func resolvePaperBg(bookId: String) -> Color {
        if let engine = try? ReaderEngineHolder.shared.engine(),
           let json = try? engine.getViewSettingsJson(isTablet: ReaderEngineHolder.isTabletLike, bookId: bookId) {
            let settings = ViewSettingsState.fromJson(json)
            let palette = resolveReaderPalette(settings, isSystemDark: colorScheme == .dark)
            return Color(hex: palette.bgHex)
        }
        return AppTheme.background(colorScheme)
    }

    @ViewBuilder
    private func readerContainer(for book: BookSummaryDto, libVm: LibraryViewModel) -> some View {
        let paperBg = resolvePaperBg(bookId: book.bookId)
        let reader = ReaderView(
            initialBook: book,
            systemColorScheme: colorScheme,
            onBack: {
                isDismissingReader = true
                openedBook = nil
            },
            onLibraryRefreshNeeded: {
                if openedBook == nil && !isDismissingReader {
                    libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                }
            },
            initialJump: pendingOpeningSource.flatMap { source in
                source.bookId == book.bookId ? (source.sectionIndex, source.locator) : nil
            },
            onOpenBookSource: { bookId, sectionIndex, locator in
                // Reopen on the target book; the reader resolves the saved
                // position once it has loaded.
                pendingOpeningSource = (bookId, sectionIndex, locator)
                isDismissingReader = true
                openedBook = nil
                Task { @MainActor in
                    if let target = try? ReaderEngineHolder.shared.engine().getBook(bookId: bookId) {
                        openedBook = IdentifiableOpenBook(book: target)
                    }
                }
            }
        )
        .background(paperBg.ignoresSafeArea())
        .readerPresentationBackground(paperBg)
        .interactiveDismissDisabled(true)

        if #available(iOS 18.0, *) {
            reader.navigationTransition(.zoom(sourceID: book.bookId, in: bookZoomNamespace))
        } else {
            reader
        }
    }
    #endif
}

#if os(iOS)
private extension View {
    @ViewBuilder
    func readerPresentationBackground(_ color: Color) -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(color)
        } else {
            self
        }
    }
}
#endif
