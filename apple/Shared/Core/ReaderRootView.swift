import SwiftUI

enum AppDestination: Hashable {
    case settings
}

private struct IdentifiableOpenBook: Identifiable, Equatable {
    let book: BookSummaryDto
    var id: String { book.bookId }
}

struct ReaderRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var langManager = AppLanguageManager.shared
    @StateObject private var libraryVM = LibraryViewModel()
    @State private var navPath: [AppDestination] = []
    @State private var openedBook: IdentifiableOpenBook? = nil
    @Namespace private var bookZoomNamespace
    @Binding var showFileImporter: Bool
    var pendingOpenUrl: URL? = nil
    var onConsumeOpenUrl: () -> Void = {}

    var body: some View {
        ZStack {
            NavigationStack(path: $navPath) {
                LibraryView(
                    vm: libraryVM,
                    bookZoomNamespace: bookZoomNamespace,
                    onOpenBook: { book in
                        #if os(iOS)
                        openedBook = IdentifiableOpenBook(book: book)
                        #else
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
                            openedBook = IdentifiableOpenBook(book: book)
                        }
                        #endif
                    },
                    onOpenSettings: {
                        navPath.append(.settings)
                    },
                    showFileImporter: $showFileImporter
                )
                .navigationDestination(for: AppDestination.self) { dest in
                    switch dest {
                    case .settings:
                        SettingsView(
                            onLibraryChanged: { libraryVM.refreshLibrary(applyRemoteShelfState: true) }
                        )
                    }
                }
            }
            #if os(iOS)
            .fullScreenCover(item: $openedBook) { wrap in
                let libVm = libraryVM
                readerContainer(for: wrap.book, libVm: libVm)
            }
            #endif

            #if os(macOS)
            if let wrap = openedBook {
                let libVm = libraryVM
                ReaderView(
                    initialBook: wrap.book,
                    systemColorScheme: colorScheme,
                    onBack: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.92)) {
                            openedBook = nil
                        }
                        libVm.refreshLibrary(applyRemoteShelfState: true)
                    },
                    onLibraryRefreshNeeded: {
                        libVm.refreshLibrary(applyRemoteShelfState: true)
                    }
                )
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.96).combined(with: .opacity),
                    removal: .scale(scale: 0.96).combined(with: .opacity)
                ))
                .zIndex(10)
            }
            #endif
        }
        .id(langManager.language.rawValue)
        .environment(\.locale, langManager.locale)
        #if os(macOS)
        .tint(AppTheme.primary(colorScheme))
        #endif
        .onChange(of: pendingOpenUrl) { newUrl in
            if let newUrl {
                openedBook = nil
                navPath.removeAll()
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }

    #if os(iOS)
    @ViewBuilder
    private func readerContainer(for book: BookSummaryDto, libVm: LibraryViewModel) -> some View {
        let reader = ReaderView(
            initialBook: book,
            systemColorScheme: colorScheme,
            onBack: {
                openedBook = nil
                libVm.refreshLibrary(applyRemoteShelfState: true)
            },
            onLibraryRefreshNeeded: {
                libVm.refreshLibrary(applyRemoteShelfState: true)
            }
        )
        if #available(iOS 18.0, *) {
            reader.navigationTransition(.zoom(sourceID: book.bookId, in: bookZoomNamespace))
        } else {
            reader
        }
    }
    #endif
}
