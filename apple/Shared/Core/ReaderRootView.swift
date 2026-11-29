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
    @State private var macHeroOrigin: CGRect? = nil
    @State private var macHeroProgress: CGFloat = 0
    @State private var macReaderAlpha: CGFloat = 0
    @State private var macMountReader: Bool = false
    @State private var macTransitioning: Bool = false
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
                .fullScreenCover(item: $openedBook, onDismiss: {
                    let libVm = libraryVM
                    // Refresh & smoothly reorder ONLY after the zoom-back-to-cover animation completes.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                        libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                    }
                }) { wrap in
                    let libVm = libraryVM
                    readerContainer(for: wrap.book, libVm: libVm)
                }
                #endif

                #if os(macOS)
                if let wrap = openedBook {
                    let libVm = libraryVM
                    let p = min(1, max(0, macHeroProgress))
                    let contentAlpha = min(1, max(0, macReaderAlpha))
                    let fullW = max(1, rootGeo.size.width)
                    let fullH = max(1, rootGeo.size.height)
                    let origin = macHeroOrigin ?? CGRect(
                        x: fullW * 0.35,
                        y: fullH * 0.20,
                        width: max(140, fullW * 0.25),
                        height: max(200, fullH * 0.45)
                    )

                    if contentAlpha < 0.999 {
                        Color.black.opacity(0.24 * p)
                            .ignoresSafeArea()
                    }

                    // Constant full-window ReaderView (never resized per animation frame)
                    if macMountReader {
                        ReaderView(
                            initialBook: wrap.book,
                            systemColorScheme: colorScheme,
                            onBack: {
                                closeBookMac(libVm: libVm)
                            },
                            onLibraryRefreshNeeded: {
                                if openedBook == nil {
                                    libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                                }
                            }
                        )
                        .opacity(contentAlpha)
                        .zIndex(9)
                    }

                    // Pure GPU scale+offset Hero Cover & Paper Curtain
                    let curtainAlpha = max(0, 1 - contentAlpha)
                    if curtainAlpha > 0.005 {
                        let startSX = min(1, max(0.05, origin.width / fullW))
                        let startSY = min(1, max(0.05, origin.height / fullH))
                        let sx = startSX + (1 - startSX) * p
                        let sy = startSY + (1 - startSY) * p
                        let tx = origin.minX * (1 - p)
                        let ty = origin.minY * (1 - p)
                        let corner = 10 * (1 - p)

                        ZStack {
                            AppTheme.background(colorScheme)
                            let coverFade = min(1, max(0, 1 - p * 1.6))
                            if coverFade > 0.01 {
                                BookCoverView(book: wrap.book)
                                    .opacity(coverFade)
                            }
                        }
                        .frame(width: fullW, height: fullH)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .shadow(color: Color.black.opacity(0.24 * (1 - p)), radius: 16 * (1 - p), y: 6 * (1 - p))
                        .scaleEffect(x: sx, y: sy, anchor: .topLeading)
                        .offset(x: tx, y: ty)
                        .opacity(curtainAlpha)
                        .allowsHitTesting(false)
                        .zIndex(10)
                    }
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
                macMountReader = false
                macHeroProgress = 0
                macReaderAlpha = 0
                macTransitioning = false
                macHeroOrigin = nil
                #endif
                navPath.removeAll()
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }

    #if os(macOS)
    private func openBookMac(_ book: BookSummaryDto) {
        guard !macTransitioning, openedBook == nil else { return }
        macTransitioning = true
        macHeroOrigin = coverFrames[book.bookId]
        macMountReader = false
        macHeroProgress = 0
        macReaderAlpha = 0
        openedBook = IdentifiableOpenBook(book: book)

        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.27)) {
            macHeroProgress = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.27) {
            guard openedBook?.id == book.bookId else { return }
            macMountReader = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard openedBook?.id == book.bookId else { return }
                withAnimation(.easeInOut(duration: 0.16)) {
                    macReaderAlpha = 1
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                    macTransitioning = false
                }
            }
        }
    }

    private func closeBookMac(libVm: LibraryViewModel) {
        guard !macTransitioning, openedBook != nil else { return }
        macTransitioning = true
        macHeroProgress = 1
        withAnimation(.easeInOut(duration: 0.10)) {
            macReaderAlpha = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
            macMountReader = false
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.25)) {
                macHeroProgress = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
                openedBook = nil
                macHeroOrigin = nil
                macTransitioning = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                }
            }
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
            },
            onLibraryRefreshNeeded: {
                if openedBook == nil {
                    libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                }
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
