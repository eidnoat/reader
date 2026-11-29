import SwiftUI

enum AppDestination: Hashable {
    case settings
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
    @ObservedObject private var langManager = AppLanguageManager.shared
    @StateObject private var libraryVM = LibraryViewModel()
    @State private var navPath: [AppDestination] = []
    @State private var openedBook: IdentifiableOpenBook? = nil
    @Namespace private var bookZoomNamespace
    #if os(macOS)
    @State private var coverFrames: [String: CGRect] = [:]
    @State private var macOpenProgress: CGFloat = 0
    @State private var macIsClosing: Bool = false
    #endif
    @Binding var showFileImporter: Bool
    var pendingOpenUrl: URL? = nil
    var onConsumeOpenUrl: () -> Void = {}

    var body: some View {
        GeometryReader { rootGeo in
            ZStack {
                NavigationStack(path: $navPath) {
                    LibraryView(
                        vm: libraryVM,
                        bookZoomNamespace: bookZoomNamespace,
                        onOpenBook: { book in
                            #if os(iOS)
                            openedBook = IdentifiableOpenBook(book: book)
                            #else
                            openBookMac(book)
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
                    let p = min(1, max(0, macOpenProgress))
                    let fullRect = CGRect(origin: .zero, size: rootGeo.size)
                    let origin = coverFrames[wrap.book.bookId] ?? CGRect(
                        x: rootGeo.size.width * 0.35,
                        y: rootGeo.size.height * 0.20,
                        width: max(140, rootGeo.size.width * 0.25),
                        height: max(200, rootGeo.size.height * 0.45)
                    )
                    let curX = origin.minX + (fullRect.minX - origin.minX) * p
                    let curY = origin.minY + (fullRect.minY - origin.minY) * p
                    let curW = origin.width + (fullRect.width - origin.width) * p
                    let curH = origin.height + (fullRect.height - origin.height) * p
                    let corner = 10 * (1 - p)

                    if p < 0.999 {
                        Color.black.opacity(0.24 * p)
                            .ignoresSafeArea()
                    }

                    ZStack {
                        ReaderView(
                            initialBook: wrap.book,
                            systemColorScheme: colorScheme,
                            onBack: {
                                closeBookMac(libVm: libVm)
                            },
                            onLibraryRefreshNeeded: {
                                libVm.refreshLibrary(applyRemoteShelfState: true)
                            }
                        )
                        .opacity(p >= 0.999 ? 1.0 : min(1.0, max(0.0, (p - 0.08) / 0.50)))

                        let coverAlpha = min(1.0, max(0.0, 1.0 - p * 2.2))
                        if coverAlpha > 0.01 {
                            BookCoverView(book: wrap.book)
                                .opacity(coverAlpha)
                        }
                    }
                    .frame(width: max(1, curW), height: max(1, curH))
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                    .shadow(color: Color.black.opacity(0.26 * (1 - p)), radius: 18 * (1 - p), y: 8 * (1 - p))
                    .position(x: curX + curW / 2, y: curY + curH / 2)
                    .zIndex(10)
                }
                #endif
            }
            .coordinateSpace(name: "readerRootSpace")
            #if os(macOS)
            .onPreferenceChange(BookCoverFramesKey.self) { frames in
                coverFrames = frames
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
                #if os(macOS)
                macOpenProgress = 0
                macIsClosing = false
                #endif
                navPath.removeAll()
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }

    #if os(macOS)
    private func openBookMac(_ book: BookSummaryDto) {
        macIsClosing = false
        macOpenProgress = 0
        openedBook = IdentifiableOpenBook(book: book)
        withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
            macOpenProgress = 1
        }
    }

    private func closeBookMac(libVm: LibraryViewModel) {
        guard !macIsClosing else { return }
        macIsClosing = true
        withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
            macOpenProgress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            openedBook = nil
            macIsClosing = false
            libVm.refreshLibrary(applyRemoteShelfState: true)
        }
    }
    #endif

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
