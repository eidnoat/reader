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

#if os(macOS)
/// Non-observable frame cache so GeometryReader preference updates during sidebar/window
/// resizing never trigger root-level SwiftUI state invalidations.
private final class CoverFrameRegistry {
    var frames: [String: CGRect] = [:]
}
#endif

struct ReaderRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var langManager = AppLanguageManager.shared
    @StateObject private var libraryVM = LibraryViewModel()
    @State private var navPath: [AppDestination] = []
    @State private var openedBook: IdentifiableOpenBook? = nil
    @Namespace private var bookZoomNamespace
    #if os(macOS)
    @State private var coverFrameRegistry = CoverFrameRegistry()
    @State private var macHeroOrigin: CGRect? = nil
    @State private var macHeroProgress: CGFloat = 0
    @State private var macCurtainAlpha: CGFloat = 1
    @State private var macMountReader: Bool = false
    @State private var macHideLibraryToolbar: Bool = false
    @State private var macReaderReady: Bool = false
    @State private var macTransitioning: Bool = false
    @State private var macTransitionToken: UUID = UUID()
    @State private var macPaperBg: Color = Color(hex: "#F6EFE1")
    #endif
    @Binding var showFileImporter: Bool
    var pendingOpenUrl: URL? = nil
    var onConsumeOpenUrl: () -> Void = {}

    var body: some View {
        GeometryReader { rootGeo in
            ZStack(alignment: .topLeading) {
                #if os(macOS)
                MacLibraryView(
                    vm: libraryVM,
                    isReaderOpen: macHideLibraryToolbar,
                    activeReaderTitle: openedBook?.book.title ?? "",
                    onOpenBook: { book in
                        openBookMac(book)
                    },
                    showFileImporter: $showFileImporter
                )
                .toolbar(macHideLibraryToolbar ? .hidden : .visible, for: .windowToolbar)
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
                .fullScreenCover(item: $openedBook, onDismiss: {
                    let libVm = libraryVM
                    // Refresh & smoothly reorder strictly after the zoom-back-to-cover animation settles.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        if openedBook == nil {
                            libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                        }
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
                    let topCurtainAlpha = min(1, max(0, macCurtainAlpha))
                    let fullW = max(1, rootGeo.size.width)
                    let fullH = max(1, rootGeo.size.height)
                    let origin = macHeroOrigin ?? CGRect(
                        x: fullW * 0.35,
                        y: fullH * 0.20,
                        width: max(140, fullW * 0.25),
                        height: max(200, fullH * 0.45)
                    )

                    if !macMountReader && p > 0.005 {
                        Color.black.opacity(0.20 * p)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }

                    // Constant full-window ReaderView ALWAYS at solid opacity 1.0 (zero bleed-through or layer glitch)
                    if macMountReader {
                        let token = macTransitionToken
                        ReaderView(
                            initialBook: wrap.book,
                            systemColorScheme: colorScheme,
                            onBack: {
                                closeBookMac(libVm: libVm)
                            },
                            onLibraryRefreshNeeded: {
                                if openedBook == nil && !macTransitioning {
                                    libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                                }
                            },
                            onContentReady: {
                                onMacReaderContentReady(token: token)
                            }
                        )
                        .ignoresSafeArea(.container, edges: .top)
                        .zIndex(9)
                    }

                    // Full-bleed paper veil so toolbar hide/restore behind the curtain is 100% invisible
                    if topCurtainAlpha > 0.005 && p > 0.01 {
                        macPaperBg
                            .ignoresSafeArea()
                            .opacity(topCurtainAlpha * min(1, max(0, (p - 0.55) / 0.45)))
                            .allowsHitTesting(false)
                            .zIndex(9.5)
                    }

                    // Pure GPU scale+offset Hero Cover & Reading Paper Curtain
                    if topCurtainAlpha > 0.005 {
                        let startSX = min(1, max(0.05, origin.width / fullW))
                        let startSY = min(1, max(0.05, origin.height / fullH))
                        let sx = startSX + (1 - startSX) * p
                        let sy = startSY + (1 - startSY) * p
                        let tx = origin.minX * (1 - p)
                        let ty = origin.minY * (1 - p)
                        let visualScale = max(0.15, min(sx, sy))
                        let corner = min(64, (10 / visualScale) * (1 - p))
                        let t = 1 - min(1, max(0, (p - 0.12) / 0.78))
                        let coverFade = t * t * (3 - 2 * t)

                        ZStack {
                            macPaperBg
                            if coverFade > 0.005 {
                                BookCoverHeroSurface(book: wrap.book)
                                    .opacity(coverFade)
                            }
                        }
                        .frame(width: fullW, height: fullH)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .scaleEffect(x: sx, y: sy, anchor: .topLeading)
                        .offset(x: tx, y: ty)
                        .opacity(topCurtainAlpha)
                        .allowsHitTesting(false)
                        .zIndex(10)
                    }
                }
                #endif
            }
            .coordinateSpace(name: "readerRootSpace")
            #if os(macOS)
            .onPreferenceChange(BookCoverFramesKey.self) { frames in
                coverFrameRegistry.frames = frames
            }
            #endif
        }
        .id(langManager.language.rawValue)
        .environment(\.locale, langManager.locale)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: .readerLibraryDidChange)) { _ in
            libraryVM.refreshLibrary(applyRemoteShelfState: true)
        }
        #endif
        .onChange(of: pendingOpenUrl) { newUrl in
            if let newUrl {
                openedBook = nil
                #if os(macOS)
                macTransitionToken = UUID()
                macMountReader = false
                macHideLibraryToolbar = false
                macReaderReady = false
                macHeroProgress = 0
                macCurtainAlpha = 1
                macTransitioning = false
                macHeroOrigin = nil
                #endif
                navPath.removeAll()
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }

    private func resolvePaperBg(bookId: String) -> Color {
        if let engine = try? ReaderEngineHolder.shared.engine(),
           let json = try? engine.getViewSettingsJson(isTablet: ReaderEngineHolder.isTabletLike, bookId: bookId) {
            let settings = ViewSettingsState.fromJson(json)
            let palette = resolveReaderPalette(settings, isSystemDark: colorScheme == .dark)
            return Color(hex: palette.bgHex)
        }
        return AppTheme.background(colorScheme)
    }

    #if os(macOS)
    private func resolveMacPaperBg(bookId: String) -> Color {
        resolvePaperBg(bookId: bookId)
    }

    private func revealMacReaderIfReady(token: UUID) {
        guard macTransitionToken == token, macMountReader, macCurtainAlpha > 0.005 else { return }
        // Allow initChapter + requestAnimationFrame reveal + WKWebView/PDF surface commit before dissolving curtain
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            guard macTransitionToken == token, macMountReader, macCurtainAlpha > 0.005 else { return }
            withAnimation(.easeInOut(duration: 0.20)) {
                macCurtainAlpha = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.21) {
                guard macTransitionToken == token else { return }
                macTransitioning = false
            }
        }
    }

    private func onMacReaderContentReady(token: UUID) {
        guard macTransitionToken == token else { return }
        macReaderReady = true
        revealMacReaderIfReady(token: token)
    }

    private func openBookMac(_ book: BookSummaryDto) {
        guard !macTransitioning, openedBook == nil else { return }
        let token = UUID()
        macTransitionToken = token
        macTransitioning = true
        macHeroOrigin = coverFrameRegistry.frames[book.bookId]
        macPaperBg = resolveMacPaperBg(bookId: book.bookId)
        macMountReader = false
        macHideLibraryToolbar = false
        macReaderReady = false
        macHeroProgress = 0
        macCurtainAlpha = 1
        openedBook = IdentifiableOpenBook(book: book)

        // Phase 1: Pure-GPU cover expansion from exact shelf coordinates while library stays completely stationary (0.32s)
        withAnimation(.timingCurve(0.28, 0.72, 0.0, 1.0, duration: 0.32)) {
            macHeroProgress = 1
        }
        // Phase 2: Hide library toolbar & mount ReaderView invisibly behind the opaque paper curtain
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.33) {
            guard macTransitionToken == token, openedBook?.id == book.bookId else { return }
            macHideLibraryToolbar = true
            macMountReader = true
            if macReaderReady {
                revealMacReaderIfReady(token: token)
            } else {
                // Safety fallback so curtain always lifts even for slow books
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
                    revealMacReaderIfReady(token: token)
                }
            }
        }
    }

    private func closeBookMac(libVm: LibraryViewModel) {
        guard !macTransitioning, let wrap = openedBook else { return }
        let token = UUID()
        macTransitionToken = token
        macTransitioning = true
        macPaperBg = resolveMacPaperBg(bookId: wrap.book.bookId)
        macHeroProgress = 1
        // Phase 1: Dissolve opaque paper curtain over ReaderView
        withAnimation(.easeInOut(duration: 0.14)) {
            macCurtainAlpha = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard macTransitionToken == token else { return }
            // Unmount ReaderView & restore library toolbar invisibly behind the opaque curtain
            macMountReader = false
            macReaderReady = false
            macHideLibraryToolbar = false
            // Allow 1 layout cycle for toolbar + shelf to settle so live cover frame is pixel-exact
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard macTransitionToken == token else { return }
                if let liveOrigin = coverFrameRegistry.frames[wrap.book.bookId] {
                    macHeroOrigin = liveOrigin
                }
                // Phase 2: Smooth pure-GPU shrink back to exact bookshelf cover slot (0.30s)
                withAnimation(.timingCurve(0.28, 0.72, 0.0, 1.0, duration: 0.30)) {
                    macHeroProgress = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.31) {
                    guard macTransitionToken == token else { return }
                    openedBook = nil
                    macHeroOrigin = nil
                    macTransitioning = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        guard macTransitionToken == token, openedBook == nil, !macTransitioning else { return }
                        libVm.refreshLibrary(applyRemoteShelfState: true, animated: true)
                    }
                }
            }
        }
    }
    #endif

    #if os(iOS)
    @ViewBuilder
    private func readerContainer(for book: BookSummaryDto, libVm: LibraryViewModel) -> some View {
        let paperBg = resolvePaperBg(bookId: book.bookId)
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
