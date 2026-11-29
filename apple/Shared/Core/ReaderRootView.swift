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

                    GeometryReader { overlayGeo in
                        let fullW = max(1, overlayGeo.size.width)
                        let fullH = max(1, overlayGeo.size.height)
                        let overlayGlobalOrigin = overlayGeo.frame(in: .global).origin
                        let origin: CGRect = {
                            if let globalRect = macHeroOrigin {
                                return CGRect(
                                    x: globalRect.minX - overlayGlobalOrigin.x,
                                    y: globalRect.minY - overlayGlobalOrigin.y,
                                    width: max(1, globalRect.width),
                                    height: max(1, globalRect.height)
                                )
                            }
                            return CGRect(
                                x: fullW * 0.35,
                                y: fullH * 0.20,
                                width: max(140, fullW * 0.25),
                                height: max(200, fullH * 0.45)
                            )
                        }()

                        ZStack(alignment: .topLeading) {
                            if !macMountReader && p > 0.005 {
                                Color.black.opacity(0.22 * p)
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
                                .frame(width: fullW, height: fullH)
                                .zIndex(9)
                            }

                            // Pixel-exact Animatable Hero Cover & Reading Paper Curtain
                            if topCurtainAlpha > 0.005 {
                                MacHeroCurtainView(
                                    book: wrap.book,
                                    paperBg: macPaperBg,
                                    origin: origin,
                                    target: CGRect(x: 0, y: 0, width: fullW, height: fullH),
                                    progress: p
                                )
                                .opacity(topCurtainAlpha)
                                .allowsHitTesting(false)
                                .zIndex(10)
                            }
                        }
                        .frame(width: fullW, height: fullH, alignment: .topLeading)
                    }
                    .ignoresSafeArea()
                    .zIndex(9)
                }
                #endif
            }
            .coordinateSpace(name: "readerRootSpace")
            #if os(macOS)
            .onPreferenceChange(BookCoverFramesKey.self) { frames in
                coverFrameRegistry.frames = frames
            }
            #endif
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

        // Defer animation to the next runloop tick so SwiftUI commits Frame 0 at the exact book cover slot first.
        DispatchQueue.main.async {
            guard macTransitionToken == token, openedBook?.id == book.bookId else { return }
            withAnimation(.timingCurve(0.25, 0.85, 0.25, 1.0, duration: 0.34)) {
                macHeroProgress = 1
            }
            // Phase 2: Hide library toolbar & mount ReaderView invisibly behind the full-window opaque curtain
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard macTransitionToken == token, openedBook?.id == book.bookId else { return }
                var noAnim = Transaction()
                noAnim.disablesAnimations = true
                withTransaction(noAnim) {
                    macHideLibraryToolbar = true
                    macMountReader = true
                }
                if macReaderReady {
                    revealMacReaderIfReady(token: token)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
                        revealMacReaderIfReady(token: token)
                    }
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
            // Unmount ReaderView & restore library toolbar without animation behind the opaque curtain
            var noAnim = Transaction()
            noAnim.disablesAnimations = true
            withTransaction(noAnim) {
                macMountReader = false
                macReaderReady = false
                macHideLibraryToolbar = false
            }
            // Allow AppKit toolbar & shelf layout to settle completely before shrinking cover back
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                guard macTransitionToken == token else { return }
                if let liveOrigin = coverFrameRegistry.frames[wrap.book.bookId] {
                    macHeroOrigin = liveOrigin
                }
                // Phase 2: Smoothly shrink back to exact bookshelf cover slot (0.32s)
                withAnimation(.timingCurve(0.25, 0.85, 0.25, 1.0, duration: 0.32)) {
                    macHeroProgress = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.33) {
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

#if os(macOS)
private struct MacHeroCurtainView: View, Animatable {
    let book: BookSummaryDto
    let paperBg: Color
    let origin: CGRect
    let target: CGRect
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(1, max(0, progress))
        let x = origin.minX + (target.minX - origin.minX) * p
        let y = origin.minY + (target.minY - origin.minY) * p
        let w = max(1, origin.width + (target.width - origin.width) * p)
        let h = max(1, origin.height + (target.height - origin.height) * p)
        let corner = 10 * (1 - p)
        let t = 1 - min(1, max(0, (p - 0.08) / 0.72))
        let coverOpacity = t * t * (3 - 2 * t)

        ZStack {
            paperBg
            if coverOpacity > 0.005 {
                BookCoverHeroSurface(book: book)
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                    .opacity(coverOpacity)
            }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .offset(x: x, y: y)
    }
}
#endif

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
